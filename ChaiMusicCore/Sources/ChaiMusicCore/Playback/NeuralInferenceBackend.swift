import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

public struct NeuralInferenceMetrics: Codable, Equatable, Sendable {
    public internal(set) var modelVersion = "aac-relative-spectrum-v1"
    public internal(set) var asynchronousRequests: UInt64 = 0
    public internal(set) var asynchronousCompleted: UInt64 = 0
    public internal(set) var asynchronousUsed: UInt64 = 0
    public internal(set) var asynchronousRejected: UInt64 = 0
    public internal(set) var rejectedGeneration: UInt64?
    public internal(set) var rejectedTiming: UInt64?
    public internal(set) var rejectedFeatures: UInt64?
    public internal(set) var asynchronousExpired: UInt64 = 0
    public internal(set) var asynchronousCoalesced: UInt64 = 0
    public internal(set) var fallbackCount: UInt64 = 0
    public internal(set) var latestInferenceMicroseconds: Double?
}

#if canImport(Accelerate)
/// Owns the two CPU filters and the descriptors backing their weights for one tap.
private final class BNNSBandInference {
    private let input, hidden, output: BNNSNDArrayDescriptor
    private let weights1, weights2, bias1, bias2: BNNSNDArrayDescriptor
    private var first, second: BNNS.FullyConnectedLayer?

    private static func matrix(_ values: [Float], input: Int, output: Int) -> BNNSNDArrayDescriptor {
        let descriptor = BNNSNDArrayDescriptor.allocate(initializingFrom: values, shape: .matrixRowMajor(input, output))
        // The dense kernel expects the input coordinate to be contiguous.
        if descriptor.size.0 == input && descriptor.size.1 == output { return descriptor }
        descriptor.deallocate()
        return .allocate(initializingFrom: values, shape: .matrixRowMajor(output, input))
    }

    init?() {
        input = .allocate(repeating: Float.zero, shape: .vector(16))
        hidden = .allocate(repeating: Float.zero, shape: .vector(24))
        output = .allocate(repeating: Float.zero, shape: .vector(16))
        weights1 = Self.matrix(AACBandEstimator.w1, input: 16, output: 24)
        weights2 = Self.matrix(AACBandEstimator.w2, input: 24, output: 16)
        bias1 = .allocate(initializingFrom: AACBandEstimator.b1, shape: .vector(24))
        bias2 = .allocate(initializingFrom: AACBandEstimator.b2, shape: .vector(16))
        var parameters = BNNSFilterParameters()
        parameters.n_threads = 1
        first = BNNS.FullyConnectedLayer(input: input, output: hidden, weights: weights1, bias: bias1,
                                         activation: .tanh, filterParameters: parameters)
        second = BNNS.FullyConnectedLayer(input: hidden, output: output, weights: weights2, bias: bias2,
                                          activation: .identity, filterParameters: parameters)
        // Returning nil after initialization invokes deinit for the owned arrays.
        guard first != nil, second != nil else { return nil }
    }

    deinit {
        first = nil
        second = nil
        input.deallocate()
        hidden.deallocate()
        output.deallocate()
        weights1.deallocate()
        weights2.deallocate()
        bias1.deallocate()
        bias2.deallocate()
    }

    func predict(_ shares: SIMD16<Float>) -> SIMD16<Float>? {
        guard let first, let second, let featuresBuffer = input.data?.assumingMemoryBound(to: Float.self),
              let resultBuffer = output.data?.assumingMemoryBound(to: Float.self) else { return nil }
        let features = AACBandEstimator.features(shares)
        for i in 0..<16 { featuresBuffer[i] = features[i] }
        do {
            try first.apply(batchSize: 1, input: input, output: hidden)
            try second.apply(batchSize: 1, input: hidden, output: output)
        } catch { return nil }
        var result = SIMD16<Float>.zero
        for i in 0..<16 {
            guard resultBuffer[i].isFinite else { return nil }
            result[i] = shares[i] > 0.000000316 ? min(3, max(-3, resultBuffer[i])) : 0
        }
        return result
    }
}
#endif

/// Keeps the network kernels and scratch buffers ready before the tap attaches,
/// then selects a fresh asynchronous result or immediately computes a fallback.
final class NeuralInferenceBackend {
    private(set) var name = "native-swift"
    private var nativeFailures: UInt64 = 0
    private var coreMLFailures: UInt64 = 0
    private(set) var metrics = NeuralInferenceMetrics()
    var failures: UInt64 { nativeFailures &+ coreMLFailures }
    private var generation: UInt64 = 0
    #if canImport(CoreML) && canImport(os)
    private var coreML: CoreMLAsyncBackend?
    #endif
    #if canImport(Accelerate)
    private var bnns: BNNSBandInference?
    private var bnnsDisabled = false
    #endif

    init(preferAcceleration: Bool = true, preferCoreML: Bool = true) {
        #if canImport(CoreML) && canImport(os)
        if preferAcceleration && preferCoreML, let url = CoreMLAsyncBackend.bundledURL() {
            coreML = CoreMLAsyncBackend(url: url)
        }
        #endif
        #if canImport(Accelerate)
        if preferAcceleration {
            guard let candidate = BNNSBandInference(), Self.parityInputs().allSatisfy({ input in
                guard let actual = candidate.predict(input) else { return false }
                return Self.matches(actual, AACBandEstimator.predict(input))
            }) else {
                nativeFailures &+= 1
                return
            }
            bnns = candidate
            name = "bnns-cpu"
        }
        #endif
    }

    func reset() { generation &+= 1 }
    func predict(_ shares: SIMD16<Float>) -> SIMD16<Float> {
        #if canImport(CoreML) && canImport(os)
        if let offered = coreML?.offer(shares: shares, generation: generation, now: DispatchTime.now().uptimeNanoseconds) {
            let count = offered.counters
            coreMLFailures = count.failures
            metrics.asynchronousRequests = count.submitted
            metrics.asynchronousCompleted = count.completed
            metrics.asynchronousUsed = count.accepted
            metrics.asynchronousRejected = count.rejected
            metrics.rejectedGeneration = count.rejectedGeneration
            metrics.rejectedTiming = count.rejectedTiming
            metrics.rejectedFeatures = count.rejectedFeatures
            metrics.asynchronousExpired = count.expired
            metrics.asynchronousCoalesced = count.coalesced
            metrics.latestInferenceMicroseconds = count.latestPredictionMicroseconds
            if let result = offered.result { name = "coreml-async"; return result }
        }
        if coreML != nil { metrics.fallbackCount &+= 1 }
        #endif
        #if canImport(Accelerate)
        if let bnns, !bnnsDisabled {
            if let result = bnns.predict(shares) { name = "bnns-cpu"; return result }
            // Keep the filters allocated until the tap is released on failure.
            bnnsDisabled = true
            nativeFailures &+= 1
        }
        #endif
        name = "native-swift"
        return AACBandEstimator.predict(shares)
    }
    static func matches(_ a: SIMD16<Float>, _ b: SIMD16<Float>) -> Bool {
        for i in 0..<16 where !a[i].isFinite || !b[i].isFinite || abs(a[i] - b[i]) > 0.0005 { return false }
        return true
    }
    static func parityInputs() -> [SIMD16<Float>] {
        var samples: [SIMD16<Float>] = [.zero, .init(repeating: 1.0/16)]
        for offset in 0..<16 {
            var values = SIMD16<Float>.zero
            for i in 0..<16 { values[i] = Float((i + offset) % 16 + 1) }
            samples.append(values / 136)
        }
        return samples
    }
}
