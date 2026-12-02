import AudioToolbox
import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct AudioVisualizationOverhaulTests {
    private func tone(_ frequency: Double, rate: Double, count: Int = 8192,
                      amplitude: Double = 0.5) -> [Float] {
        (0..<count).map { Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    @Test func measuredFrequenciesUseThreeWindowsWithStableConfiguration() throws {
        let engine = AudioVisualizationAnalyzer()
        for rate: Double in [32_000, 44_100, 48_000, 96_000] {
            let maximum = min(20_000, rate / 2)
            for hz: Double in [20, 40, 60, 100, 440, 1000, 5000, 10000] {
                let sample = tone(hz, rate: rate)
                let result = try #require(engine.spectrum(sample[...], sampleRate: rate, constrained: false, updateBass: true))
                #expect(result.lengths == [8192, 4096, 1024])
                let band = try #require(result.bands.indices.max { result.bands[$0] < result.bands[$1] })
                let estimated = 20 * pow(maximum / 20, (Double(band) + 0.5) / 256)
                #expect(abs(hz - estimated) <= max(15, hz * 0.065))
                #expect((0.28...0.53).contains(result.bands[band]))
                #expect(result.interpolated > 0 && result.interpolated < result.bands.count)
            }
        }
        #expect(engine.setupCount == 3)
    }

    @Test func broadbandAndDCDoNotCreateMappingHolesOrFakeEnergy() throws {
        let engine = AudioVisualizationAnalyzer()
        var generator: UInt64 = 42
        let broadband: [Float] = (0..<8192).map { _ in
            generator = 2_862_933_555_777_941_757 &* generator &+ 3_037_000_493
            return (Float(generator >> 48) / 65535 - 0.5) * 0.8
        }
        let noise = try #require(engine.spectrum(broadband[...], sampleRate: 48_000, constrained: false, updateBass: true))
        #expect(noise.bands.allSatisfy { $0 > 0 && $0.isFinite })
        for level: Float in [0, 0.125] {
            let dc = Array(repeating: level, count: 8192)
            let frame = try #require(engine.spectrum(dc[...], sampleRate: 48_000, constrained: false, updateBass: true))
            #expect(frame.bands.allSatisfy { $0 < 0.000_01 })
        }
        let reduced = try #require(engine.spectrum(broadband[...], sampleRate: 48_000, constrained: true, updateBass: true))
        #expect(reduced.lengths == [4096, 2048, 1024])
    }

    @Test func bassPeakIsMeasuredSeparatelyFromDisplayedInterpolation() throws {
        let engine = AudioVisualizationAnalyzer()
        for rate: Double in [44_100, 48_000] {
            let samples = tone(60, rate: rate)
            let measured = try #require(engine.spectrum(samples[...], sampleRate: rate, constrained: false, updateBass: true))
            let peak = try #require(measured.strongestMeasuredBassHz)
            #expect(abs(peak - 60) <= rate / 8192)
            #expect((measured.strongestMeasuredBassAmplitude ?? 0) > 0.4)
            #expect(measured.unresolved == 0 && measured.interpolated > 0)
        }
        let reducedWindow = tone(100, rate: 96_000, count: 1024)
        let constrained = try #require(engine.spectrum(reducedWindow[...], sampleRate: 96_000,
                                                       constrained: true, updateBass: true))
        #expect(constrained.unresolved > 0)
        #expect(constrained.bands.prefix(constrained.unresolved).allSatisfy { $0 == 0 })
        let heights = [20.0, 40.0, 60.0, 80.0].map {
            AudioVisualizationDisplay.energyHeight(0.035, range: 62, gainDB: 0, frequency: $0)
        }
        #expect(Set(heights).count == 1)
    }

    @Test func squareWaveAndLogarithmicSweepPreserveHarmonicsAndTransitions() throws {
        let engine = AudioVisualizationAnalyzer()
        let rate = 48_000.0
        let square = tone(440, rate: rate).map { $0 >= 0 ? Float(0.2) : -0.2 }
        let harmonics = try #require(engine.spectrum(square[...], sampleRate: rate, constrained: false, updateBass: true))
        func maximum(_ frame: AudioVisualizationAnalyzer.Spectrum, around frequency: Double, tolerance: Double) -> Float {
            let magnitude = frame.bands.enumerated().compactMap { index, value -> Float? in
                let center = 20 * pow(frame.maximumHz / 20, (Double(index) + 0.5) / 256)
                return abs(center - frequency) <= tolerance ? value : nil
            }
            return magnitude.max() ?? 0
        }
        #expect(maximum(harmonics, around: 440, tolerance: 25) > 0.22)
        #expect(maximum(harmonics, around: 1320, tolerance: 65) > 0.069)
        #expect(maximum(harmonics, around: 880, tolerance: 65) < 0.01)
        // Slow at each crossover so both analysis windows contain nearby frequencies.
        for frequency in [155.0, 205, 280, 1410, 1810, 2300] {
            var phase = 0.0
            let sweep = (0..<8192).map { index -> Float in
                let ratio = Double(index) / 8191
                phase += 2 * Double.pi * frequency * pow(1.04, ratio - 0.5) / rate
                return Float(0.44 * sin(phase))
            }
            let band = try #require(engine.spectrum(sweep[...], sampleRate: rate, constrained: false, updateBass: true))
            #expect(maximum(band, around: frequency, tolerance: max(15, frequency * 0.06)) > 0.28)
        }
    }

    @Test func displayDensityAndSoftKneeRetainOrderedDynamicRange() {
        for bands in AudioVisualizationDisplay.densities {
            #expect(AudioVisualizationDisplay.density(preference: bands, width: 750, scale: 3, spacing: 1, limit: 256) == bands)
        }
        let compact = AudioVisualizationDisplay.density(preference: 0, width: 90, scale: 3, spacing: 1, limit: 256)
        let wide = AudioVisualizationDisplay.density(preference: 0, width: 700, scale: 3, spacing: 1, limit: 256)
        #expect(compact < wide && wide >= 192)
        let heights = [Float(0), 0.000_01, 0.006, 0.06, 0.25, 0.5, 1, 2].map {
            AudioVisualizationDisplay.energyHeight($0, range: 62, gainDB: 6)
        }
        #expect(heights[0] == 0 && heights[1] == 0)
        for i in 2..<heights.count { #expect(heights[i] > heights[i - 1] && heights[i] < 1) }
        #expect(AudioVisualizationDisplay.oscilloscopeY(0.8, gain: 3) < AudioVisualizationDisplay.oscilloscopeY(1, gain: 3))
    }

    @Test func stereoSpectrumMeasuresBothChannelsWithoutPhaseCancellation() throws {
        let engine = AudioVisualizationAnalyzer()
        let rate = 48_000.0
        let bass = tone(60, rate: rate)
        let treble = tone(5000, rate: rate, amplitude: 0.4)
        let mono = try #require(engine.spectrum(bass[...], sampleRate: rate, constrained: false, updateBass: true))
        let inverted = bass.map { -$0 }
        let opposite = try #require(engine.spectrum(bass[...], rightChannel: inverted[...], sampleRate: rate,
                                                     constrained: false, updateBass: true))
        #expect(zip(mono.bands, opposite.bands).allSatisfy { abs($0.0 - $0.1) < 0.000_1 })
        let stereo = try #require(engine.spectrum(bass[...], rightChannel: treble[...], sampleRate: rate,
                                                   constrained: false, updateBass: true))
        func range(_ lower: Double, _ upper: Double) -> Range<Int> {
            let start = Int(256 * log(lower / 20) / log(stereo.maximumHz / 20))
            let end = Int(256 * log(upper / 20) / log(stereo.maximumHz / 20)) + 1
            return start..<end
        }
        #expect((stereo.bands[range(45, 75)].max() ?? 0) > 0.29)
        #expect((stereo.bands[range(4700, 5300)].max() ?? 0) > 0.23)
        #expect((stereo.bands[range(500, 700)].max() ?? 1) < 0.002)
        #expect(engine.setupCount == 3)
    }

    @Test func attackAndReleaseUseElapsedTimeAtAllDisplayRates() {
        for fps in [30, 60, 80, 120] {
            let time = 1 / Double(fps)
            let attack = AudioVisualizationAnalysis.smoothingFactor(interval: time, timeConstant: 0.02)
            let release = AudioVisualizationAnalysis.smoothingFactor(interval: time, timeConstant: 0.16)
            var value: Float = 0
            for _ in 0..<(fps / 10) { value += (1 - value) * attack }
            #expect(abs(value - Float(1 - exp(-0.1 / 0.02))) < 0.000_01)
            let peak = value
            for _ in 0..<(fps / 5) { value -= value * release }
            #expect(abs(value - peak * Float(exp(-0.2 / 0.16))) < 0.000_01)
        }
    }

    private func push(_ input: AudioVisualizationInput, left: [Float], right: [Float], end: Double,
                      rate: Double = 48_000) {
        var samples = zip(left, right).flatMap { [$0.0, $0.1] }
        samples.withUnsafeMutableBytes {
            var buffer = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32($0.count), mData: $0.baseAddress)
            withUnsafeMutablePointer(to: &buffer) {
                input.capture(.init(start: $0, count: 1), frames: left.count, rate: rate, end: end)
            }
        }
    }

    @Test func stereoScopeHistoryAndDiscontinuityUseActualPCM() throws {
        let input = AudioVisualizationInput()
        var left: [Float] = [], right: [Float] = []
        #expect(input.copyPCM(left: &left, right: &right, after: nil, near: 1) == nil)
        let source = tone(440, rate: 48_000, count: 4096)
        push(input, left: source, right: source.map { -$0 }, end: 1)
        let first = try #require(input.copyPCM(left: &left, right: &right, after: nil, near: 1))
        #expect(first.channels == 2 && first.availableFrames == 4096)
        var engine = AudioVisualizationPCMAnalysis()
        let wave = engine.update(left: left, right: right, position: first, windowMS: 20, points: 2048, trigger: true, channel: 3)
        #expect(wave.waveform.count == 2048 && wave.waveformRight.count == 2048)
        #expect(wave.triggerFound)
        #expect(zip(wave.waveform, wave.waveformRight).allSatisfy { abs($0.0 + $0.1) < 0.000_1 })
        #expect(wave.rms > 0.33 && wave.peak > 0.49)
        let mono = engine.update(left: left, right: right, position: first, windowMS: 20, points: 512, trigger: true, channel: 0)
        #expect(mono.waveform.count == 512)
        #expect(mono.waveform.contains { $0 > 0.49 })
        let nextEnd = 1 + Double(source.count) / 48_000
        push(input, left: source, right: source, end: nextEnd)
        let second = try #require(input.copyPCM(left: &left, right: &right, after: first.serial, near: nextEnd))
        #expect(second.generation == first.generation && second.availableFrames == 8192)
        let more = engine.update(left: left, right: right, position: second, windowMS: 30, points: 1024, trigger: false, channel: 2)
        #expect(more.waveform.count == 1024)
        #expect(more.segments.count > wave.segments.count && more.unreadFrames == 0)
        push(input, left: source, right: source, end: 1.5)
        let gap = try #require(input.copyPCM(left: &left, right: &right, after: second.serial, near: 1.5))
        #expect(gap.generation != second.generation && gap.discontinuities == 1 && gap.observedGapFrames > 0)
        let restarted = engine.update(left: left, right: right, position: gap, windowMS: 20, points: 512, trigger: false, channel: 1)
        #expect(restarted.segments.count == wave.segments.count)
        input.reset()
        #expect(input.copyPCM(left: &left, right: &right, after: nil, near: 1.5) == nil)
    }

    @Test func rollingEnvelopeStaysBoundedAndCapturesIrregularTransients() throws {
        let rate = 48_000.0
        let length = 2400
        let burstFrames = [3, 12, 25, 59]
        let quiet = tone(55, rate: rate, count: length, amplitude: 0.025)
        let strike = tone(55, rate: rate, count: length, amplitude: 0.72).enumerated().map { index, value in
            value * Float(exp(-Double(index) / 700))
        }
        let input = AudioVisualizationInput()
        let engineTime = 1.0
        var left: [Float] = [], right: [Float] = []
        _ = input.copyPCM(left: &left, right: &right, after: nil, near: engineTime)
        var engine = AudioVisualizationPCMAnalysis()
        var previous: Int64 = 0
        for index in 0..<72 {
            let end = engineTime + Double(index + 1) * Double(length) / rate
            let transient = burstFrames.contains(index)
            let signal = transient ? strike : quiet
            push(input, left: signal, right: signal, end: end)
            let sample = try #require(input.copyPCM(left: &left, right: &right, after: nil, near: end))
            let data = engine.update(left: left, right: right, position: sample, windowMS: 50, points: 512,
                                     trigger: false, channel: 0)
            #expect(data.endFrame == previous + Int64(length))
            #expect(data.unreadFrames == 0 && sample.observedGapFrames == 0)
            #expect(data.segments.count <= 613)
            if transient { #expect(data.onset > 0.75) }
            if index > 7 { #expect(sample.overwrittenFrames > 0) }
            previous = data.endFrame
        }
    }

    @Test func gesturesDispatchExactlyOneActionAndNeverSeekWhenLocked() {
        typealias Action = ImmersiveLyricsInteraction.Action
        let cases: [(ImmersiveLyricsInteraction, Action, Action, Action)] = [
            (.disabled, .controls, .none, .none),
            (.hold, .controls, .seek(9.8), .none),
            (.doubleTap, .controls, .none, .seek(9.8)),
            (.singleTap, .seek(9.8), .none, .none)
        ]
        for (mode, tap, hold, doubleTap) in cases {
            for (gesture, expected) in [(ImmersiveLyricsInteraction.Gesture.tap, tap), (.hold, hold),
                                        (.doubleTap, doubleTap), (.scroll, .none), (.follow, .none)] {
                #expect(mode.action(for: gesture, time: 10, offset: -0.2, interactive: true) == expected)
                #expect(mode.action(for: gesture, time: 10, offset: -0.2, interactive: false) == .none)
            }
        }
        #expect(ImmersiveLyricsInteraction.singleTap.action(for: .tap, time: nil, offset: 0, interactive: true) == .controls)
        #expect(ImmersiveLyricsInteraction.singleTap.action(for: .tap, time: .infinity, offset: 0, interactive: true) == .controls)
    }
}
