import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

/// Owns a prepared inference context for one processing pipeline. Graph creation,
/// tensor allocation and reference parity checks happen during initialization,
/// never inside predict(). A failed backend remains on native Swift.
public struct NeuralInferenceMetrics: Codable, Equatable, Sendable {
    public internal(set) var modelVersion = "aac-relative-spectrum-v1"
    public internal(set) var asynchronousRequests: UInt64 = 0
    public internal(set) var asynchronousCompleted: UInt64 = 0
    public internal(set) var asynchronousUsed: UInt64 = 0
    public internal(set) var asynchronousRejected: UInt64 = 0
    public internal(set) var asynchronousExpired: UInt64 = 0
    public internal(set) var asynchronousCoalesced: UInt64 = 0
    public internal(set) var fallbackCount: UInt64 = 0
    public internal(set) var latestInferenceMicroseconds: Double?
}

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
    private var graph: BNNSGraph.Context?
    private var bnnsReady = false
    private var arguments: [BNNSTensor] = []
    private var inputIndex = 0, outputIndex = 0
    #endif
    init(preferAcceleration: Bool = true, preferCoreML: Bool = true) {
        #if canImport(CoreML) && canImport(os)
        if preferAcceleration && preferCoreML, let url = CoreMLAsyncBackend.bundledURL() { coreML = CoreMLAsyncBackend(url: url) }
        #endif
        #if canImport(Accelerate)
        if preferAcceleration {
            do {
                var options = BNNSGraph.CompileOptions()
                options.useSingleThread = true
                let context = try BNNSGraph.makeContext(options: options) { builder in
                    let input = builder.argument(name: "features", dataType: Float.self, shape: [1, 16])
                    let w1: BNNSGraph.Builder.Tensor<Float> = builder.constant(values: AACBandEstimator.w1, shape: [24, 16])
                    let w2: BNNSGraph.Builder.Tensor<Float> = builder.constant(values: AACBandEstimator.w2, shape: [16, 24])
                    let b1: BNNSGraph.Builder.Tensor<Float> = builder.constant(values: AACBandEstimator.b1, shape: [1, 24])
                    let b2: BNNSGraph.Builder.Tensor<Float> = builder.constant(values: AACBandEstimator.b2, shape: [1, 16])
                    let hidden = input.matmul(other: w1, transposeOther: true, bias: b1).tanh()
                    return [hidden.matmul(other: w2, transposeOther: true, bias: b2)]
                }
                let names = context.argumentNames()
                guard names.count == 2, let index = names.firstIndex(of: "features") else { nativeFailures += 1; return }
                var tensors: [BNNSTensor] = []
                for name in names {
                    guard let tensor = context.allocateTensor(argument: name, fillKnownDynamicShapes: false) else {
                        for t in tensors { t.deallocate() }; nativeFailures += 1; return
                    }
                    tensors.append(tensor)
                }
                graph = context; arguments = tensors; inputIndex = index; outputIndex = 1 - index
                // Validate the complete graph, including layout, bias and activation.
                // Do not trust a backend that merely returns finite numbers.
                for sample in Self.parityInputs() {
                    guard let actual = accelerated(sample), Self.matches(actual, AACBandEstimator.predict(sample)) else {
                        disableGraph(); nativeFailures += 1; return
                    }
                }
                bnnsReady = true; name = "bnns-graph-cpu"
            } catch { nativeFailures += 1; disableGraph() }
        }
        #endif
    }
    #if canImport(Accelerate)
    private func disableGraph() {
        for tensor in arguments { tensor.deallocate() }
        arguments.removeAll(); graph = nil; bnnsReady = false; name = "native-swift"
    }
    private func accelerated(_ shares: SIMD16<Float>) -> SIMD16<Float>? {
        guard let graph, let input = arguments[inputIndex].data?.assumingMemoryBound(to: Float.self),
              let output = arguments[outputIndex].data?.assumingMemoryBound(to: Float.self) else { return nil }
        let features = AACBandEstimator.features(shares)
        for i in 0..<16 { input[i] = features[i] }
        do { try graph.executeFunction(arguments: &arguments) } catch { return nil }
        var result = SIMD16<Float>.zero
        for i in 0..<16 {
            guard output[i].isFinite else { return nil }
            result[i] = shares[i] > 0.000000316 ? min(3, max(-3, output[i])) : 0
        }
        return result
    }
    deinit { disableGraph() }
    #endif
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
            metrics.asynchronousExpired = count.expired
            metrics.asynchronousCoalesced = count.coalesced
            metrics.latestInferenceMicroseconds = count.latestPredictionMicroseconds
            if let result = offered.result { name = "coreml-async"; return result }
        }
        if coreML != nil { metrics.fallbackCount &+= 1 }
        #endif
        #if canImport(Accelerate)
        if bnnsReady {
            if let result = accelerated(shares) { name = "bnns-graph-cpu"; return result }
            // Mark failed; do not destroy tensors or allocate on the callback.
            name = "native-swift"; bnnsReady = false; nativeFailures &+= 1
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
