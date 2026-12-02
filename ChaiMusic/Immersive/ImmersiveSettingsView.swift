import SwiftUI
import ChaiMusicCore
import UIKit

struct ImmersiveSettingsView: View {
    var maximumFrameRate = 60
    var diagnostics: ImmersiveVisualDiagnostics? = nil
    let close: () -> Void
    @Environment(AppModel.self) private var app
    @State private var resetAll = false
    @State private var page: Page?

    private enum Page: String, Identifiable, CaseIterable {
        case layout, lyrics, plainLyrics, spectrum, spectrumAdvanced, appearance, playback, performance, diagnostics
        var id: Self { self }
        var title: LocalizedStringKey {
            switch self {
            case .layout: "Layout and Placement"
            case .lyrics: "Lyrics Display"
            case .plainLyrics: "Plain Lyrics Reading"
            case .spectrum: "Audio Visualization"
            case .spectrumAdvanced: "Advanced Visualization"
            case .appearance: "Background and Appearance"
            case .playback: "Playback Controls"
            case .performance: "Display and Performance"
            case .diagnostics: "Visualization Diagnostics"
            }
        }
        var icon: String {
            switch self {
            case .layout: "rectangle.split.2x1"
            case .lyrics: "quote.bubble"
            case .plainLyrics: "text.aligncenter"
            case .spectrum: "waveform"
            case .spectrumAdvanced: "slider.horizontal.3"
            case .appearance: "paintpalette"
            case .playback: "play.circle"
            case .performance: "display"
            case .diagnostics: "gauge"
            }
        }
    }

    private var profile: ImmersiveProfile {
        let prefs = app.settings.immersive
        return prefs[prefs.last]
    }

    private func setting<Value>(_ key: WritableKeyPath<ImmersiveProfile, Value>) -> Binding<Value> {
        Binding(get: { profile[keyPath: key] }, set: { value in
            let layout = app.settings.immersive.last
            app.settings.immersive[layout][keyPath: key] = value
        })
    }

    private var lyricsPosition: Binding<ImmersivePlacement> {
        Binding(get: { profile.lyricsPlacement }, set: { value in
            let layout = app.settings.immersive.last
            var current = profile
            current.lyricsPlacement = value
            current.spectrumPlacement = value.opposite
            app.settings.immersive[layout] = current
        })
    }

    private var visualizationPosition: Binding<ImmersivePlacement> {
        Binding(get: { profile.spectrumPlacement }, set: { value in
            let layout = app.settings.immersive.last
            var current = profile
            current.spectrumPlacement = value
            if layout == .spectrum, value != .background, value != .aroundCover {
                current.lyricsPlacement = value.opposite
            }
            app.settings.immersive[layout] = current
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if page != nil {
                    Button("Back", systemImage: "chevron.left") { page = page == .spectrumAdvanced ? .spectrum : nil }
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("immersive.settings.back")
                }
                Text(page?.title ?? "Immersive Settings")
                    .font(.headline)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Button("Done", action: close)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityIdentifier("immersive.settings.done")
            }
            .padding(.horizontal, 14)
            Divider()
            if let page {
                Form { pageContents(page) }
                    .scrollContentBackground(.hidden)
                    .accessibilityIdentifier("immersive.settings.detail")
                    .id(page)
            } else {
                settingsHome
            }
        }
        .confirmationDialog("Reset All Immersive Settings", isPresented: $resetAll, titleVisibility: .visible) {
            Button("Reset All Immersive Settings", role: .destructive) { app.settings.immersive = .init() }
        }
    }

    private var settingsHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Immersive Style").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 123), spacing: 8)], spacing: 8) {
                    ForEach(ImmersiveLayout.allCases) { layout in
                        let selected = app.settings.immersive.last == layout
                        Button {
                            app.settings.immersive.last = layout
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                layoutThumbnail(layout)
                                HStack {
                                    Text(layout.title).font(.caption.weight(.semibold))
                                    if selected { Image(systemName: "checkmark.circle.fill").font(.caption) }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(.white.opacity(selected ? 0.16 : 0.06), in: .rect(cornerRadius: 12))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("immersive.style.\(layout.rawValue)")
                    }
                }
                VStack(spacing: 2) {
                    ForEach(pages) { item in
                        Button {
                            page = item
                        } label: {
                            HStack(spacing: 10) {
                                Label(item.title, systemImage: item.icon)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 6)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("immersive.settings.\(item.rawValue)")
                    }
                }
                Button("Reset Current Style", role: .destructive) { app.settings.immersive.resetCurrent() }
                    .frame(minHeight: 44)
                Button("Reset All Immersive Settings", role: .destructive) { resetAll = true }
                    .frame(minHeight: 44)
            }
            .padding(12)
        }
        .accessibilityIdentifier("immersive.settings.home")
    }

    private var pages: [Page] {
        let featured: [Page] = switch app.settings.immersive.last {
        case .theater, .minimal: [.lyrics, .layout, .spectrum]
        case .album: [.layout, .lyrics, .spectrum]
        case .spectrum: [.spectrum, .layout, .lyrics]
        }
        return featured + [.appearance, .playback, .performance] + (diagnostics == nil ? [] : [.diagnostics])
    }

    private func layoutThumbnail(_ layout: ImmersiveLayout) -> some View {
        let art = RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.32))
        let lines = VStack(alignment: .leading, spacing: 3) {
            Capsule().fill(.white.opacity(0.34)).frame(width: 18, height: 2)
            Capsule().fill(.white.opacity(0.82)).frame(width: 36, height: 3)
            Capsule().fill(.white.opacity(0.34)).frame(width: 24, height: 2)
        }
        return Group {
            switch layout {
            case .theater: HStack(spacing: 9) { lines; art.frame(width: 17, height: 17) }
            case .album: HStack(spacing: 7) { art.frame(width: 25, height: 25); lines }
            case .spectrum:
                VStack(spacing: 4) {
                    Image(systemName: "waveform").font(.title3)
                    Capsule().fill(.white.opacity(0.68)).frame(width: 30, height: 2)
                }
            case .minimal: lines
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30)
        .accessibilityHidden(true)
    }

    @ViewBuilder private func pageContents(_ page: Page) -> some View {
        @Bindable var settings = app.settings
        switch page {
        case .layout:
                Section("Layout and Placement") {
                    #if !targetEnvironment(macCatalyst)
                    Toggle("Enter Automatically in Landscape", isOn: $settings.immersive.automaticLandscape)
                    #endif
                    Toggle("Show Song Information", isOn: setting(\.showsSong))
                    Toggle("Show Cover", isOn: setting(\.artwork))
                    if profile.artwork {
                        Picker("Cover Appearance", selection: setting(\.coverStyle)) {
                            ForEach(ImmersiveCover.allCases) { Text($0.title).tag($0) }
                        }
                        slider("Cover Size", \.artworkSize, 64...360, step: 1)
                        Toggle("Place Cover Before Lyrics", isOn: setting(\.artworkBeforeLyrics))
                        if settings.immersive.last == .theater || settings.immersive.last == .album {
                            slider("Lyrics Area", \.lyricsFraction, 0.35...0.8)
                        }
                    }
                    if profile.spectrumEnabled && settings.immersive.last == .spectrum {
                        Picker("Spectrum Layout", selection: setting(\.spectrumLayout)) {
                            ForEach(ImmersiveSpectrumLayout.allCases) { Text($0.title).tag($0) }
                        }
                        if profile.spectrumLayout == .custom {
                            Picker("Lyrics Position", selection: lyricsPosition) {
                                ForEach([ImmersivePlacement.top, .bottom, .left, .right]) { Text($0.title).tag($0) }
                            }
                        }
                        if profile.spectrumLayout == .backdrop {
                            slider("Background Spectrum Intensity", \.backdropOpacity, 0.10...0.50)
                        }
                    }
                }
        case .lyrics:
                Section("Lyrics Display") {
                    slider("Lyrics Text Size", \.originalSize, 20...80, step: 1)
                    Toggle("Fit Lyrics to Available Space", isOn: setting(\.fitsLyrics))
                    Picker("Chinese Lyrics", selection: setting(\.chineseDisplay)) {
                        ForEach(ImmersiveChineseDisplay.allCases) { Text($0.title).tag($0) }
                    }
                    slider("Lyrics Line Spacing", \.lineSpacing, 0...32, step: 1)
                    Picker("Lyrics Alignment", selection: setting(\.alignment)) {
                        ForEach(ImmersiveAlignment.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("Visible Lines", selection: setting(\.visibleLines)) {
                        Text("Scrollable Lyrics").tag(0)
                        Text("Single Line").tag(1)
                        Text("Two Lines").tag(2)
                        ForEach([3, 5], id: \.self) { Text($0.formatted()).tag($0) }
                    }
                    Toggle("Word-by-Word Highlighting", isOn: setting(\.words))
                    Toggle("Dim Surrounding Lines", isOn: setting(\.fadeNeighbors))
                    Toggle("Show Chinese Translation", isOn: setting(\.translation))
                    if profile.translation {
                        slider("Translation Text Size", \.translationSize, 14...40, step: 1)
                        slider("Space Between Languages", \.translationSpacing, 0...20, step: 1)
                    }
                    if profile.visibleLines == 0 { Toggle("Follow Lyrics Automatically", isOn: setting(\.autoFollow)) }
                    Toggle("Allow Manual Scrolling", isOn: setting(\.manualScroll))
                    Picker("Lyric Interaction", selection: setting(\.lyricsInteraction)) {
                        ForEach(ImmersiveLyricsInteraction.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("immersive.settings.lyricInteraction")
                    if profile.lyricsInteraction == .singleTap {
                        Text("A single tap on timed lyrics changes the playback position.").font(.footnote).foregroundStyle(.secondary)
                    }
                    ColorPicker("Lyrics Color", selection: setting(\.lyricColor.bindingColor), supportsOpacity: false)
                    Button("Plain Lyrics Reading", systemImage: "text.aligncenter") { self.page = .plainLyrics }
                }
        case .plainLyrics:
                Section("Plain Lyrics Reading") {
                    Picker("Reading Window", selection: setting(\.plainVisibleLines)) {
                        ForEach([3, 5, 7], id: \.self) { Text($0.formatted()).tag($0) }
                    }
                    Toggle("Fade Reading Edges", isOn: setting(\.plainFade))
                    Toggle("Snap to Nearest Line", isOn: setting(\.plainSnap))
                    Toggle("Reading Edge Bounce", isOn: setting(\.plainBounce))
                    slider("Lyrics Text Size", \.originalSize, 20...80, step: 1)
                    slider("Lyrics Line Spacing", \.lineSpacing, 0...32, step: 1)
                    Picker("Lyrics Alignment", selection: setting(\.alignment)) {
                        ForEach(ImmersiveAlignment.allCases) { Text($0.title).tag($0) }
                    }
                }
        case .spectrum:
            Section("Audio Visualization") {
                Toggle("Show Audio Visualization", isOn: setting(\.spectrumEnabled))
                if profile.spectrumEnabled {
                    Picker("Visualization Type", selection: setting(\.spectrum)) {
                        ForEach(ImmersiveSpectrum.allCases) { Text($0.title).tag($0) }
                    }
                    .accessibilityIdentifier("immersive.settings.visualizationType")
                    if profile.spectrum != .waveform {
                        Picker("Display Density", selection: setting(\.bands)) {
                            Text("Automatic").tag(0)
                            ForEach(AudioVisualizationDisplay.densities, id: \.self) { Text($0.formatted()).tag($0) }
                        }
                        .accessibilityIdentifier("immersive.settings.visualizationDensity")
                    }
                    slider("Sensitivity", \.sensitivity, 0.1...1)
                    if profile.spectrum != .waveform {
                        Picker("Rhythm Style", selection: setting(\.visualization.rhythm)) {
                            ForEach(ImmersiveRhythm.allCases) { Text($0.title).tag($0) }
                        }
                    }
                    Picker("Visualization Color Style", selection: setting(\.spectrumTint)) {
                        ForEach(ImmersiveSpectrumTint.allCases) { Text($0.title).tag($0) }
                    }
                    if profile.spectrumTint != .album && profile.spectrumTint != .highContrast
                        && !(profile.spectrum == .led && profile.visualization.classicLED) {
                        ColorPicker("Visualization Color", selection: setting(\.spectrumColor.bindingColor), supportsOpacity: false)
                    }
                    Button("Advanced Visualization", systemImage: "slider.horizontal.3") { self.page = .spectrumAdvanced }
                        .accessibilityIdentifier("immersive.settings.spectrumAdvanced")
                    Button("Restore Recommended Visualization") {
                        app.settings.immersive[app.settings.immersive.last].restoreRecommendedVisualization()
                    }
                }
            }
        case .spectrumAdvanced:
            visualizationAdvanced
        case .appearance:
                Section("Background and Appearance") {
                    Picker("Background", selection: setting(\.background)) {
                        ForEach(ImmersiveBackground.allCases) { Text($0.title).tag($0) }
                    }
                    if profile.background == .color {
                        ColorPicker("Background Color", selection: setting(\.backgroundColor.bindingColor), supportsOpacity: false)
                    }
                    if profile.background != .black { slider("Background Brightness", \.backgroundBrightness, 0.1...1) }
                    if profile.background == .artwork { slider("Background Blur", \.backgroundBlur, 4...65, step: 1) }
                }
        case .playback:
                Section("Playback Controls") {
                    Picker("Hide Playback Controls", selection: setting(\.autoHide)) {
                        Text("Always Show").tag(0)
                        ForEach([3, 5, 10], id: \.self) { seconds in Text("\(seconds) Seconds").tag(seconds) }
                    }
                    Toggle("Controls at Top", isOn: setting(\.controlsOnTop))
                    Toggle("Show Progress When Controls Are Hidden", isOn: setting(\.passiveProgress))
                    Toggle("Show Volume", isOn: setting(\.volume))
                    Toggle("Show AirPlay", isOn: setting(\.airPlay))
                    Toggle("Show Favorite", isOn: setting(\.favorite))
                    Toggle("Show Queue", isOn: setting(\.queue))
                    Toggle("Show Skip Controls", isOn: setting(\.skips))
                    Toggle("Show Sleep Timer", isOn: setting(\.sleep))
                }
        case .performance:
                Section("Display and Performance") {
                    Toggle("Keep Screen Awake", isOn: $settings.immersive.keepScreenAwake)
                    #if !targetEnvironment(macCatalyst)
                    Toggle("Use Custom Screen Brightness", isOn: $settings.immersive.customBrightness)
                    if settings.immersive.customBrightness {
                        Slider(value: $settings.immersive.brightness, in: 0.1...1, step: 0.05) { Text("Screen Brightness") }
                    }
                    #endif
                    if profile.spectrumEnabled {
                        Picker("Frame Rate Limit", selection: setting(\.fps)) {
                            Text("Automatic").tag(0)
                            ForEach([30, 60, 80, 120].filter { $0 <= maximumFrameRate || $0 == profile.fps }, id: \.self) { fps in
                                Text("\(fps) FPS").tag(fps)
                                    .disabled(fps > maximumFrameRate)
                            }
                        }
                    }
                    Picker("Performance", selection: $settings.immersive.performance) {
                        ForEach(ImmersivePerformance.allCases) { Text($0.title).tag($0) }
                    }
                }
        case .diagnostics:
            if let diagnostics { ImmersiveVisualizationDiagnosticsSection(model: diagnostics) }
        }
    }

    @ViewBuilder private var visualizationAdvanced: some View {
        let spectrum = profile.spectrum
        let envelope = spectrum == .flow || (spectrum == .mirrored && profile.usesEnvelope)
        let frequency = spectrum != .waveform && !envelope
        Section("Layout and Placement") {
            Picker("Visualization Position", selection: visualizationPosition) {
                ForEach([ImmersivePlacement.top, .bottom, .left, .right, .background]) { Text($0.title).tag($0) }
                if profile.artwork && spectrum == .ring { Text(ImmersivePlacement.aroundCover.title).tag(ImmersivePlacement.aroundCover) }
            }
            Picker("Visualization Alignment", selection: setting(\.spectrumAlignment)) {
                ForEach(ImmersiveAlignment.allCases) { Text($0.title).tag($0) }
            }
            slider("Visualization Width", \.visualWidth, 0.3...1)
            slider("Visualization Height", \.amplitude, 0.1...1)
            slider("Visualization Opacity", \.spectrumOpacity, 0.1...1)
            slider("Soft Glow", \.visualization.glow, 0...0.7)
        }
        Section("Audio Response") {
            Toggle("Automatic Display Gain", isOn: setting(\.visualization.automaticGain))
            if spectrum != .waveform { slider("Display Dynamic Range", \.visualization.dynamicRange, 40...90, step: 1) }
            if frequency {
                Toggle("Reverse Frequency Order", isOn: setting(\.reverseBands))
                slider("Attack Time", \.attack, 0.005...0.15, step: 0.005)
                slider("Release Time", \.release, 0.03...0.50, step: 0.005)
                slider("Smoothing", \.smoothness, 0...0.9)
                Toggle("Hold Peaks", isOn: setting(\.showsPeaks))
                if profile.showsPeaks {
                    slider("Peak Hold Duration", \.visualization.peakHold, 0...0.30, step: 0.01)
                    slider("Peak Fall Time", \.visualization.peakRelease, 0.04...0.65, step: 0.01)
                    slider("Peak Opacity", \.visualization.peakOpacity, 0.15...1)
                    ColorPicker("Peak Color", selection: setting(\.visualization.peakColor.bindingColor), supportsOpacity: false)
                }
            }
        }
        if spectrum == .bars || spectrum == .led || spectrum == .mirrored || (envelope && profile.visualization.historyBars) {
            Section("Bar Appearance") {
                slider("Bar Spacing", \.gap, 0...10, step: 0.5)
                slider("Bar Width", \.columnsWeight, 0.2...1)
                slider("Bar Roundness", \.visualization.corner, 0...1)
                if spectrum == .bars || spectrum == .led {
                    Toggle("Mirror Bars Left and Right", isOn: setting(\.bilateralBands))
                }
                if spectrum == .led {
                    Stepper("LED Segments: \(profile.visualization.ledSegments)", value: setting(\.visualization.ledSegments), in: 6...28)
                    slider("LED Segment Spacing", \.visualization.ledGap, 0...3, step: 0.1)
                    Toggle("Classic LED Colors", isOn: setting(\.visualization.classicLED))
                }
            }
        }
        if spectrum == .mirrored {
            Section("Symmetric Spectrum") {
                Toggle("Use PCM Amplitude Envelope", isOn: setting(\.usesEnvelope))
                Toggle("Show Center Line", isOn: setting(\.visualization.centerLine))
                slider("Vertical Balance", \.visualization.symmetry, 0.30...0.70)
            }
        }
        if spectrum == .waveform || spectrum == .ring {
            Section {
                slider("Line Thickness", \.lineWeight, 1...5)
                if spectrum == .waveform {
                    Picker("Oscilloscope Points", selection: setting(\.visualization.scopePoints)) {
                        Text("Automatic").tag(0)
                        ForEach([512, 1024, 2048], id: \.self) { Text($0.formatted()).tag($0) }
                    }
                    Stepper("Time Window: \(profile.visualization.scopeWindow) ms",
                            value: setting(\.visualization.scopeWindow), in: 10...100, step: 5)
                    Picker("PCM Channel", selection: setting(\.visualization.scopeChannel)) {
                        ForEach(ImmersiveScopeChannel.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Align to Rising Zero Crossing", isOn: setting(\.visualization.scopeTrigger))
                } else {
                    slider("Ring Radius", \.ringRadius, 0.25...0.8)
                    slider("Rotation", \.ringAngle, 0...360, step: 1)
                    Toggle("Extend Inward", isOn: setting(\.ringInward))
                }
            }
        }
        if envelope {
            Section("Rolling Amplitude") {
                Picker("Amplitude History", selection: setting(\.visualization.historySeconds)) {
                    ForEach([0.5, 1, 2, 3], id: \.self) { Text("\($0.formatted()) s").tag($0) }
                }
                Toggle("Use Peak Instead of RMS", isOn: setting(\.visualization.historyUsesPeak))
                Toggle("Reverse History Direction", isOn: setting(\.visualization.reverseHistory))
                if spectrum == .flow {
                    Toggle("Display History as Bars", isOn: setting(\.visualization.historyBars))
                    Toggle("Symmetric History", isOn: setting(\.visualization.historySymmetric))
                }
                Toggle("Layered History Glow", isOn: setting(\.visualization.historyLayers))
            }
        }
    }

    private func slider(_ title: LocalizedStringKey, _ path: WritableKeyPath<ImmersiveProfile, Double>,
                        _ range: ClosedRange<Double>, step: Double = 0.05) -> some View {
        VStack(alignment: .leading) {
            LabeledContent {
                Text(profile[keyPath: path], format: .number.precision(.fractionLength(0...2))).monospacedDigit()
            } label: { Text(title) }
            Slider(value: setting(path), in: range, step: step) { Text(title) }
        }
    }
}
