import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct AudioEnhancementTests {
    private func render(_ original: [Float], rate: Int = 48_000, mode: AudioEnhancementMode,
                        amount: Float = 1, frames: Int = 256, stereo: Bool = true,
                        interleaved: Bool = true, aacBitrate: Int? = 96_000,
                        spatial: SpatialRenderPolicy = .init(), comparisonDry: Bool = false,
                        speakerVolume: Float? = nil,
                        adjust: (inout AudioEnhancementSettings) -> Void = { _ in }) throws -> ([Float], AudioEnhancementTelemetry) {
        let channels = stereo ? 2 : 1
        let metadata = aacBitrate.map { AudioStreamMetadata(mimeType: "audio/mp4; codecs=mp4a.40.2", bitrate: $0, channels: channels) }
        var processor = try #require(AudioEnhancementProcessor(rate: Double(rate), channels: channels,
            isInterleaved: interleaved, source: .init(metadata: metadata),
            neuralBackend: metadata == nil ? nil : NeuralInferenceBackend(preferAcceleration: false)))
        var samples = original
        var config = AudioEnhancementConfiguration()
        config.settings.mode = mode
        config.spatial = spatial
        config.comparisonDry = comparisonDry
        config.builtInSpeakerVolume = speakerVolume
        config.settings.amount = amount
        config.settings.width = 0.18
        adjust(&config.settings)
        let total = samples.count / channels
        samples.withUnsafeMutableBufferPointer { storage in
            guard let base = storage.baseAddress else { return }
            for offset in Swift.stride(from: 0, to: total, by: frames) {
                let count = min(frames, total - offset)
                let left = interleaved ? base + offset * channels : base + offset
                let right = stereo ? (interleaved ? left + 1 : base + total + offset) : nil
                let stride = interleaved ? channels : 1
                processor.process(left: left, stride: stride, right: right, rightStride: stride, frames: count, configuration: config)
            }
        }
        return (samples, processor.telemetry)
    }

    @Test(arguments: [44_100, 48_000, 96_000])
    func speakerSpacePreservesTheStereoCenterAndDryComparison(rate: Int) throws {
        let input = (0..<(rate / 3)).flatMap { index -> [Float] in
            let angle = 2 * Double.pi * Double(index) / Double(rate)
            let center = Float(0.24 * sin(420 * angle))
            let side = Float(0.13 * sin(1_600 * angle))
            return [center + side, center - side]
        }
        let space = SpatialRenderPolicy(builtInSpeakerSpace: true)
        let (wet, report) = try render(input, rate: rate, mode: .original, spatial: space)
        #expect(report.builtInSpeakerSpaceActive == true && (report.builtInSpeakerSpaceFrames ?? 0) > 0)
        #expect(report.spatialTrackingActive == false)
        var drySideEnergy: Double = 0
        var wetSideEnergy: Double = 0
        var maximumCenterError: Float = 0
        for index in stride(from: 0, to: input.count, by: 2) {
            maximumCenterError = max(maximumCenterError, abs((wet[index] + wet[index + 1]) - (input[index] + input[index + 1])))
            drySideEnergy += pow(Double(input[index] - input[index + 1]), 2)
            wetSideEnergy += pow(Double(wet[index] - wet[index + 1]), 2)
        }
        #expect(maximumCenterError < 0.000001)
        #expect(wetSideEnergy > drySideEnergy * 1.12)
        #expect(wet.allSatisfy { $0.isFinite && abs($0) < 0.9 })
        #expect(try render(input, rate: rate, mode: .maximum, spatial: space, comparisonDry: true).0 == input)
        #expect(try render(input.map { _ in 0 }, rate: rate, mode: .original, spatial: space).0.allSatisfy { $0 == 0 })
    }

    @Test func builtInSpeakerBassTracksVolumeAndReducesEmphasisInDensePassages() throws {
        let rate = 48_000
        let source = (0..<24_000).map { index -> Float in
            let angle = 2 * Double.pi * Double(index) / Double(rate)
            return Float(0.07 * sin(165 * angle) + 0.12 * sin(7_200 * angle))
        }
        let (_, quiet) = try render(source, rate: rate, mode: .maximum, stereo: false, aacBitrate: nil, speakerVolume: 0.22)
        let (_, loud) = try render(source, rate: rate, mode: .maximum, stereo: false, aacBitrate: nil, speakerVolume: 0.9)
        let (_, otherRoute) = try render(source, rate: rate, mode: .maximum, stereo: false, aacBitrate: nil)
        let quietGain = try #require(quiet.builtInSpeakerBassGain)
        let loudGain = try #require(loud.builtInSpeakerBassGain)
        #expect(quietGain > loudGain + 0.10)
        #expect(otherRoute.builtInSpeakerBassGain == nil)
        let clean = SpeakerBassContour.target(volume: 0.22, rms: 0.12, bassShare: 0.08, presenceShare: 0.15, strength: 1, sharedBudget: 0.50)
        let dense = SpeakerBassContour.target(volume: 0.22, rms: 0.35, bassShare: 0.40, presenceShare: 0.40, strength: 1, sharedBudget: 0.50)
        #expect(clean > 0.20 && dense < clean * 0.25)
        #expect(SpeakerBassContour.target(volume: 0.22, rms: 0, bassShare: 0, presenceShare: 0, strength: 1, sharedBudget: 0.50) == 0)
    }

    @Test(arguments: [44_100, 48_000], [64, 128, 256, 512, 1024, 2048])
    func bypassAndZeroAreExactForDecodedPCMAndDifferentBlocks(rate: Int, block: Int) throws {
        let original = (0..<8192).map { Float(sin(Double($0) * 0.155)) * 0.6 }
        #expect(try render(original, rate: rate, mode: .original, frames: block).0 == original)
        #expect(try render(original, rate: rate, mode: .maximum, amount: 0, frames: block).0 == original)
    }

    @Test(arguments: [44_100, 48_000, 96_000])
    func confirmedSpatialSoundUsesDecodedPCMIndependentlyOfEnhancement(rate: Int) throws {
        var input = Array(repeating: Float.zero, count: rate)
        input[rate / 2] = 0.7
        let unconfirmed = SpatialRenderPolicy(mode: .studio)
        let confirmed = SpatialRenderPolicy(mode: .concert, headphonesConfirmed: true)
        #expect(try render(input, rate: rate, mode: .original, spatial: unconfirmed).0 == input)
        let (wet, report) = try render(input, rate: rate, mode: .original, spatial: confirmed)
        #expect(report.mode == .original && report.spatialProcessingActive == true)
        #expect(wet.enumerated().contains { $0.offset.isMultiple(of: 2) == false && abs($0.element) > 0.001 })
        #expect(wet.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(try render(input, rate: rate, mode: .maximum, spatial: confirmed, comparisonDry: true).0 == input)
    }

    @Test(arguments: [256, 4096])
    func maximumAnalysisRateIsIndependentOfCallbackSize(block: Int) throws {
        let samples = (0..<88_200).flatMap { frame -> [Float] in
            let sample = Float(sin(Double(frame) * 0.02)) * 0.15
            return [sample, sample]
        }
        let (_, report) = try render(samples, rate: 44_100, mode: .maximum, frames: block)
        let hz = try #require(report.measuredAnalysisHz)
        #expect(abs(hz - 40) < 0.2)
    }

    @Test func emergencyGuardLeavesNormalBassUntouchedAndAttenuatesSustainedExtremeNoise() {
        var guardDSP = EmergencySignalGuard(rate: 44_100)
        var normal = (0..<4410).map { Float(sin(Double($0) * 2 * .pi * 60 / 44_100)) * 0.8 }
        let original = normal
        normal.withUnsafeMutableBufferPointer { b in
            guardDSP.process(left: b.baseAddress!, stride: 1, right: nil, rightStride: 1, frames: b.count)
        }
        #expect(normal == original)
        var noise = (0..<4410).map { $0.isMultiple(of: 2) ? Float(0.95) : Float(-0.95) }
        noise.withUnsafeMutableBufferPointer { b in
            guardDSP.process(left: b.baseAddress!, stride: 1, right: nil, rightStride: 1, frames: b.count)
        }
        #expect(noise.suffix(1000).allSatisfy { abs($0) < 0.001 })
        #expect(guardDSP.events > 0)
    }

    @Test func emergencyGuardImmediatelyRejectsNonFiniteOrExtremePCMAndRecovers() {
        var guardDSP = EmergencySignalGuard(rate: 44_100)
        var left: [Float] = [0.1, .nan, 0.2, 0.3]
        var right: [Float] = [0.1, 0.1, 0.2, 0.3]
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guardDSP.process(left: l.baseAddress!, stride: 1, right: r.baseAddress!, rightStride: 1, frames: l.count)
            }
        }
        #expect(left.allSatisfy { $0 == 0 })
        #expect(right.allSatisfy { $0 == 0 })
        var safe = [Float](repeating: 0.1, count: 44_100)
        safe.withUnsafeMutableBufferPointer { b in
            guardDSP.process(left: b.baseAddress!, stride: 1, right: nil, rightStride: 1, frames: b.count)
        }
        #expect(safe.suffix(100).allSatisfy { abs($0 - 0.1) < 0.001 })
    }

    @Test func advancedModesIncreaseBassRelativeToMidrangeWithoutIncreasingOverallLevelMuch() throws {
        let rate = 48_000
        let source = (0..<(rate * 4)).map { frame -> Float in
            let t = Double(frame) / Double(rate)
            return Float(0.15 * sin(2 * .pi * 60 * t) + 0.12 * sin(2 * .pi * 1000 * t))
        }
        let (balanced, _) = try render(source, mode: .balanced, stereo: false, aacBitrate: nil) {
            $0.bass = 0.75; $0.dynamics = 0; $0.transient = 0; $0.width = 0; $0.detail = 0
        }
        let (maximum, _) = try render(source, mode: .maximum, stereo: false, aacBitrate: nil) {
            $0.bass = 0.75; $0.dynamics = 0; $0.transient = 0; $0.width = 0; $0.detail = 0
        }
        func magnitude(_ signal: ArraySlice<Float>, hz: Double) -> Double {
            let angle = 2 * Double.pi * hz / Double(rate)
            var real = 0.0, imaginary = 0.0
            for (index, sample) in signal.enumerated() {
                real += Double(sample) * cos(angle * Double(index))
                imaginary += Double(sample) * sin(angle * Double(index))
            }
            return 2 * hypot(real, imaginary) / Double(signal.count)
        }
        let b = balanced.suffix(rate), m = maximum.suffix(rate)
        let relative = 20 * log10((magnitude(m, hz: 60) / magnitude(m, hz: 1000)) /
                                 (magnitude(b, hz: 60) / magnitude(b, hz: 1000)))
        #expect(relative > 0.1)
        #expect(abs(20 * log10(rms(m) / rms(source.suffix(rate)))) < 1.5)
        #expect(maximum.allSatisfy { $0.isFinite && abs($0) <= 1 })
    }

    @Test func adaptiveRefinementReducesDominantMudWithoutInventingSilence() {
        var stage = AdaptiveBandRefinement(rate: 48_000, stereo: true)
        for _ in 0..<4_800 {
            #expect(stage.run(0, 0, dynamics: 1, transient: 1, bassRoom: 1) == .zero)
        }
        var dry: Double = 0
        var wet: Double = 0
        for i in 0..<48_000 {
            let x = Float(0.25 * sin(2 * Double.pi * 260 * Double(i) / 48_000))
            let correction = stage.run(x, -x, dynamics: 1, transient: 0, bassRoom: 0)
            #expect(abs(correction[0] + correction[1]) < 0.000_01)
            if i >= 24_000 {
                dry += Double(x * x)
                let y = x + correction[0]
                wet += Double(y * y)
            }
        }
        let change = 10 * log10(wet / dry)
        #expect(change < -0.5 && change > -5)
    }

    @Test func virtualBassUsesExistingBassAndPreservesOppositePhase() {
        var stage = AdaptiveBandRefinement(rate: 48_000, stereo: true)
        var dryThird = 0.0
        var addedThird = 0.0
        var addedThirdQuadrature = 0.0
        for i in 0..<48_000 {
            let phase = 2 * Double.pi * 55 * Double(i) / 48_000
            let x = Float(0.3 * sin(phase))
            let correction = stage.run(x, -x, dynamics: 0, transient: 0, bassRoom: 0.7)
            #expect(abs(correction[0] + correction[1]) < 0.000_01)
            #expect(abs(correction[0]) < 0.1)
            if i >= 24_000 {
                dryThird += Double(x) * sin(3 * phase)
                addedThird += Double(correction[0]) * sin(3 * phase)
                addedThirdQuadrature += Double(correction[0]) * cos(3 * phase)
            }
        }
        #expect(hypot(addedThird, addedThirdQuadrature) * 2 / 24_000 > 0.001)
        #expect(abs(dryThird) * 2 / 24_000 < 0.003)
        stage.reset()
        for _ in 0..<4_800 {
            #expect(stage.run(0, 0, dynamics: 0, transient: 0, bassRoom: 1) == .zero)
        }
    }

    @Test func spectralRepairRequiresConcentratedSeedEvidence() throws {
        let rate = 48_000.0
        let analyzer = try #require(EnhancementSpectrumAnalyzer(rate: rate, stereo: false))
        let n = analyzer.length
        var tonal: EnhancementSpectrumAnalyzer.Measurement?
        for i in 0..<n {
            let x = Float(0.25 * sin(2 * Double.pi * 128 * Double(i) / Double(n)))
            tonal = analyzer.push(sourceL: x, sourceR: x, outputL: x, outputR: x) ?? tonal
        }
        analyzer.reset()
        var diffuse: EnhancementSpectrumAnalyzer.Measurement?
        for i in 0..<n {
            var x: Double = 0
            for k in 0..<24 {
                let bin = 88 + 4 * k
                x += 0.012 * sin(2 * Double.pi * Double(bin * i) / Double(n) + Double(k * k))
            }
            diffuse = analyzer.push(sourceL: Float(x), sourceR: Float(x), outputL: Float(x), outputR: Float(x)) ?? diffuse
        }
        let tone = try #require(tonal)
        let noise = try #require(diffuse)
        #expect(tone.repairWeight > 0.85)
        #expect(noise.repairWeight < 0.35)
        #expect(noise.repairWeight < tone.repairWeight)
    }

    @Test func sixteenBandControlAndSpectralResynthesisAreCausalAndStereoLinked() throws {
        var bank = AdaptiveSixteenBands(rate: 48_000, stereo: true)
        let convolution = try #require(CausalSpectralReconstruction(rate: 48_000, stereo: true))
        var shares = SIMD16<Float>.zero
        shares[10] = 0.65; shares[9] = 0.05; shares[11] = 0.04; shares[4] = 0.26
        bank.update(shares: shares, dynamics: 1, transient: 0.6, width: 0.04, correlation: -1, tonal: 0.1)
        for _ in 0..<20 { convolution.update(shares: shares, tonal: 0.1, strength: 1) }
        #expect(convolution.active)
        var dry = 0.0, wet = 0.0, tail = 0.0
        for i in 0..<48_000 {
            let x = Float(0.25 * sin(2 * Double.pi * 3500 * Double(i) / 48_000))
            let a = bank.run(x, -x)
            let b = convolution.run(x, -x)
            #expect(abs(a[0] + a[1]) < 0.000_01 && abs(b[0] + b[1]) < 0.000_01)
            if i > 24_000 {
                dry += Double(x*x)
                let y = x + a[0] + b[0]
                wet += Double(y*y)
                tail += Double(b[0]*b[0])
            }
        }
        #expect(tail > 0.000_01)
        #expect(10 * log10(wet / dry) < -0.3)
        convolution.reset(); bank.reset()
        #expect(convolution.run(0, 0) == .zero && bank.run(0, 0) == .zero)
    }

    @Test func momentaryKWeightingReportsGainAndFourHundredMillisecondWindow() throws {
        var a = MomentaryKWeighting(rate: 48_000, stereo: true)
        var b = MomentaryKWeighting(rate: 48_000, stereo: true)
        for i in 0..<48_000 {
            let x = Float(0.2 * sin(2 * Double.pi * 1000 * Double(i) / 48_000))
            a.run(x, x); b.run(x * 0.5, x * 0.5)
            if i == 19_198 { #expect(a.lufs == nil) }
        }
        let dry = try #require(a.lufs), wet = try #require(b.lufs)
        #expect(abs((dry - wet) - 6.0206) < 0.05)
        #expect((-15...(-13)).contains(dry))
        a.reset(); #expect(a.lufs == nil)
    }

    @Test func intersampleLookaheadLimitsPeaksAndBypassIsExact() {
        var limiter = IntersamplePeakLimiter(rate: 48_000)
        for i in 0..<256 {
            let x = Float(i % 4) / 10
            #expect(limiter.run(x, -x, enabled: false) == SIMD2(x, -x))
        }
        limiter.beginBlock()
        var measured: Float = 0
        for i in 0..<4_800 {
            // fs/4, 45-degree phase: sample peaks are lower than the
            // reconstructed sine's continuous peak.
            let x = Float(1.16 * sin(Double.pi * Double(i) / 2 + Double.pi / 4))
            let y = limiter.run(x, -x, enabled: true)
            #expect(abs(y[0] + y[1]) < 0.000_01)
            if i > 512 { measured = max(measured, abs(y[0])) }
        }
        #expect(limiter.latencyFrames == 16)
        #expect(measured < 0.80)
        #expect(limiter.measuredPeak < 1)
        limiter.reset()
        #expect(limiter.latencyFrames == 0)
    }

    @Test func silentMonoAndStereoStaySilent() throws {
        let silence = [Float](repeating: 0, count: 16_384)
        for mode in AudioEnhancementMode.allCases {
            #expect(try render(silence, mode: mode).0 == silence)
            #expect(try render(silence, mode: mode, stereo: false).0 == silence)
        }
        #expect(AudioEnhancementProcessor(rate: 8_000, channels: 1, isInterleaved: true) == nil)
        #expect(AudioEnhancementProcessor(rate: 48_000, channels: 6, isInterleaved: true) == nil)
    }

    @Test func fullSignalPreservesFrameCountAndBoundsEnhancedPeaks() throws {
        var source: [Float] = []
        for i in 0..<36_000 {
            let t = Double(i) / 48_000
            let pulse = i % 6_000 < 60 ? 0.35 : 0
            let level = i < 16_000 ? 1.28 : 0.40
            source.append(Float(level * (0.55 * sin(2 * .pi * 57 * t) + 0.22 * sin(2 * .pi * 440 * t)) + pulse))
            source.append(Float(level * (0.50 * sin(2 * .pi * 63 * t) + 0.20 * sin(2 * .pi * 711 * t)) + pulse))
        }
        for mode in AudioEnhancementMode.allCases where mode != .original {
            let (output, telemetry) = try render(source, mode: mode)
            #expect(output.count == source.count)
            #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
            #expect(zip(output.suffix(10_000), source.suffix(10_000)).contains { abs($0.0 - $0.1) > 0.001 },
                    "\(mode.rawValue) must enhance bass when the input has room")
            #expect(telemetry.active && telemetry.bassApplied)
            #expect(telemetry.measuredAnalysisHz != nil)
            #expect(telemetry.comparisonGain != nil)
        }
    }

    @Test func planarAndInterleavedKeepTheSameChannelOrderAndPhase() throws {
        let left = (0..<12_800).map { Float(sin(Double($0) * 0.12)) * 0.3 }
        let right = (0..<12_800).map { Float(sin(Double($0) * 0.221)) * 0.25 }
        let interleaved = zip(left, right).flatMap { [$0.0, $0.1] }
        let (a, _) = try render(interleaved, mode: .high)
        let (b, _) = try render(left + right, mode: .high, interleaved: false)
        let restored = zip(b.prefix(left.count), b.suffix(right.count)).flatMap { [$0.0, $0.1] }
        #expect(a == restored)

        let opposition = left.flatMap { [$0, -$0] }
        let (output, telemetry) = try render(opposition, mode: .maximum)
        #expect(telemetry.correlation.map { $0 < -0.8 } == true)
        for i in Swift.stride(from: 0, to: output.count, by: 2) {
            #expect(abs(output[i] + output[i + 1]) < 0.000_1)
        }
    }

    @Test func threeSlowBlocksLowerTheBudgetAndPreserveBoundedStatistics() {
        var timing = AudioEnhancementTiming()
        timing.record(nanoseconds: 6_000_000, frames: 256, rate: 48_000, now: 1)
        timing.record(nanoseconds: 7_000_000, frames: 256, rate: 48_000, now: 2)
        #expect(timing.reducedUntil == 0)
        timing.record(nanoseconds: 8_000_000, frames: 256, rate: 48_000, now: 3)
        #expect(timing.reducedUntil == 15_000_000_003 && timing.reducedTo == .high)
        var report = AudioEnhancementTelemetry()
        timing.summarize(&report)
        #expect(report.measuredBlocks == 3 && report.overloads == 3)
        #expect(report.averageMicroseconds == 7_000)
        #expect(report.p99Microseconds == 8_000)
    }

    @Test func earlyHeadroomMissesDoNotRepeatedlyDropTheFullMode() {
        var timing = AudioEnhancementTiming()
        for tick in 1...8 {
            timing.record(nanoseconds: 2_000_000, frames: 256, rate: 48_000, now: UInt64(tick))
        }
        var report = AudioEnhancementTelemetry()
        timing.summarize(&report)
        #expect(report.overloads == 8)
        #expect(report.maximumModeFrames == 8 * 256)
        #expect(timing.reducedUntil == 0)
    }

    @Test func resourceBudgetKeepsTheRequestedSettingsAndHonorsSystemLimits() {
        let request = AudioEnhancementMode.maximum
        var state = AudioEnhancementResources()
        var configuration = AudioEnhancementConfiguration()
        configuration.settings.mode = request
        #expect(state.budget.mode == request && state.budget.reason == nil)
        state.buffering = true
        #expect(state.budget.mode == .light && state.budget.reason == .buffering)
        state.thermalState = .serious
        #expect(state.budget.mode == .light && state.budget.reason == .thermal)
        state.thermalState = .critical
        #expect(state.budget.mode == .original && state.budget.reason == .thermal)
        state.memoryPressure = true
        #expect(state.budget.mode == .original && state.budget.reason == .memoryPressure)
        state.externalOutput = true
        #expect(state.budget.mode == .original && state.budget.reason == .externalOutput)
        configuration.ceiling = state.budget.mode
        #expect(configuration.mode == .original && configuration.settings.mode == request)
        configuration.ceiling = AudioEnhancementResources().budget.mode
        #expect(configuration.mode == request)
    }

    @Test(arguments: [64_000, 192_000])
    func stereoAACRoundTripUsesRealDecodedSamples(bitrate: Int) throws {
        let rate = 48_000.0
        let length: AVAudioFrameCount = 96_000
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: length))
        let planes = try #require(buffer.floatChannelData)
        buffer.frameLength = length
        var reference = [Float]()
        reference.reserveCapacity(Int(length) * 2)
        for frame in 0..<Int(length) {
            let time = Double(frame) / rate
            let beat = exp(-Double(frame % 12_000) / 510)
            let bass = sin(2 * .pi * 59 * time) * (0.16 + 0.24 * beat)
            let vocal = sin(2 * .pi * 440 * time) * 0.12 + sin(2 * .pi * 3_380 * time) * 0.044
            let cymbal = (sin(2 * .pi * 7_200 * time) + sin(2 * .pi * 10_400 * time)) * beat * 0.033
            let left = Float(bass + vocal + cymbal)
            let right = Float(bass - cymbal + vocal * 0.75 + sin(2 * .pi * 625 * time) * 0.07)
            planes[0][frame] = left
            planes[1][frame] = right
            reference.append(contentsOf: [left, right])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let writer = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: bitrate],
                commonFormat: .pcmFormatFloat32, interleaved: false)
            try writer.write(from: buffer)
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let decoded = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: decoded)
        let input = try #require(decoded.floatChannelData)
        let pcm = (0..<Int(decoded.frameLength)).flatMap { [input[0][$0], input[1][$0]] }
        #expect(decoded.format.channelCount == 2 && decoded.format.sampleRate == rate)
        #expect(decoded.frameLength >= length - 2_048)
        #expect(try render(pcm, mode: .original, aacBitrate: bitrate).0 == pcm)
        let (wet, report) = try render(pcm, mode: .high, aacBitrate: bitrate)
        #expect(wet.count == pcm.count)
        #expect(wet.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(try #require(report.comparisonGain) > 0)
        let referenceRMS = rms(reference.suffix(48_000))
        let decodedRMS = rms(pcm.suffix(48_000))
        let enhancedRMS = rms(wet.suffix(48_000))
        let differenceDB = 20 * log10(enhancedRMS / decodedRMS)
        #expect(abs(differenceDB) < 1.5)
        #expect(zip(wet.suffix(48_000), pcm.suffix(48_000)).contains { abs($0.0 - $0.1) > 0.001 })
        #expect(report.mode == .high && report.active)
        print("Stereo AAC \(bitrate) bits/s requested at 48000 Hz. RMS reference \(referenceRMS), decoded \(decodedRMS), enhanced \(enhancedRMS). Enhanced/decoded \(differenceDB) dB.")
    }

    @Test func localAACTrackRecoveryMeasuresRealFileWithoutNetwork() async throws {
        let rate = 44_100.0
        let frames: AVAudioFrameCount = 88_200
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        let planes = try #require(buffer.floatChannelData)
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            let x = Float(0.25 * sin(2 * .pi * 3020 * Double(i) / rate))
            planes[0][i] = x; planes[1][i] = x * 0.8
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let writer = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 96_000
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
            try writer.write(from: buffer)
        }
        let stream = ResolvedStream(videoId: "local", url: url, userAgent: "", itag: 0,
                                    contentLength: nil, duration: nil, loudnessDb: nil, expiresAt: nil)
        let recovered = try #require(await LocalAudioMetadata.recover(stream))
        #expect(recovered.codec == "AAC")
        #expect(recovered.sampleRate == rate && recovered.channels == 2)
        #expect(recovered.recoveredFromFile == true)
        let bitrate = try #require(recovered.bitrate)
        #expect(bitrate > 0 && recovered.bitrateIsEstimated == true)
        #expect(AudioEnhancementSource(metadata: recovered).compressed)
    }

    @Test(arguments: [nil, 256_000] as [Int?])
    func harmonicDetailUsesDecodedPCMRegardlessOfBitrateMetadata(bitrate: Int?) throws {
        let samples = (0..<96_000).map { Float(sin(Double($0) * 0.395)) * 0.28 }
        let (_, report) = try render(samples, mode: .maximum, stereo: false, aacBitrate: bitrate)
        #expect(report.harmonicStatus == .active)
        #expect(report.detailApplied && report.harmonicOversampling == 4)
    }

    @Test func oldAudioModesMigrateWithoutEnablingAnOriginalProfile() throws {
        for (oldMode, amount, active) in [("original", 0.9, false), ("light", 0.0, false), ("balanced", 0.9, true), ("maximum", 0.9, true)] {
            let legacy = Data("{\"mode\":\"\(oldMode)\",\"amount\":\(amount)}".utf8)
            let settings = try JSONDecoder().decode(AudioEnhancementSettings.self, from: legacy)
            #expect(settings.isEnabled == active)
            #expect(settings.mode == (active ? .maximum : .original))
            #expect(settings.style == .automatic)
        }
    }

    @Test func highQualityPCMAndLowFrequencyAACDoNotTriggerHarmonics() throws {
        let low = (0..<48_000).flatMap { frame -> [Float] in
            let sample = Float(sin(2 * .pi * 60 * Double(frame) / 48_000)) * 0.25
            return [sample, sample]
        }
        let (filtered, lowReport) = try render(low, mode: .maximum) {
            $0.bass = 0; $0.dynamics = 0; $0.transient = 0; $0.width = 0
        }
        #expect(!lowReport.detailApplied)
        #expect(lowReport.confidence < 0.01)
        #expect(zip(filtered, low).allSatisfy { abs($0.0 - $0.1) < 0.000_1 })

        let bright = (0..<24_000).map { Float(sin(2 * .pi * 10_000 * Double($0) / 48_000)) * 0.21 }
        let (untouched, pcmReport) = try render(bright, mode: .maximum, stereo: false, aacBitrate: nil) {
            $0.bass = 0; $0.dynamics = 0; $0.transient = 0
        }
        #expect(!pcmReport.detailApplied)
        #expect(zip(untouched, bright).allSatisfy { abs($0.0 - $0.1) < 0.000_1 })
    }

    @Test func playbackTapWritesToTheActualAudioBufferAndResetsCleanly() {
        let control = AudioEnhancementControl()
        let tap = TransitionDSP(label: "enhancement tap acceptance", enhancementControl: control)
        let format = AudioStreamBasicDescription(mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        tap.prepare(format)
        defer { tap.unprepare() }
        let radiansPerSample = 2 * Double.pi * 60.0 / 48_000.0
        let source: [Float] = (0..<4_000).map { index in
            Float(sin(Double(index) * radiansPerSample) * 0.22)
        }
        func apply(_ input: [Float]) -> [Float] {
            var output = input
            output.withUnsafeMutableBufferPointer { pcm in
                var buffer = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(pcm.count * MemoryLayout<Float>.stride),
                                         mData: pcm.baseAddress.map { UnsafeMutableRawPointer($0) })
                _ = withUnsafeMutablePointer(to: &buffer) { pointer in
                    tap.processEnhancement(UnsafeMutableBufferPointer(start: pointer, count: 1), frames: pcm.count)
                }
            }
            return output
        }
        #expect(apply(source) == source)
        control.mailbox.withLock { $0.settings.setEnabled(true); $0.settings.selectStyle(.punchy) }
        for _ in 0..<8 { _ = apply(source) }
        let output = apply(source)
        #expect(tap.enhancementTelemetry.active)
        #expect(zip(output, source).contains { abs($0.0 - $0.1) > 0.001 })
        control.mailbox.withLock { $0.settings = .init(); $0.resetRevision += 1 }
        #expect(apply(source) == source)
        #expect(!tap.enhancementTelemetry.active)
    }

    @Test(arguments: [40, 60, 100, 440, 1_000, 10_000])
    func singleTonesRetainEnergyWithinTheBoundedGainBudget(frequency: Int) throws {
        let input = (0..<48_000).map { Float(sin(2 * .pi * Double(frequency * $0) / 48_000)) * 0.28 }
        let (output, _) = try render(input, mode: .balanced, stereo: false, aacBitrate: nil)
        let gain = 20 * log10(rms(output.suffix(12_000)) / rms(input.suffix(12_000)))
        #expect((-2...2).contains(gain))
        #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
    }

    @Test func sweepNoiseAndImpulseRemainBoundedWithoutInventedAudioDuringSilence() throws {
        let rate = 48_000
        var seed: UInt64 = 1
        var pink: Float = 0
        let active = (0..<rate).map { sample -> Float in
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let white = Float(seed >> 48) / 32_767.5 - 1
            pink = pink * 0.965 + white * 0.035
            let t = Double(sample) / Double(rate)
            let sweep = Float(sin(2 * .pi * (35 * t + 8_000 * t * t)))
            let impulse: Float = sample == 13_369 ? 0.96 : 0
            return 0.24 * sweep + 0.15 * white + 0.14 * pink + impulse
        }
        let input = [Float](repeating: 0, count: 12_000) + active + [Float](repeating: 0, count: 24_000)
        let (output, _) = try render(input, mode: .maximum, stereo: false,
                                     aacBitrate: nil)
        #expect(output.count == input.count)
        #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
        #expect(output.prefix(12_000).allSatisfy { $0 == 0 })
        #expect(output.suffix(12_000).allSatisfy { abs($0) < 0.000_1 })
        #expect(rms(output.suffix(36_000).prefix(12_000)) > 0.08)
    }

    @Test(arguments: [2, 4])
    func oversampledNonlinearitySuppressesAboveNyquistAlias(factor: Int) {
        let rate = 44_100.0
        var oversampled = OversampledHarmonic(rate: rate, factor: factor)
        var aliased: [Float] = []
        var reference: [Float] = []
        for i in 0..<44_100 {
            let x = Float(0.4 * sin(2 * Double.pi * 15_000 * Double(i) / rate))
            aliased.append(oversampled.run(x, cubicMix: 0))
            reference.append(x * x)
        }
        func magnitude(_ signal: ArraySlice<Float>) -> Double {
            var real = 0.0, imaginary = 0.0
            for (i, x) in signal.enumerated() {
                let a = 2 * Double.pi * 14_100 * Double(i) / rate
                real += Double(x) * cos(a); imaginary += Double(x) * sin(a)
            }
            return hypot(real, imaginary)
        }
        #expect(magnitude(aliased.suffix(22_050)) < magnitude(reference.suffix(22_050)) * 0.55)
        #expect(aliased.allSatisfy { $0.isFinite })
    }

    @Test func fftMeasuresBeforeAndAfterAndDoesNotCancelOppositeStereo() throws {
        let rate = 48_000.0
        let analyzer = try #require(EnhancementSpectrumAnalyzer(rate: rate, stereo: true))
        var measured: EnhancementSpectrumAnalyzer.Measurement?
        for i in 0..<analyzer.length {
            let t = Double(i) / rate
            let dry = Float(0.3 * sin(2 * .pi * 3000 * t))
            let wet = dry + Float(0.025 * sin(2 * .pi * 9000 * t))
            measured = analyzer.push(sourceL: dry, sourceR: -dry, outputL: wet, outputR: -wet) ?? measured
        }
        let result = try #require(measured)
        #expect(abs(try #require(result.sourceUpperHz) - 3000) < 150)
        #expect(abs(try #require(result.outputUpperHz) - 9000) < 150)
        #expect(try #require(result.outputHighShare) > #require(result.sourceHighShare))
        #expect(result.repairWeight > 0.9)
        #expect(try #require(result.sourceSeedShare) > 0.9)
        #expect(abs(try #require(result.bandDelta.mid)) < 0.1)
    }

    @Test(arguments: [44_100, 48_000])
    func harmonicDetailAddsABoundedBandWithoutChangingTheDryFundamental(rate: Int) throws {
        let source = (0..<(rate * 2)).map { Float(sin(2 * .pi * 3_020 * Double($0) / Double(rate))) * 0.40 }
        let (enhanced, report) = try render(source, rate: rate, mode: .maximum, stereo: false, aacBitrate: 48_000) {
            $0.bass = 0; $0.dynamics = 0; $0.transient = 0; $0.detail = 1
        }
        func magnitude(_ signal: ArraySlice<Float>, hz: Double) -> Double {
            let angle = 2 * Double.pi * hz / Double(rate)
            var real = 0.0, imaginary = 0.0
            for (index, sample) in signal.enumerated() {
                real += Double(sample) * cos(angle * Double(index))
                imaginary += Double(sample) * sin(angle * Double(index))
            }
            return 2 * hypot(real, imaginary) / Double(signal.count)
        }
        let window = enhanced.suffix(rate / 2)
        let harmonic = magnitude(window, hz: 6_040)
        #expect(report.detailApplied)
        #expect(report.harmonicOversampling == 4)
        #expect(report.spectralWindowFrames == 2048)
        #expect(try #require(report.enhancedHighBandShare) > #require(report.sourceHighBandShare))
        #expect(abs(magnitude(window, hz: 3_020) - 0.40) < 0.005)
        #expect((0.001...0.018).contains(harmonic))
        #expect(magnitude(window, hz: 12_080) < harmonic * 0.1)
        #expect(abs(window.reduce(0, +) / Float(window.count)) < 0.000_1)
        print("Harmonic detail at \(rate) Hz, measured second harmonic \(harmonic), 3020 Hz input at 0.4 FS.")
    }

    @Test func elapsedCallbackBudgetForEveryMode() throws {
        let rate = 48_000
        let frames = 256
        var source = [Float](repeating: 0, count: frames * 2)
        for frame in 0..<frames {
            let angle = 2 * Double.pi * Double(frame) / Double(frames)
            let seed = sin(angle * 16) * 0.34
            source[frame * 2] = Float(seed + sin(angle) * 0.07)
            source[frame * 2 + 1] = Float(seed * 0.93 + cos(angle) * 0.05)
        }
        let metadata = AudioStreamMetadata(mimeType: "audio/mp4; codecs=mp4a.40.2", bitrate: 96_000, channels: 2)
        let format = AudioEnhancementSource(metadata: metadata)
        for mode in AudioEnhancementMode.allCases {
            var processor = try #require(AudioEnhancementProcessor(rate: Double(rate), channels: 2, isInterleaved: true, source: format))
            var config = AudioEnhancementConfiguration()
            config.settings.mode = mode
            var audio = source
            var timing = AudioEnhancementTiming()
            audio.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                for _ in 0..<1_875 {
                    for index in source.indices { base[index] = source[index] }
                    let started = DispatchTime.now().uptimeNanoseconds
                    processor.process(left: base, stride: 2, right: base + 1, rightStride: 2, frames: frames, configuration: config)
                    let finished = DispatchTime.now().uptimeNanoseconds
                    timing.record(nanoseconds: finished - started, frames: frames, rate: Double(rate), now: finished, mode: mode)
                }
            }
            var report = processor.telemetry
            timing.summarize(&report)
            #expect(report.measuredBlocks == 1_875)
            if mode.rank >= 3 { #expect(report.detailApplied) }
            #expect(try #require(report.p99Microseconds) >= #require(report.p95Microseconds))
            print("Enhancement benchmark \(mode.rawValue), 48000 Hz stereo, 256 frames, \(report.measuredBlocks) blocks. Avg/P95/P99/max µs \(report.averageMicroseconds ?? 0)/\(report.p95Microseconds ?? 0)/\(report.p99Microseconds ?? 0)/\(report.maxMicroseconds ?? 0). Budget exceedances \(report.overloads).")
        }
    }

    private func rms(_ samples: ArraySlice<Float>) -> Double {
        sqrt(samples.reduce(0.0) { energy, sample in energy + Double(sample) * Double(sample) } / Double(samples.count))
    }

    @Test func oldProfilesKeepTheirEQAndNewProfilesRoundTripWithTheEngine() throws {
        let old = try JSONDecoder().decode(SoundSettings.self, from: Data(#"{"bassBoostDB":4,"outputLimit":0.5}"#.utf8))
        #expect(old.bassBoostDB == 4 && old.outputLimit == 0.5 && old.enhancement.mode == .original)
        var selected = old
        selected.enhancement.setEnabled(true)
        selected.enhancement.selectStyle(.smooth)
        let profile = SoundProfile(name: "Headphones", settings: selected, preset: .off)
        let saved = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(SoundProfile.self, from: saved) == profile)
    }
}
