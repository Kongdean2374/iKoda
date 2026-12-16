import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct AudioDiagnosticCaptureTests {
    @Test func exportPreservesMeasurementsAndMissingValues() throws {
        var telemetry = AudioEnhancementTelemetry()
        telemetry.sourceRMS = 0.125
        telemetry.finalTapRMS = 0.25
        telemetry.eqRecoverySmoothedGain = 2
        telemetry.finalTapLimiterGain = 0.86
        var sample = AudioDiagnosticSample(elapsedSeconds: 0.25, positionSeconds: 3.5,
            durationSeconds: 60, playing: true, buffering: false, muted: false, appVolume: 1,
            style: "punchy", requestedMode: "maximum", comparisonDry: false, thermalState: 0,
            sourceCodec: "AAC", sourceBitrate: 64000, sourceSampleRate: 44100, sourceChannels: 2,
            outputSampleRate: 48000, outputChannels: 2, outputRoute: "=formula", localSource: true,
            telemetry: telemetry)
        sample.playbackOutputGains = PlaybackOutputGains(appGainBeforeNormalization: 1, routeOutputCeiling: nil,
            normalizesVolume: true, sourceLoudnessAboveTargetDB: 6, normalizationGain: 0.5, basePlayerGain: 0.5,
            crossfadeGain: 1, outputReleaseGain: 1, sharedMixBudgetGain: 1, finalPlayerGain: 0.5)
        let capture = AudioDiagnosticCapture(appVersion: "2.0.0", buildNumber: "1", startedAt: Date(),
            songTitle: "Track", startedMidSong: true, completionReason: "manualStop", samples: [sample])
        let data = try AudioDiagnosticCapture.encoder().encode(capture)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(AudioDiagnosticCapture.self, from: data)
        #expect(decoded.samples.first?.telemetry.finalTapRMS == 0.25)
        #expect(decoded.samples.first?.telemetry.estimatedTruePeak == nil)
        #expect(decoded.samples.first?.playbackOutputGains?.normalizationGain == 0.5)
        #expect(decoded.samples.first?.telemetry.finalTapLimiterGain == 0.86)
        let csv = try capture.csv()
        #expect(csv.contains("telemetry.eqRecoverySmoothedGain"))
        #expect(csv.contains("telemetry.finalTapRMS"))
        #expect(csv.contains("playbackOutputGains.normalizationGain"))
        #expect(csv.contains("telemetry.finalTapLimiterGain"))
        #expect(csv.contains("'=formula"))
        #expect(csv.contains("3.5"))
        #expect(csv.components(separatedBy: "\r\n").count == 3)
    }
}
