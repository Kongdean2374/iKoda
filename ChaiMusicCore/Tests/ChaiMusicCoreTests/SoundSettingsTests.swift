import Foundation
import Testing
@testable import ChaiMusicCore

struct SoundSettingsTests {
    @Test func settingsAndNamedProfilesRoundTripWithoutTouchingLegacyPreset() throws {
        let domain = "ChaiMusic.SoundSettingsTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set("rock", forKey: "chaimusic.equalizer")
        var settings = SoundSettings()
        settings.customEnabled = true
        settings.gains = [12, -12, 4, 2, -1, 0, 3, 1, -2, 5]
        settings.preampDB = -8
        settings.outputLimit = 0.6
        SoundSettingsStore.save(settings, defaults: defaults)
        #expect(SoundSettingsStore.load(defaults: defaults) == settings)
        let profile = SoundProfile(name: "My headphones", settings: settings, preset: .jazz)
        SoundSettingsStore.saveProfiles([profile], defaults: defaults)
        var restored = SoundSettingsStore.profiles(defaults: defaults)
        #expect(restored == [profile])
        restored[0].name = "Renamed headphones"
        SoundSettingsStore.saveProfiles(restored, defaults: defaults)
        #expect(SoundSettingsStore.profiles(defaults: defaults).first?.name == "Renamed headphones")
        SoundSettingsStore.saveProfiles([], defaults: defaults)
        #expect(SoundSettingsStore.profiles(defaults: defaults).isEmpty)
        #expect(defaults.string(forKey: "chaimusic.equalizer") == "rock")
    }

    @Test func migrationAndInvalidValuesHaveSafeDefaults() throws {
        let partial = Data("{\"gains\":[40,-60],\"outputLimit\":2}".utf8)
        let decoded = try JSONDecoder().decode(SoundSettings.self, from: partial)
        #expect(decoded.gains == [12, -12, 0, 0, 0, 0, 0, 0, 0, 0])
        #expect(decoded.outputLimit == 1)
        #expect(decoded.enabled)
        #expect(!decoded.customEnabled)
        var invalid = decoded
        invalid.preampDB = .infinity
        invalid.bassBoostDB = .nan
        #expect(invalid.normalized.preampDB == 0)
        #expect(invalid.normalized.bassBoostDB == 0)
    }

    @Test func bassUsesTheSameTenBandsAndHeadroomNeverExceedsFullScale() {
        var settings = SoundSettings()
        settings.customEnabled = true
        settings.gains = Array(repeating: 12, count: 10)
        settings.bassBoostDB = 12
        settings.preampDB = 12
        let design = Equalizer.soundDesign(settings, preset: .off, sampleRate: 48_000)
        #expect(design.sections.count == 10)
        #expect(settings.effectiveGains(preset: .off).allSatisfy { $0 <= 12 })
        let peak = Equalizer.peakResponse(design.sections, sampleRate: 48_000)
        #expect(peak + 20 * log10(design.preamp) < 0.001)
        #expect(settings.effectivePreampDB(preset: .off) < 0)
        settings.gains = Array(repeating: -12, count: 10)
        settings.bassBoostDB = 0
        settings.preampDB = 6
        let recovering = Equalizer.soundDesign(settings, preset: .off, sampleRate: 48_000)
        #expect(recovering.preamp > 1)
        #expect(Equalizer.peakResponse(recovering.sections, sampleRate: 48_000) + 20 * log10(recovering.preamp) < 0.001)
    }

    @Test func actualPCMPreampAttenuatesAndOutputCapAppliesEvenWhenDisabled() {
        var settings = SoundSettings()
        settings.preampDB = -6
        var processor = SoundProcessor()
        processor.configure(settings, preset: .off, sampleRate: 48_000, smooth: false)
        #expect(abs(processor.run(0.5) - 0.5 * Float(pow(10.0, -6.0 / 20.0))) < 0.0001)
        settings.enabled = false
        settings.outputLimit = 0.4
        processor.configure(settings, preset: .rock, sampleRate: 48_000, smooth: false)
        #expect(processor.run(0.75) == 0.75)
        #expect(settings.outputGain(for: 1) == 0.4)
        #expect(settings.outputGain(for: 0.2) == 0.2)
        #expect(settings.outputGain(for: .nan) == 0)
        #expect(!settings.requiresProcessing(preset: .rock))
    }

    @Test func actualPCMCustomCurveChangesFrequencyResponse() {
        var settings = SoundSettings()
        settings.customEnabled = true
        settings.gains[5] = -12
        var processor = SoundProcessor()
        processor.configure(settings, preset: .off, sampleRate: 48_000, smooth: false)
        var inputPower: Double = 0, outputPower: Double = 0
        for frame in 0..<48_000 {
            let sample = Float(0.5 * sin(2 * Double.pi * 1000 * Double(frame) / 48_000))
            let output = processor.run(sample)
            if frame > 4800 {
                inputPower += Double(sample * sample)
                outputPower += Double(output * output)
            }
        }
        #expect(10 * log10(outputPower / inputPower) < -11.5)
    }

    @Test(arguments: [44_100, 48_000, 96_000], [false, true])
    func adaptiveEQRecoversHeadroomWithStereoLinkedFinalPeakSafety(rate: Int, stereo: Bool) {
        var settings = SoundSettings()
        settings.bassBoostDB = 8
        let design = Equalizer.soundDesign(settings, preset: .bassBooster, sampleRate: Double(rate))
        var left = SoundProcessor(), right = SoundProcessor()
        left.configure(design: design, sampleRate: Double(rate), smooth: false)
        right.configure(design: design, sampleRate: Double(rate), smooth: false)
        var recovery = AdaptiveEQHeadroom(rate: Double(rate), stereo: stereo)
        recovery.configure(design)
        var limiter = IntersamplePeakLimiter(rate: Double(rate))
        var before = MomentaryKWeighting(rate: Double(rate), stereo: stereo)
        var after = MomentaryKWeighting(rate: Double(rate), stereo: stereo)
        var samplePeak: Float = 0
        var finite = true
        var stereoError: Float = 0
        var fixedPower = 0.0, recoveredPower = 0.0
        let started = DispatchTime.now().uptimeNanoseconds
        limiter.beginBlock()
        for i in 0..<(rate * 4) {
            let t = Double(i) / Double(rate)
            let a = Float(0.055 * sin(2 * Double.pi * 55 * t) + 0.24 * sin(2 * Double.pi * 1000 * t))
            let b = stereo ? -a : a
            let x = left.run(a), y = stereo ? right.run(b) : x
            let wet = recovery.run(dryL: a, dryR: b, eqL: x, eqR: y)
            let out = limiter.run(wet[0], wet[1], enabled: true)
            before.run(x, y); after.run(out[0], out[1])
            samplePeak = max(samplePeak, abs(out[0]), abs(out[1]))
            finite = finite && out[0].isFinite && out[1].isFinite
            stereoError = max(stereoError, abs(stereo ? out[0] + out[1] : out[0] - out[1]))
            if i >= rate * 3 {
                fixedPower += Double(x * x)
                recoveredPower += Double(out[0] * out[0])
            }
        }
        let gainDB = 10 * log10(recoveredPower / fixedPower)
        #expect(gainDB > 4)
        #expect(gainDB <= Double(20 * log10(design.recoveryLimit)) + 0.1)
        #expect(finite && samplePeak < 1 && limiter.measuredPeak < 1)
        #expect(stereoError < 0.000_01)
        #expect((after.lufs ?? -100) - (before.lufs ?? -100) > 4)
        print("EQ HEADROOM rate=\(rate) stereo=\(stereo) recovered=\(gainDB) dB momentary=\(after.lufs ?? -100) LUFS peak=\(limiter.measuredPeak) elapsed_ms=\(Double(DispatchTime.now().uptimeNanoseconds - started)/1e6)")
    }

    @Test func adaptiveEQDoesNotEraseManualPreampOrChaseQuietPassages() {
        let rate = 48_000
        var settings = SoundSettings()
        settings.bassBoostDB = 12
        settings.preampDB = -8
        let design = Equalizer.soundDesign(settings, preset: .bassBooster, sampleRate: Double(rate))
        var processor = SoundProcessor()
        processor.configure(design: design, sampleRate: Double(rate), smooth: false)
        var recovery = AdaptiveEQHeadroom(rate: Double(rate), stereo: false)
        recovery.configure(design)
        var limiter = IntersamplePeakLimiter(rate: Double(rate))
        var loud = 0.0, quiet = 0.0
        var gainAtLoud: Float = 1
        for i in 0..<(rate * 6) {
            let amplitude = i < rate * 3 ? 0.2 : 0.02
            let x = Float(amplitude * sin(2 * Double.pi * 1000 * Double(i) / Double(rate)))
            let eq = processor.run(x)
            let y = recovery.run(dryL: x, dryR: x, eqL: eq, eqR: eq)
            let out = limiter.run(y[0], y[1], enabled: true)[0]
            if i >= rate * 2 && i < rate * 3 { loud += Double(out * out); gainAtLoud = recovery.gain }
            if i >= rate * 5 { quiet += Double(out * out) }
        }
        #expect(recovery.gain <= design.recoveryLimit + 0.000_1)
        #expect(gainAtLoud <= design.recoveryLimit + 0.000_1)
        #expect(abs(10 * log10(loud / quiet) - 20) < 1)
        recovery.reset()
        #expect(recovery.gain == 1)
        #expect(recovery.run(dryL: 0, dryR: 0, eqL: 0, eqR: 0) == .zero)
    }

    @Test func hotEQRetainsBassShapeAndBoundsPeaksWithoutStaticSoftClipping() {
        let rate = 48_000
        var settings = SoundSettings()
        settings.bassBoostDB = 12
        let design = Equalizer.soundDesign(settings, preset: .bassBooster, sampleRate: Double(rate))
        var processor = SoundProcessor()
        processor.configure(design: design, sampleRate: Double(rate), smooth: false)
        var recovery = AdaptiveEQHeadroom(rate: Double(rate), stereo: false)
        recovery.configure(design)
        var limiter = IntersamplePeakLimiter(rate: Double(rate))
        var fundamental = SIMD2<Double>.zero, third = SIMD2<Double>.zero
        var maxPeak: Float = 0
        limiter.beginBlock()
        for i in 0..<(rate * 4) {
            let phase = 2 * Double.pi * 60 * Double(i) / Double(rate)
            let x = Float(0.65 * sin(phase))
            let eq = processor.run(x)
            let wet = recovery.run(dryL: x, dryR: x, eqL: eq, eqR: eq)
            let y = limiter.run(wet[0], wet[1], enabled: true)[0]
            maxPeak = max(maxPeak, abs(y))
            if i >= rate * 3 {
                fundamental += SIMD2(sin(phase), cos(phase)) * Double(y)
                third += SIMD2(sin(3 * phase), cos(3 * phase)) * Double(y)
            }
        }
        let thd3 = hypot(third[0], third[1]) / hypot(fundamental[0], fundamental[1])
        #expect(thd3 < 0.01)
        #expect(maxPeak < 1 && limiter.measuredPeak < 1)
        print("EQ HEADROOM hot 60Hz third-harmonic ratio=\(thd3) peak=\(limiter.measuredPeak)")
    }

    @Test func allPresetsSwitchWithoutNonFiniteSamplesAndSafetyBoundsTransients() {
        var processor = SoundProcessor()
        var settings = SoundSettings()
        for preset in EqualizerPreset.allCases {
            processor.configure(settings, preset: preset, sampleRate: 44_100)
            var safe = true
            for frame in 0..<2000 {
                let input = Float(sin(Double(frame) * 0.13))
                let output = SoundSafety.limit(processor.run(input), ceiling: 1)
                safe = safe && output.isFinite && abs(output) <= 1
            }
            #expect(safe)

        }
        settings.enabled = false
        processor.configure(settings, preset: .bassBooster, sampleRate: 44_100)
        for _ in 0..<2000 { _ = processor.run(0.25) }
        #expect(!processor.isTransitioning)
        #expect(abs(processor.run(0.25) - 0.25) < 0.0001)
        #expect(SoundSafety.limit(.infinity, ceiling: 1) == 0)
        #expect(abs(SoundSafety.limit(100, ceiling: 0.6)) <= 0.6)
        #expect(SoundSafety.limit(0.1, ceiling: 0.6) == 0.1)
    }
}
