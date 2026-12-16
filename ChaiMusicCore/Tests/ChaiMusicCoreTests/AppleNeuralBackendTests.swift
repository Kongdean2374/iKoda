import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct AppleNeuralBackendTests {
    @Test func nativeAndBNNSUseTheSameWeights() {
        let backend = NeuralInferenceBackend(preferAcceleration: true, preferCoreML: false)
        for input in NeuralInferenceBackend.parityInputs() {
            #expect(NeuralInferenceBackend.matches(backend.predict(input), AACBandEstimator.predict(input)))
        }
        #if canImport(Accelerate)
        #expect(backend.name == "bnns-cpu")
        #expect(backend.failures == 0)
        #endif
    }
    #if canImport(CoreML) && canImport(os)
    @Test func bundledCoreMLModelProducesFreshPredictions() async throws {
        let url = try #require(CoreMLAsyncBackend.bundledURL(), "The trained Core ML resource must ship with ChaiMusicCore")
        let backend = CoreMLAsyncBackend(url: url)
        let shares = SIMD16<Float>(repeating: 1.0 / 16)
        let started = ContinuousClock.now
        var result: SIMD16<Float>?
        while ContinuousClock.now - started < .seconds(15) {
            if let sample = backend.offer(shares: shares, generation: 1, now: DispatchTime.now().uptimeNanoseconds) {
                #expect(sample.counters.failures == 0)
                if let prediction = sample.result { result = prediction; break }
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        let actual = try #require(result, "Core ML worker must produce an actual fresh result")
        let reference = AACBandEstimator.predict(shares)
        for i in 0..<16 { #expect(abs(actual[i] - reference[i]) <= 0.025) }
        let afterSeek = backend.offer(shares: shares, generation: 2, now: DispatchTime.now().uptimeNanoseconds)
        #expect(afterSeek?.result == nil)
    }
    #endif
    @Test func summaryIgnoresPausedAndInvalidMeasurements() {
        var summary = DiagnosticCaptureSummary()
        summary.append(values: ["peak": 0.5], mode: "maximum", limit: nil, playing: true, buffering: false, blocks: 1, overloads: 0)
        summary.append(values: ["peak": 0.9], mode: "light", limit: "callbackBudget", playing: false, buffering: true, blocks: 1, overloads: 0)
        summary.append(values: ["peak": .nan], mode: "maximum", limit: nil, playing: true, buffering: false, blocks: 2, overloads: 1)
        #expect(summary.metric["peak"]?.mean == 0.5)
        #expect(summary.metric["peak"]?.count == 1)
        #expect(summary.observedBufferingSamples == 1)
        #expect(summary.maximumOverloadCounter == 1)
    }
    @Test func finalTapIntervalsRetainTransientPeaksAndWeightedRMS() throws {
        var first = DiagnosticTapInterval()
        var second = DiagnosticTapInterval()
        first.append(start: 0, end: 0.01, frames: 480, samples: 960,
                     squareSum: 9.6, peak: 0.2, truePeak: nil, eqGain: 1,
                     callbackMicroseconds: 150, deadlineMicroseconds: 10_000)
        second.append(start: 0.01, end: 0.02, frames: 480, samples: 960,
                      squareSum: 38.4, peak: 0.99, truePeak: 1.01, eqGain: 2.5,
                      callbackMicroseconds: 12_000, deadlineMicroseconds: 10_000, minimumLimiterGain: 0.68)
        first.merge(second)
        #expect(first.blocks == 2 && first.scalarSamples == 1920)
        #expect(first.samplePeak == 0.99 && first.estimatedTruePeak == 1.01)
        #expect(first.minEQRecoveryGain == 1 && first.maxEQRecoveryGain == 2.5)
        #expect(first.minimumLimiterGain == 0.68)
        #expect(first.overDeadlineBlocks == 1 && first.maximumCallbackMicroseconds == 12_000)
        let rms = try #require(first.itemRMS)
        #expect(abs(rms - sqrt(48.0 / 1920)) < 1e-12)
        let restored = try JSONDecoder().decode(DiagnosticTapInterval.self, from: JSONEncoder().encode(first))
        #expect(restored == first)
    }
    @Test func conventionalSpatialPreferencesRoundTripAndNeverStoreRouteConfirmation() throws {
        let saved = SpatialPreferences(mode: .concert, headTracking: true, calibration: .init())
        let encoded = try JSONEncoder().encode(saved)
        #expect(try JSONDecoder().decode(SpatialPreferences.self, from: encoded) == saved)
        let document = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(document.keys) == ["mode", "headTracking", "calibration"])
        var speaker = saved
        speaker.builtInSpeakerSpace = true
        #expect(try JSONDecoder().decode(SpatialPreferences.self, from: JSONEncoder().encode(speaker)) == speaker)
        var route = SpatialRenderPolicy(mode: saved.mode, yaw: 0.7, yawTime: 1)
        #expect(!route.headphones && route.freshYaw(now: 2) == nil)
        route.headphonesConfirmed = true
        #expect(route.freshYaw(now: 500_000_002) == nil)
    }

    @Test func waveformRepairAdaptsToMeasuredTrebleWithoutBoostingBroadbandEnergy() {
        let sparse = AACRepairDetailPolicy.strength(configured: 0.85, highBandShare: 0.001, tonalConcentration: 0.30)
        let brightTonal = AACRepairDetailPolicy.strength(configured: 0.85, highBandShare: 0.06, tonalConcentration: 0.35)
        let brightDiffuse = AACRepairDetailPolicy.strength(configured: 0.85, highBandShare: 0.06, tonalConcentration: 0.02)
        #expect(sparse == 0.85)
        #expect(brightDiffuse > 0 && brightDiffuse < brightTonal && brightTonal < sparse)
        #expect(AACRepairDetailPolicy.strength(configured: .nan, highBandShare: 0.10, tonalConcentration: 0.05) == 0)
    }

    @Test func neuralDiagnosticsDistinguishFeatureTimingAndGenerationRejection() {
        let input = SIMD16<Float>(repeating: 0.2)
        let changed = SIMD16<Float>(repeating: 0.23)
        #expect(NeuralResultFreshness.rejection(request: input, result: changed, currentGeneration: 1, resultGeneration: 1,
            now: 100_000_000, completedAt: 50_000_000, offeredAt: 1) == .features)
        #expect(NeuralResultFreshness.rejection(request: input, result: input, currentGeneration: 1, resultGeneration: 1,
            now: 400_000_000, completedAt: 399_000_000, offeredAt: 1) == .timing)
        #expect(NeuralResultFreshness.rejection(request: input, result: input, currentGeneration: 2, resultGeneration: 1,
            now: 100_000_000, completedAt: 50_000_000, offeredAt: 1) == .generation)
    }

    @Test func oldInferenceCannotBeRevivedByRecentCompletion() {
        let input = SIMD16<Float>(repeating: 0.2)
        #expect(!NeuralResultFreshness.accepts(request: input, result: input,
            currentGeneration: 1, resultGeneration: 1, now: 400_000_000,
            completedAt: 399_999_999, offeredAt: 1))
    }
    @Test func waveformRepairIsBoundedAndRateGated() {
        for rate in [44100.0, 48000.0, 96000.0, 32000.0] {
            var repair = AACWaveformRepair(rate: rate, stereo: true)
            for i in 0..<4096 {
                let sample = Float(sin(2 * Double.pi * 3500 * Double(i) / rate)) * 0.4
                let residual = repair.run(sample, -sample, enabled: true, strength: 1)
                #expect(residual[0].isFinite && abs(residual[0]) <= 0.025)
                #expect(abs(residual[0] + residual[1]) < 0.000001)
            }
            #expect(rate == 32000 ? repair.frames == 0 : repair.peak > 0)
            repair.reset()
            #expect(repair.run(0.2, -0.2, enabled: false, strength: 1) == .zero)
        }
    }
}
