import ChaiMusicCore
import SwiftUI

extension AudioEnhancementMode {
    var displayName: String {
        switch self {
        case .original: String(localized: "Original Audio")
        case .light: String(localized: "Light Enhancement")
        case .balanced: String(localized: "Balanced Audio")
        case .high: String(localized: "High Quality Audio")
        case .maximum: String(localized: "Maximum Detail")
        }
    }
}

private extension AudioEnhancementPreset {
    var label: String {
        switch self {
        case .original: String(localized: "Original Audio")
        case .naturalDetail: String(localized: "Natural Detail")
        case .richBass: String(localized: "Rich Bass")
        case .clearVoice: String(localized: "Clear Vocals")
        case .softTreble: String(localized: "Soft Treble")
        case .balanced: String(localized: "Balanced Audio")
        }
    }
}

private extension AudioEnhancementLimit {
    var label: String {
        switch self {
        case .background: String(localized: "Background playback protection")
        case .lowPower: String(localized: "Low Power Mode")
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
        @Bindable var player = player
        Form {
            Section {
                Picker("Enhancement Mode", selection: $player.soundSettings.enhancement.mode) {
                    ForEach(AudioEnhancementMode.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("enhancement.mode")
                Menu("Listening Presets", systemImage: "slider.horizontal.3") {
                    ForEach(AudioEnhancementPreset.allCases, id: \.self) { preset in
                        Button(preset.label) { player.soundSettings.enhancement = preset.settings }
                    }
                }
                if !AudioEnhancementPreset.allCases.contains(where: { $0.settings == player.soundSettings.enhancement }) {
                    Text("Custom Enhancement").font(.footnote).foregroundStyle(.secondary)
                }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let report = player.audioEnhancementTelemetry
                    LabeledContent("Active Mode", value: report.active ? report.mode.displayName : String(localized: "Original Audio"))
                        .accessibilityIdentifier("enhancement.activeMode")
                    if let limit = report.limit { Text(limit.label).font(.footnote).foregroundStyle(.secondary) }
                }
            } footer: {
                Text("Original Audio bypasses the new engine. Your equalizer, system volume and transitions keep their current settings.")
            }
            if player.soundSettings.enhancement.mode != .original {
                Section("Audio Comparison") {
                    Picker("Audio Comparison", selection: $player.comparesOriginalAudio) {
                        Text("Original Audio").tag(true)
                        Text("Enhanced Audio").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("enhancement.comparison")
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(player.audioEnhancementTelemetry.comparisonGain != nil
                             ? String(localized: "Level matching uses RMS")
                             : String(localized: "Waiting for sufficient audio to match levels"))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Section("Enhancement Controls") {
                    slider("Enhancement Amount", value: $player.soundSettings.enhancement.amount, identifier: "enhancement.amount")
                    module("Adaptive Bass", value: $player.soundSettings.enhancement.bass, fallback: 0.35)
                    if player.soundSettings.enhancement.mode != .light {
                        module("Dynamic Equalizer", value: $player.soundSettings.enhancement.dynamics, fallback: 0.45)
                        module("Transient Detail", value: $player.soundSettings.enhancement.transient, fallback: 0.25)
                        slider("Stereo Width", value: $player.soundSettings.enhancement.width, range: -0.2...0.2)
                    }
                    if [.high, .maximum].contains(player.soundSettings.enhancement.mode) {
                        module("Harmonic Detail (DSP)", value: $player.soundSettings.enhancement.detail, fallback: 0.35)
                        Toggle("Protect High-Quality Sources", isOn: $player.soundSettings.enhancement.protectsHighQuality)
                    }
                }
            }
            Section {
                Button("Audio Engine Diagnostics", systemImage: "waveform.path.ecg") { showsDiagnostics = true }
                    .accessibilityIdentifier("enhancement.diagnostics")
                Button("Reset Audio Enhancement", role: .destructive) { confirmsReset = true }
                    .accessibilityIdentifier("enhancement.reset")
            }
        }
        .navigationTitle("Audio Engine Pro")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showsDiagnostics) { AudioEngineDiagnostics(player: player) }
        .confirmationDialog("Reset Audio Enhancement?", isPresented: $confirmsReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) {
                player.soundSettings.enhancement = .init()
                player.comparesOriginalAudio = false
            }
        }
    }

    private func slider(_ title: LocalizedStringKey, value: Binding<Float>, range: ClosedRange<Float> = 0...1,
                        identifier: String? = nil) -> some View {
        VStack(alignment: .leading) {
            LabeledContent {
                Text(verbatim: percent(value.wrappedValue)).monospacedDigit()
            } label: { Text(title) }
            Slider(value: value, in: range, step: 0.01)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier ?? "")
                .accessibilityValue(percent(value.wrappedValue))
        }
    }

    private func percent(_ value: Float) -> String {
        let normalized: Float = abs(value) < 0.005 ? 0 : value
        return normalized.formatted(.percent.precision(.fractionLength(0)))
    }

    private func module(_ title: LocalizedStringKey, value: Binding<Float>, fallback: Float) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { value.wrappedValue > 0 }, set: { value.wrappedValue = $0 ? fallback : 0 })) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(verbatim: percent(value.wrappedValue))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if value.wrappedValue > 0 {
                Slider(value: value, in: 0.01...1, step: 0.01)
                    .accessibilityLabel(title)
                    .accessibilityValue(percent(value.wrappedValue))
            }
        }
    }
}

private struct AudioEngineDiagnostics: View {
    let player: Player

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let t = player.audioEnhancementTelemetry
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
                    row(String(localized: "Active Mode"), t.active ? t.mode.displayName : String(localized: "Original Audio")),
                    row(String(localized: "Processing Limit"), t.limit?.label),
                    row(String(localized: "Active Effects"), t.active ? modules.filter(\.0).map(\.1).joined(separator: ", ") : nil),
                    row(String(localized: "Harmonic Processing Status"), harmonicStatus(t.harmonicStatus)),
                    row(String(localized: "Emergency Audio Guard Events"), t.emergencyEvents?.formatted()),
                    row(String(localized: "Emergency Audio Guard Status"), t.emergencyAttenuating.map {
                        $0 ? String(localized: "Emergency attenuation active") : String(localized: "Monitoring digital PCM")
                    }),
                    row(String(localized: "Algorithmic Latency"), t.sampleRate == nil ? nil : "0 samples"),
                    row(String(localized: "Audio Meter Position"), String(localized: "Enhancement output, before EQ and transitions")),
                    row(String(localized: "Last playback error"), player.audioInformation.lastFailure?.message)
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
                    row(String(localized: "Sample Peak"), db(t.samplePeak)),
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
            ], reportIdentifier: "enhancement.report")
        }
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
        case .mode: return String(localized: "Requires high or maximum mode")
        case .disabled: return String(localized: "Harmonic detail disabled")
        case .sampleRate: return String(localized: "Unsupported source sample rate")
        case .unknownCodec: return String(localized: "Source codec unknown")
        case .unsupportedCodec: return String(localized: "Source is not supported AAC")
        case .unknownBitrate: return String(localized: "Bitrate unknown with source protection enabled")
        case .protectedSource: return String(localized: "High-quality source protected")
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
