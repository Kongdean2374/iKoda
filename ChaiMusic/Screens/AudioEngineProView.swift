import ChaiMusicCore
import SwiftUI
import UIKit

extension AudioEnhancementMode {
    var displayName: String {
        switch self {
        case .original: String(localized: "Original Audio")
        case .light: String(localized: "Light Enhancement")
        case .balanced: String(localized: "Balanced Audio")
        case .high: String(localized: "High Quality Audio")
        case .maximum: String(localized: "Enhanced Audio")
        }
    }
}

private extension AudioEnhancementStyle {
    var label: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .punchy: String(localized: "Strong Impact")
        case .smooth: String(localized: "Smooth Detail")
        }
    }
}

private extension AudioEnhancementLimit {
    var label: String {
        switch self {
        case .thermal: String(localized: "Thermal protection")
        case .memoryPressure: String(localized: "Memory pressure")
        case .buffering: String(localized: "Waiting for audio")
        case .externalOutput: String(localized: "External playback bypass")
        case .callbackBudget: String(localized: "Audio processing time limit")
        case .tapUnavailable: String(localized: "Audio processing tap unavailable")
        case .unsupportedPCM: String(localized: "Unsupported decoded PCM format")
        case .noAudio: String(localized: "No active audio")
        case .prepared: String(localized: "Waiting for decoded audio")
        }
    }
}

struct AudioEngineProView: View {
    @Environment(Player.self) private var player
    @State private var showsDiagnostics = false
    @State private var confirmsReset = false

    var body: some View {
        Form {
            Section {
                Picker("Audio Quality", selection: Binding(
                    get: { player.soundSettings.enhancement.isEnabled },
                    set: { enabled in
                        var settings = player.soundSettings.enhancement
                        settings.setEnabled(enabled)
                        player.setAudioEnhancement(settings)
                    }
                )) {
                    Text("Original Audio").tag(false)
                    Text("Enhanced Audio").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("enhancement.mode")
                if player.soundSettings.enhancement.isEnabled {
                    Picker("Listening Style", selection: Binding(
                        get: { player.soundSettings.enhancement.style },
                        set: { style in
                            var settings = player.soundSettings.enhancement
                            settings.selectStyle(style)
                            player.setAudioEnhancement(settings)
                        }
                    )) {
                        ForEach(AudioEnhancementStyle.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("enhancement.style")
                }
                if player.showsAudioComparison {
                    Button {
                        player.comparesOriginalAudio.toggle()
                    } label: {
                        LabeledContent("Audio Comparison") {
                            Text(player.comparesOriginalAudio ? AudioEnhancementMode.original.displayName : String(localized: "Selected Effects"))
                        }
                    }
                    .accessibilityLabel(Text("Audio Comparison"))
                    .accessibilityValue(Text(player.comparesOriginalAudio ? AudioEnhancementMode.original.displayName : String(localized: "Selected Effects")))
                    .accessibilityIdentifier("enhancement.compare")
                    .accessibilityHint(Text("Compare with the enhancement and spatial sound bypassed. EQ and system volume remain active."))
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let report = player.audioEnhancementTelemetry
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("Active Mode", value: report.active ? report.mode.displayName : String(localized: "Original Audio"))
                            .accessibilityIdentifier("enhancement.activeMode")
                        if let limit = report.limit {
                            Text(limit.label)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } footer: {
                Text("Enhanced Audio switches immediately during playback. Listening style changes the sound while keeping full processing.")
            }
            if player.builtInSpeakerSpaceAvailable || player.builtInSpeakerSpaceEnabled {
                Section {
                    Picker("Built-in Speaker Space", selection: Binding(get: { player.builtInSpeakerSpaceEnabled },
                                                                       set: { player.setBuiltInSpeakerSpace($0) })) {
                        Text("Off").tag(false)
                        Text("On").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("enhancement.speakerSpace")
                    if !player.builtInSpeakerSpaceAvailable {
                        Text("Applies when playing through the built-in speakers.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Built-in Speaker Space")
                } footer: {
                    Text("Gently widens stereo accompaniment and keeps the center in place.")
                }
            }
            Section {
                Picker("Spatial Sound", selection: Binding(get: { player.spatialAudioMode }, set: { player.configureSpatialAudio($0, confirmed: false) })) {
                    Text("Off").tag(SpatialAudioMode.off)
                    Text("Virtual Studio").tag(SpatialAudioMode.studio)
                    Text("Concert Hall").tag(SpatialAudioMode.concert)
                    Text("Calibrated Speakers").tag(SpatialAudioMode.calibratedSpeakers)
                }
                .accessibilityIdentifier("enhancement.spatial.mode")
                if player.spatialAudioMode != .off {
                    Text(verbatim: spatialOutputStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Toggle("Confirm Compatible Output", isOn: Binding(get: { player.spatialRouteConfirmed }, set: { player.configureSpatialAudio(player.spatialAudioMode, confirmed: $0) }))
                    .disabled(!player.spatialOutputCompatible)
                    .accessibilityIdentifier("enhancement.spatial.confirm")
                    if player.spatialAudioMode == .calibratedSpeakers {
                        Slider(value: Binding(get: { player.spatialCalibration.delayMilliseconds }, set: { player.configureSpeakerCancellation(delayMilliseconds: $0, crossGain: player.spatialCalibration.crossGain) }), in: 0.1...1.0) { Text("Cross-talk Delay (ms)") }
                        Slider(value: Binding(get: { player.spatialCalibration.crossGain }, set: { player.configureSpeakerCancellation(delayMilliseconds: player.spatialCalibration.delayMilliseconds, crossGain: $0) }), in: 0.02...0.30) { Text("Cross-talk Gain") }
                    } else {
                        Toggle("Head Tracking", isOn: Binding(get: { player.spatialHeadTracking }, set: { player.setSpatialHeadTracking($0) }))
                        Button("Recenter Head Tracking") { player.recenterSpatialAudio() }
                            .disabled(!player.spatialRouteConfirmed || !player.spatialHeadTracking)
                        if !player.spatialTrackingAvailable {
                            Text("Head motion unavailable. A confirmed output uses a fixed scene.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: { Text("Confirm headphones or a fixed calibrated speaker setup. Spatial effects stop when the output changes.") }
            Section {
                Button("Audio Engine Diagnostics", systemImage: "waveform.path.ecg") { showsDiagnostics = true }
                    .accessibilityIdentifier("enhancement.diagnostics")
            }
            Section {
                Button("Reset Audio Enhancement", role: .destructive) { confirmsReset = true }
                    .accessibilityIdentifier("enhancement.reset")
            }
        }
        .listSectionSpacing(SettingsLayout.sectionSpacing)
        .navigationTitle("Neural Spatial Audio Engine")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsDiagnostics) { AudioEngineDiagnostics(player: player) }
        .confirmationDialog("Reset Audio Enhancement?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                player.setAudioEnhancement(.init())
                player.comparesOriginalAudio = false
            }
        }
    }

    private var spatialOutputStatus: String {
        guard player.spatialOutputCompatible else {
            return String(localized: "Spatial sound unavailable on this output")
        }
        return player.spatialRouteConfirmed
            ? String(localized: "Output confirmed")
            : String(localized: "Confirm this output for spatial sound")
    }

}

private struct AudioEngineDiagnostics: View {
    let player: Player

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let t = player.audioEnhancementTelemetry
            let gains = player.playbackOutputGains
            let modules = [(t.bassApplied, String(localized: "Adaptive Bass")),
                           (t.dynamicsApplied, String(localized: "Dynamic Equalizer")),
                           (t.transientApplied, String(localized: "Transient Detail")),
                           (t.detailApplied, String(localized: "Harmonic Detail (DSP)")),
                           (t.widthApplied, String(localized: "Stereo Width"))]
            IntegrityReadout(title: "Audio Engine Diagnostics", sections: [
                ("Audio Format", [
                    row(String(localized: "Source Format"), format(player.enhancementSourceFormat)),
                    row(String(localized: "Source Metadata Origin"), player.enhancementSourceFormat.map {
                        $0.recoveredFromFile == true ? String(localized: "Recovered from local audio track") : String(localized: "Declared by stream resolver")
                    }),
                    row(String(localized: "Decoded Track Format"), format(player.enhancementTrackFormat)),
                    row(String(localized: "Tap PCM Format"), format(.init(sampleRate: t.sampleRate, channels: t.channels))),
                    row(String(localized: "Negotiated Output Format"), format(player.enhancementOutputFormat)),
                    row(String(localized: "Audio source"), player.audioInformation.hasStream ? (player.audioInformation.isLocal
                        ? String(localized: "On this device") : String(localized: "Streaming")) : nil),
                    row(String(localized: "Audio Output"), player.audioOutputRoute.singleOutput?.kind.title)
                ]),
                ("Enhancement Mode", [
                    row(String(localized: "Enhancement Mode"), player.soundSettings.enhancement.mode.displayName),
                    row(String(localized: "Listening Style"), player.soundSettings.enhancement.style.label),
                    row(String(localized: "Active Mode"), t.active ? t.mode.displayName : String(localized: "Original Audio")),
                    row(String(localized: "Processing Limit"), t.limit?.label),
                    row(String(localized: "Active Effects"), t.active ? modules.filter(\.0).map(\.1).joined(separator: ", ") : nil),
                    row(String(localized: "Harmonic Processing Status"), harmonicStatus(t.harmonicStatus)),
                    row(String(localized: "Emergency Audio Guard Events"), t.emergencyEvents?.formatted()),
                    row(String(localized: "Emergency Audio Guard Status"), t.emergencyAttenuating.map {
                        $0 ? String(localized: "Emergency attenuation active") : String(localized: "Monitoring digital PCM")
                    }),
                    row(String(localized: "Algorithmic Latency"), t.algorithmicLatencyFrames.map { $0.formatted() + " samples" }),
                    row(String(localized: "Audio Meter Position"), String(localized: "Enhancement output, before EQ and transitions")),
                    row(String(localized: "Last playback error"), player.audioInformation.lastFailure?.message)
                ]),
                ("Playback Gain", [
                    row(String(localized: "App Gain Before Normalization"), db(gains.appGainBeforeNormalization)),
                    row(String(localized: "Route Output Ceiling"), db(gains.routeOutputCeiling)),
                    row(String(localized: "Volume Normalization"), IntegrityReadout.enabled(gains.normalizesVolume)),
                    row(String(localized: "Normalization Gain"), db(gains.normalizationGain)),
                    row(String(localized: "Crossfade Gain"), db(gains.crossfadeGain)),
                    row(String(localized: "Tap Transition Gain"), db(t.finalTapAutomationGain)),
                    row(String(localized: "Output Recovery Gain"), db(gains.outputReleaseGain)),
                    row(String(localized: "Shared Output Limit Gain"), db(gains.sharedMixBudgetGain)),
                    row(String(localized: "Final Player Gain"), db(gains.finalPlayerGain)),
                    row(String(localized: "Final Tap Peak Limiter Gain"), db(t.finalTapLimiterGain))
                ]),
                ("Measurement", [
                    row(String(localized: "Block Frames"), t.frames?.formatted()),
                    row(String(localized: "Measured Blocks"), t.measuredBlocks.formatted()),
                    row(String(localized: "Average / P95 / P99 / Max"), timing(t)),
                    row(String(localized: "Over Budget Blocks"), t.overloads.formatted()),
                    row(String(localized: "Analysis Rate"), t.measuredAnalysisHz.map { $0.formatted(.number.precision(.fractionLength(1))) + " Hz" }),
                    row(String(localized: "Analysis Time"), t.analysisMicroseconds.map { $0.formatted(.number.precision(.fractionLength(1))) + " µs" }),
                    row(String(localized: "Source RMS"), db(t.sourceRMS)),
                    row(String(localized: "Enhanced RMS"), db(t.outputRMS)),
                    row(String(localized: "Source Momentary Loudness"), t.sourceMomentaryLUFS.map { $0.formatted(.number.precision(.fractionLength(1))) + " LUFS" }),
                    row(String(localized: "Enhanced Momentary Loudness"), t.outputMomentaryLUFS.map { $0.formatted(.number.precision(.fractionLength(1))) + " LUFS" }),
                    row(String(localized: "Estimated Post-Processing True Peak"), t.estimatedTruePeak.map { $0 > 0 ? (20 * log10($0)).formatted(.number.precision(.fractionLength(1))) + " dBTP" : "−∞ dBTP" }),
                    row(String(localized: "Adaptive DSP Bands"), t.adaptiveBandCount?.formatted()),
                    row(String(localized: "Spectral Resynthesis"), t.spectralResynthesisActive.map { $0 ? String(localized: "Active") : String(localized: "Inactive") }),
                    row(String(localized: "Sample Peak"), db(t.samplePeak)),
                    row(String(localized: "Final Tap RMS"), db(t.finalTapRMS)),
                    row(String(localized: "Final Tap Sample Peak"), db(t.finalTapSamplePeak)),
                    row(String(localized: "EQ Recovery Smoothed Gain"), db(t.eqRecoverySmoothedGain)),
                    row(String(localized: "Neural Inference Backend"), t.neuralBackendName),
                    row(String(localized: "Neural Backend Failures"), t.neuralBackendFailures?.formatted()),
                    row(String(localized: "Neural Inference Count"), t.neuralInferenceCount?.formatted()),
                    row(String(localized: "Neural Spectrum Model"), t.neuralMetrics?.modelVersion),
                    row(String(localized: "Accepted / Completed Neural Results"), t.neuralMetrics.map {
                        "\($0.asynchronousUsed.formatted()) / \($0.asynchronousCompleted.formatted())"
                    }),
                    row(String(localized: "Rejected / Expired Neural Results"), t.neuralMetrics.map {
                        "\($0.asynchronousRejected.formatted()) / \($0.asynchronousExpired.formatted())"
                    }),
                    row(String(localized: "Neural Rejections by Input Difference"), t.neuralMetrics?.rejectedFeatures?.formatted()),
                    row(String(localized: "Neural Rejections by Timing"), t.neuralMetrics?.rejectedTiming?.formatted()),
                    row(String(localized: "Neural Rejections by Stream Change"), t.neuralMetrics?.rejectedGeneration?.formatted()),
                    row(String(localized: "Last Neural Inference Time"), t.neuralMetrics?.latestInferenceMicroseconds.map { $0.formatted(.number.precision(.fractionLength(1))) + " µs" }),
                    row(String(localized: "Neural Max Correction"), deltaDB(t.neuralEstimatedMaxCorrectionDB)),
                    row(String(localized: "Spatial Rendered Frames"), t.spatialRenderedFrames?.formatted()),
                    row(String(localized: "Spatial Sound"), t.spatialProcessingActive.map(IntegrityReadout.enabled)),
                    row(String(localized: "Built-in Speaker Space"), t.builtInSpeakerSpaceActive.map(IntegrityReadout.enabled)),
                    row(String(localized: "Speaker Space Rendered Frames"), t.builtInSpeakerSpaceFrames?.formatted()),
                    row(String(localized: "Speaker Bass Contour"), t.builtInSpeakerBassGain?.formatted(.percent.precision(.fractionLength(0)))),
                    row(String(localized: "Waveform Repair Model"), t.waveformRepairModelVersion),
                    row(String(localized: "Head Tracking Active"), t.spatialTrackingActive.map { $0 ? "true" : "false" }),
                    row(String(localized: "Virtual Bass Frames"), t.virtualBassFrames?.formatted()),
                    row(String(localized: "Virtual Bass Peak"), db(t.virtualBassPeak)),
                    row(String(localized: "Cross-talk Frames"), t.crossTalkFrames?.formatted()),
                    row(String(localized: "Waveform Repair Frames"), t.waveformRepairFrames?.formatted()),
                    row(String(localized: "Waveform Repair Strength"), t.waveformRepairStrength?.formatted(.percent.precision(.fractionLength(0)))),
                    row(String(localized: "Waveform Repair Peak"), db(t.waveformRepairPeak)),
                    row(String(localized: "Limiter Gain"), db(t.limiterGain)),
                    row(String(localized: "Comparison Gain"), db(t.comparisonGain)),
                    row(String(localized: "Stereo Correlation"), t.correlation?.formatted(.number.precision(.fractionLength(2)))),
                    row(String(localized: "Estimated Source Upper Band"), t.bandwidthHz.map { $0.formatted(.number.precision(.fractionLength(0))) + " Hz" }),
                    row(String(localized: "Estimated Enhanced Upper Band"), t.enhancedBandwidthHz.map { $0.formatted(.number.precision(.fractionLength(0))) + " Hz" }),
                    row(String(localized: "Source High-Band Energy Share"), powerDB(t.sourceHighBandShare)),
                    row(String(localized: "Enhanced High-Band Energy Share"), powerDB(t.enhancedHighBandShare)),
                    row(String(localized: "FFT Window Frames"), t.spectralWindowFrames?.formatted()),
                    row(String(localized: "FFT Analysis Time"), t.spectralAnalysisMicroseconds.map { $0.formatted(.number.precision(.fractionLength(1))) + " µs" }),
                    row(String(localized: "Spectral Repair Weight"), t.spectralRepairWeight?.formatted(.percent.precision(.fractionLength(0)))),
                    row(String(localized: "Harmonic Seed Band Share"), powerDB(t.spectralSeedShare)),
                    row(String(localized: "Bass 20–140 Hz Delta"), deltaDB(t.spectralBandDelta?.bass)),
                    row(String(localized: "Body 140–720 Hz Delta"), deltaDB(t.spectralBandDelta?.body)),
                    row(String(localized: "Mid 720–5700 Hz Delta"), deltaDB(t.spectralBandDelta?.mid)),
                    row(String(localized: "Treble 5.7–9.2 kHz Delta"), deltaDB(t.spectralBandDelta?.lowerTreble)),
                    row(String(localized: "Treble 9.2–12.9 kHz Delta"), deltaDB(t.spectralBandDelta?.upperTreble)),
                    row(String(localized: "Harmonic Oversampling"), t.harmonicOversampling.map { $0.formatted() + "×" }),
                    row(String(localized: "Harmonic Evidence"), t.sampleRate == nil ? nil : t.confidence.formatted(.percent.precision(.fractionLength(1))))
                ])
            ], reportIdentifier: "enhancement.report", header: AnyView(captureControls), prefersInlineTitle: true)
        }
    }

    private var captureControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Copy Complete Snapshot", systemImage: "doc.on.doc") {
                if let snapshot = player.audioDiagnosticSnapshotJSON() { UIPasteboard.general.string = snapshot }
            }
            .accessibilityIdentifier("enhancement.capture.snapshot")
            if player.lastAudioDiagnosticInterrupted {
                Text("The previous diagnostic recording was interrupted before export.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if player.audioDiagnosticStatus == .recording || player.audioDiagnosticStatus == .armed {
                Text(player.audioDiagnosticStatus == .armed ? String(localized: "Waiting for next song") : String(localized: "Recording audio diagnostics"))
                    .accessibilityIdentifier("enhancement.capture.state")
                if player.audioDiagnosticStatus == .recording {
                    HStack {
                        Text("Recorded Samples")
                        Text(player.audioDiagnosticSampleCount.formatted())
                            .accessibilityIdentifier("enhancement.capture.samples")
                        Spacer()
                        Text(Duration.seconds(player.audioDiagnosticElapsedSeconds), format: .time(pattern: .minuteSecond))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                }
                Button("Stop and Export Recording", systemImage: "stop.circle") { player.stopAudioDiagnostics() }
                    .accessibilityIdentifier("enhancement.capture.stop")
            } else if player.audioDiagnosticStatus == .exporting {
                Text("Exporting audio diagnostics").foregroundStyle(.secondary)
            } else {
                Button("Record Current Song", systemImage: "record.circle") { player.startAudioDiagnostics() }
                    .accessibilityIdentifier("enhancement.capture.current")
                Button("Record Next Full Song", systemImage: "waveform") { player.startAudioDiagnostics(nextSong: true) }
                    .accessibilityIdentifier("enhancement.capture.next")
            }
            if player.audioDiagnosticStatus == .failed {
                Text("Diagnostic export failed").foregroundStyle(.red)
                Button("Retry Diagnostic Export") { player.retryAudioDiagnosticExport() }
            }
            if let csv = player.audioDiagnosticCSVFile, let json = player.audioDiagnosticJSONFile {
                ShareLink(item: csv) { Label("Share CSV", systemImage: "tablecells") }
                    .accessibilityIdentifier("enhancement.capture.csv")
                ShareLink(item: json) { Label("Share JSON", systemImage: "square.and.arrow.up") }
                    .accessibilityIdentifier("enhancement.capture.json")
            }
            Text("Samples every 0.25 seconds while the app can run. Pauses, seeks and suspension can create gaps. No raw audio is stored.")
                .font(.caption).foregroundStyle(.secondary)
        }
        // Several actions share one list row. Each owns its touch region.
        .buttonStyle(.borderless)
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.top)
    }

    private func row(_ label: String, _ value: String?) -> IntegrityReadout.Row {
        .init(label: label, value: value.flatMap { $0.isEmpty ? nil : $0 } ?? IntegrityReadout.unknown)
    }

    private func format(_ value: AudioStreamMetadata?) -> String? {
        guard let value else { return nil }
        return [value.mimeType, value.codec, value.bitrate.map { (value.bitrateIsEstimated == true ? "≈" : "") + ($0 / 1_000).formatted() + " kbps" },
                value.sampleRate.map { $0.formatted(.number.precision(.fractionLength(0))) + " Hz" },
                value.channels.map { String(localized: "\($0) channels") }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func harmonicStatus(_ status: HarmonicProcessingStatus?) -> String? {
        guard let status else { return nil }
        switch status {
        case .bypass: return String(localized: "Original audio or comparison bypass")
        case .mode: return String(localized: "Waiting for full processing")
        case .disabled: return String(localized: "Harmonic detail disabled")
        case .sampleRate: return String(localized: "Unsupported source sample rate")
        case .waiting: return String(localized: "Waiting for audio evidence")
        case .quiet: return String(localized: "Signal too quiet for reconstruction")
        case .phase: return String(localized: "Stereo phase protection")
        case .insufficientSeed: return String(localized: "Insufficient harmonic seed energy")
        case .sufficientHighBand: return String(localized: "Existing high-frequency content or insufficient evidence")
        case .buildingConfidence: return String(localized: "Accumulating harmonic evidence")
        case .active: return String(localized: "Harmonic reconstruction active")
        }
    }

    private func deltaDB(_ value: Float?) -> String? {
        value.map { ($0 > 0 ? "+" : "") + $0.formatted(.number.precision(.fractionLength(1))) + " dB" }
    }

    private func db(_ value: Float?) -> String? {
        return value.map { $0 > 0 ? (20 * log10($0)).formatted(.number.precision(.fractionLength(1))) + " dB" : "−∞ dB" }
    }

    private func powerDB(_ value: Float?) -> String? {
        value.map { $0 > 0 ? (10 * log10($0)).formatted(.number.precision(.fractionLength(1))) + " dB" : "−∞ dB" }
    }

    private func timing(_ t: AudioEnhancementTelemetry) -> String? {
        guard let average = t.averageMicroseconds, let p95 = t.p95Microseconds,
              let p99 = t.p99Microseconds, let max = t.maxMicroseconds else { return nil }
        return [average, p95, p99, max].map { $0.formatted(.number.precision(.fractionLength(1))) }.joined(separator: " / ") + " µs"
    }
}
