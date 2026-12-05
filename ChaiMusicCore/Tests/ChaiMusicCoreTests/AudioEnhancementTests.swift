import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct AudioEnhancementTests {
    private func render(_ original: [Float], rate: Int = 48_000, mode: AudioEnhancementMode,
                        amount: Float = 1, frames: Int = 256, stereo: Bool = true,
                        interleaved: Bool = true) throws -> ([Float], AudioEnhancementTelemetry) {
        let channels = stereo ? 2 : 1
        var processor = try #require(AudioEnhancementProcessor(rate: Double(rate), channels: channels,
            isInterleaved: interleaved, source: .init(metadata: .init(mimeType: "audio/mp4; codecs=mp4a.40.2", bitrate: 96_000, channels: channels))))
        var samples = original
        var config = AudioEnhancementConfiguration()
        config.settings.mode = mode
        config.settings.amount = amount
        config.settings.width = 0.18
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

    @Test(arguments: [44_100, 48_000], [64, 128, 256, 512, 1024, 2048])
    func bypassAndZeroAreExactForDecodedPCMAndDifferentBlocks(rate: Int, block: Int) throws {
        let original = (0..<8192).map { Float(sin(Double($0) * 0.155)) * 0.6 }
        #expect(try render(original, rate: rate, mode: .original, frames: block).0 == original)
        #expect(try render(original, rate: rate, mode: .maximum, amount: 0, frames: block).0 == original)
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
            source.append(Float(0.55 * sin(2 * .pi * 57 * t) + 0.22 * sin(2 * .pi * 440 * t) + pulse))
            source.append(Float(0.50 * sin(2 * .pi * 63 * t) + 0.20 * sin(2 * .pi * 711 * t) + pulse))
        }
        for mode in AudioEnhancementMode.allCases where mode != .original {
            let (output, telemetry) = try render(source, mode: mode)
            #expect(output.count == source.count)
            #expect(output.allSatisfy { $0.isFinite && abs($0) <= 1 })
            #expect(zip(output.suffix(10_000), source.suffix(10_000)).contains { abs($0.0 - $0.1) > 0.001 })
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
        #expect(timing.reducedUntil == 15_000_000_003)
        var report = AudioEnhancementTelemetry()
        timing.summarize(&report)
        #expect(report.measuredBlocks == 3 && report.overloads == 3)
        #expect(report.averageMicroseconds == 7_000)
        #expect(report.p99Microseconds == 8_000)
    }

    @Test func oldProfilesKeepTheirEQAndNewProfilesRoundTripWithTheEngine() throws {
        let old = try JSONDecoder().decode(SoundSettings.self, from: Data(#"{"bassBoostDB":4,"outputLimit":0.5}"#.utf8))
        #expect(old.bassBoostDB == 4 && old.outputLimit == 0.5 && old.enhancement.mode == .original)
        var selected = old
        selected.enhancement = AudioEnhancementPreset.naturalDetail.settings
        let profile = SoundProfile(name: "Headphones", settings: selected, preset: .off)
        let saved = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(SoundProfile.self, from: saved) == profile)
    }
}
