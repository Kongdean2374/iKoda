import Foundation

/// A previous-window result may be used only for a nearly identical, fresh
/// normalized feature vector, from the same processor generation. All decisions
/// are in raw feature units and independent of the optional Apple runtime.
struct NeuralResultFreshness {
    enum Rejection { case generation, timing, features }

    static func accepts(request: SIMD16<Float>, result: SIMD16<Float>,
                        currentGeneration: UInt64, resultGeneration: UInt64,
                        now: UInt64, completedAt: UInt64, offeredAt: UInt64? = nil) -> Bool {
        rejection(request: request, result: result, currentGeneration: currentGeneration,
                  resultGeneration: resultGeneration, now: now, completedAt: completedAt, offeredAt: offeredAt) == nil
    }

    static func rejection(request: SIMD16<Float>, result: SIMD16<Float>, currentGeneration: UInt64,
                          resultGeneration: UInt64, now: UInt64, completedAt: UInt64, offeredAt: UInt64?) -> Rejection? {
        guard currentGeneration == resultGeneration else { return .generation }
        guard now >= completedAt, now - completedAt <= 250_000_000 else { return .timing }
        if let offeredAt {
            guard offeredAt <= completedAt, now - offeredAt <= 250_000_000 else { return .timing }
        }
        for i in 0..<16 where !request[i].isFinite || !result[i].isFinite || abs(request[i] - result[i]) > 0.025 { return .features }
        return nil
    }
}

#if canImport(CoreML) && canImport(os)
import CoreML
import os

/// One bounded mailbox and one worker. No Core ML prediction, queue submission,
/// file access, allocation of tensors, or wait is performed from the audio callback.
/// The worker requests .all compute units; actual hardware use is not guaranteed.
final class CoreMLAsyncBackend: @unchecked Sendable {
    private struct Request: Sendable {
        var generation: UInt64
        var features: SIMD16<Float>
        var offeredAt: UInt64
    }
    private struct Prediction: Sendable {
        var request: Request
        var raw: SIMD16<Float>
        var completedAt: UInt64
        var predictionMicroseconds: Double
    }

    struct Counters: Sendable {
        var submitted: UInt64 = 0
        var completed: UInt64 = 0
        var coalesced: UInt64 = 0
        var expired: UInt64 = 0
        var accepted: UInt64 = 0
        var rejected: UInt64 = 0
        var rejectedGeneration: UInt64 = 0
        var rejectedTiming: UInt64 = 0
        var rejectedFeatures: UInt64 = 0
        var failures: UInt64 = 0
        var latestPredictionMicroseconds: Double?
    }
    private struct Mailbox {
        var latest: Request?
        var prediction: Prediction?
        var counters = Counters()
        var workerScheduled = false
        var ready = false
        var disabled = false
    }
    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())
    private let queue = DispatchQueue(label: "cc.chaihome.audio.coreml", qos: .utility)
    private let signal: DispatchSourceUserDataAdd
    private let url: URL
    // Worker queue only.
    private var model: MLModel?
    private var input: MLMultiArray?
    private var attempted = false
    private var lastRequest: Request?
    private var lastCompletedAt: UInt64 = 0

    static func bundledURL() -> URL? {
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: "AACBandModel", withExtension: "mlmodelc")
            ?? Bundle.module.url(forResource: "AACBandModel", withExtension: "mlmodel")
        #else
        return nil
        #endif
    }
    init(url: URL) {
        self.url = url
        signal = DispatchSource.makeUserDataAddSource(queue: queue)
        signal.setEventHandler { [weak self] in self?.tick() }
        signal.resume()
    }
    deinit { signal.cancel() }

    /// Called after source gating. Mailbox contention uses the immediate CPU fallback.
    func offer(shares: SIMD16<Float>, generation: UInt64, now: UInt64)
      -> (result: SIMD16<Float>?, counters: Counters)? {
        let features = AACBandEstimator.features(shares)
        guard let outcome = mailbox.withLockIfAvailable({ state -> (SIMD16<Float>?, Counters, Bool) in
            guard !state.disabled else { return (nil, state.counters, false) }
            if state.latest != nil { state.counters.coalesced &+= 1 }
            state.counters.submitted &+= 1
            state.latest = Request(generation: generation, features: features, offeredAt: now)
            let wake = !state.workerScheduled
            state.workerScheduled = true
            guard state.ready, let p = state.prediction else { return (nil, state.counters, wake) }
            if let rejection = NeuralResultFreshness.rejection(request: features, result: p.request.features,
                currentGeneration: generation, resultGeneration: p.request.generation,
                now: now, completedAt: p.completedAt, offeredAt: p.request.offeredAt) {
                state.counters.rejected &+= 1
                switch rejection {
                case .generation: state.counters.rejectedGeneration &+= 1
                case .timing: state.counters.rejectedTiming &+= 1
                case .features: state.counters.rejectedFeatures &+= 1
                }
                return (nil, state.counters, wake)
            }
            var result = SIMD16<Float>.zero
            for i in 0..<16 { result[i] = shares[i] > 0.000000316 ? min(3, max(-3, p.raw[i])) : 0 }
            state.counters.accepted &+= 1
            return (result, state.counters, wake)
        }) else { return nil }
        if outcome.2 { signal.add(data: 1) }
        return (outcome.0, outcome.1)
    }

    private func predictRaw(_ features: SIMD16<Float>) throws -> SIMD16<Float> {
        guard let model, let input else { throw BackendError.unavailable }
        for i in 0..<16 { input[i] = NSNumber(value: features[i]) }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["features": MLFeatureValue(multiArray: input)])
        let prediction = try model.prediction(from: provider)
        guard let output = prediction.featureValue(for: "correction")?.multiArrayValue,
              output.count == 16 else { throw BackendError.invalidOutput }
        var result = SIMD16<Float>.zero
        for i in 0..<16 {
            let value = output[i].floatValue
            guard value.isFinite else { throw BackendError.invalidOutput }
            result[i] = value
        }
        return result
    }
    private enum BackendError: Error { case unavailable, invalidOutput, parity }
    private func prepare() throws {
        let compiled = url.pathExtension == "mlmodelc" ? url : try MLModel.compileModel(at: url)
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: compiled, configuration: configuration)
        input = try MLMultiArray(shape: [16], dataType: .float32)
        for sample in NeuralInferenceBackend.parityInputs() {
            let raw = try predictRaw(AACBandEstimator.features(sample))
            var candidate = SIMD16<Float>.zero
            for i in 0..<16 { candidate[i] = sample[i] > 0.000000316 ? min(3, max(-3, raw[i])) : 0 }
            // FP16 compute paths can have slightly different rounding; reject
            // substantial differences, including a transposed matrix or bad bias.
            let reference = AACBandEstimator.predict(sample)
            for i in 0..<16 where abs(candidate[i] - reference[i]) > 0.025 { throw BackendError.parity }
        }
        mailbox.withLock { $0.ready = true }
    }
    private func tick() {
        if !attempted {
            attempted = true
            do { try prepare() } catch { fail(); return }
        }
        guard model != nil, let request = mailbox.withLock({ state in
            let latest = state.latest
            state.latest = nil
            state.workerScheduled = false
            return latest
        }) else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= request.offeredAt, now - request.offeredAt <= 250_000_000 else {
            mailbox.withLock { $0.counters.expired &+= 1 }
            return
        }
        if let last = lastRequest, last.generation == request.generation, last.features == request.features,
           now >= lastCompletedAt, now - lastCompletedAt < 180_000_000 { return }
        lastRequest = request
        do {
            let raw = try predictRaw(request.features)
            let completedAt = DispatchTime.now().uptimeNanoseconds
            let elapsed = Double(completedAt - now) / 1_000
            let prediction = Prediction(request: request, raw: raw, completedAt: completedAt, predictionMicroseconds: elapsed)
            lastCompletedAt = completedAt
            mailbox.withLock {
                $0.prediction = prediction
                $0.counters.completed &+= 1
                $0.counters.latestPredictionMicroseconds = prediction.predictionMicroseconds
            }
        } catch { fail() }
    }
    private func fail() {
        model = nil
        input = nil
        mailbox.withLock {
            $0.ready = false
            $0.disabled = true
            $0.latest = nil
            $0.prediction = nil
            $0.counters.failures &+= 1
        }
        signal.cancel()
    }
}
#endif
