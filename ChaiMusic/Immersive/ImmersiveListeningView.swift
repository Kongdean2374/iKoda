import ChaiMusicCore
import SwiftUI
import UIKit

struct ImmersiveListeningView: View {
    let close: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var screen = ImmersiveScreenController()
    @State private var window: UIWindow?
    @State private var lock = ImmersiveInteractionLock()
    @State private var overlayTask: Task<Void, Never>?
    @State private var controlsVisible = true
    @State private var showSettings = false
    @State private var tool: Tool?
    @State private var pressure = false
    @State private var constrained = false
    @State private var visuals = ImmersiveVisualFrame()
    @State private var diagnostics = ImmersiveVisualDiagnostics()
    @State private var thermal = ProcessInfo.ThermalState.nominal
    @State private var lowPower = false
    @State private var memoryConstrained = false
    @State private var appeared = false
    @State private var scrubbing = false
    @State private var visualListener = UUID()
    @State private var plainReadingRow: Int?

    private enum Tool: String, Identifiable {
        case queue, sleep, sources
        var id: String { rawValue }
    }

    private var preferences: ImmersivePreferences { app.settings.immersive }
    private var profile: ImmersiveProfile { preferences[preferences.last] }
    private var awake: Bool { appeared && scene == .active && player.sleepTimerState.completion == nil }
    private var visualSurfaceVisible: Bool { awake && tool == nil }
    private var spectrumPlacement: ImmersivePlacement {
        switch preferences.last == .spectrum ? profile.spectrumLayout : .custom {
        case .separate, .full: .bottom
        case .backdrop: .background
        case .custom: profile.spectrumPlacement
        }
    }
    private var spectrumIsVisible: Bool {
        profile.spectrumEnabled && (spectrumPlacement != .background || profile.backdropOpacity > 0)
    }
    private var drawing: Bool {
        visualSurfaceVisible && spectrumIsVisible && player.wantsToPlay && !player.isBuffering
            && player.current != nil && !pressure
    }
    private var constrainedGraphics: Bool { constrained || preferences.performance == .efficient }
    private var maximumFPS: Int { window?.windowScene?.screen.maximumFramesPerSecond ?? 60 }
    private var fps: Int {
        AudioVisualizationAnalysis.frameRate(preference: profile.fps, displayMaximum: maximumFPS,
            automatic: maximumFPS >= 120 ? 120 : 60, constrained: constrainedGraphics || reduceMotion)
    }
    private var analysisFPS: Int { constrainedGraphics ? 24 : preferences.performance == .detailed ? 72 : 50 }
    private var bandLimit: Int { constrainedGraphics ? 64 : preferences.performance == .detailed ? 256 : 192 }
    private var thermalLabel: String {
        switch thermal {
        case .nominal: String(localized: "Nominal")
        case .fair: String(localized: "Fair")
        case .serious: String(localized: "Serious")
        case .critical: String(localized: "Critical")
        @unknown default: String(localized: "Unknown")
        }
    }
    private var resourceLabel: String {
        if memoryConstrained { return String(localized: "Memory Pressure") }
        if pressure || thermal == .fair { return String(localized: "Thermal Protection") }
        if lowPower { return String(localized: "Low Power Mode") }
        if reduceMotion { return String(localized: "Reduce Motion") }
        if preferences.performance == .efficient { return String(localized: "Power Saving") }
        if profile.fps > maximumFPS { return String(localized: "Screen Refresh Limit") }
        return String(localized: "None")
    }

    private struct Work: Equatable {
        var active: Bool
        var track: String?
        var seek: UInt64
        var route: AudioOutputRoute
        var fps: Int
    }

    private var analyzesSpectrum: Bool {
        profile.spectrum != .waveform && profile.spectrum != .flow
            && !(profile.spectrum == .mirrored && profile.usesEnvelope)
    }

    private var waveformPoints: Int {
        let preference = profile.visualization.scopePoints
        if constrainedGraphics { return 512 }
        if preference > 0 { return preference }
        return 2048
    }

    var body: some View {
        observedSurface
        .sheet(item: $tool, onDismiss: scheduleHide) { tool in
            NavigationStack {
                Group {
                    switch tool {
                    case .queue: QueuePanel().padding()
                    case .sleep: SleepTimerSettingsView(startsWithCustomDuration: false)
                    case .sources: LyricsVersionsView()
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { self.tool = nil } }
                }
            }
            .appEnvironment(app)
        }
    }

    private var playerSurface: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width > geometry.size.height
            ZStack {
                background
                if showSettings {
                    settingsStage(size: geometry.size, wide: wide)
                } else {
                    playerStage(wide: wide)
                    if lock.isLocked { lockOverlay.zIndex(1) }
                }
            }
            .onChange(of: wide, initial: true) { _, _ in
                if controlsVisible { scheduleHide() }
            }
        }
        #if DEBUG
        .safeAreaInset(edge: .top, spacing: 0) {
            if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestLyricGestures") {
                Text(player.audioVisualizationSeek.formatted())
                    .font(.caption2)
                    .accessibilityIdentifier("immersive.test.seekCount")
            }
            if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestTimedScroll") {
                Button { player.seek(to: 125) } label: { Text(verbatim: "Next fixture cue") }
                    .font(.caption2)
                    .accessibilityIdentifier("immersive.test.nextCue")
            }
        }
        #endif
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .background {
            ImmersiveWindowProbe(onChange: updateWindow)
                .accessibilityHidden(true)
        }
        .background {
            if !lock.isLocked && tool == nil && !showSettings {
                LyricsTranslationDownloadHost(coordinator: app.lyricsTranslation)
            }
        }
        .interactiveDismissDisabled()
        .onChange(of: app.lyricsTranslation.versions.current?.id) { _, _ in plainReadingRow = nil }
        .persistentSystemOverlays(controlsVisible && !lock.isLocked && !showSettings ? .visible : .hidden)
    }

    private var playerLifecycle: some View {
        playerSurface
        .onAppear {
            appeared = true
            updateSystemLimits()
            updateWindow(window)
            app.settings.immersiveTranslationsVisible = profile.translation
            updateScreen()
            scheduleHide()
        }
        .onDisappear {
            appeared = false
            app.settings.immersiveTranslationsVisible = false
            overlayTask?.cancel()
            lock = .init()
            player.setAudioVisualization(false, listener: visualListener)
            updateScreen()
        }
        .onChange(of: profile.translation) { _, value in app.settings.immersiveTranslationsVisible = value }
        .onChange(of: awake) { _, value in
            updateScreen()
            if value {
                lock.hideIfExpired(at: .now)
                scheduleHide()
            }
        }
        .onChange(of: preferences.keepScreenAwake) { _, _ in updateScreen() }
        .onChange(of: preferences.customBrightness) { _, _ in updateScreen() }
        .onChange(of: preferences.brightness) { _, _ in updateScreen() }
        .onChange(of: profile.autoHide) { _, _ in scheduleHide() }
        .onChange(of: voiceOver) { _, _ in scheduleHide() }
        .onChange(of: player.sleepTimerState.completion) { _, completion in
            if completion != nil { overlayTask?.cancel(); close() }
        }
    }

    private var observedSurface: some View {
        playerLifecycle
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in updateSystemLimits() }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in updateSystemLimits() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            memoryConstrained = true
            updateSystemLimits()
            visuals.frame = nil
        }
        .onChange(of: player.current?.id) { _, _ in
            plainReadingRow = nil
            memoryConstrained = false
            updateSystemLimits()
        }
        .onChange(of: fps, initial: true) { _, _ in updateDiagnostics() }
        .onChange(of: resourceLabel) { _, _ in updateDiagnostics() }
        .onChange(of: profile.fps) { _, _ in updateDiagnostics() }
        .onChange(of: profile.bands) { _, _ in updateDiagnostics() }
        .onChange(of: profile.spectrumEnabled) { _, _ in updateDiagnostics() }
        .onChange(of: maximumFPS) { _, _ in updateDiagnostics() }
        .task(id: showSettings && awake) { await publishVisibleDiagnostics() }
        .task(id: Work(active: drawing, track: player.current?.id, seek: player.audioVisualizationSeek,
                       route: player.audioOutputRoute, fps: analysisFPS)) {
            await sampleAudio()
        }
    }

    private func publishVisibleDiagnostics() async {
        guard showSettings && awake else { return }
        while !Task.isCancelled {
            diagnostics.publish(at: ProcessInfo.processInfo.systemUptime)
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    private func sampleAudio() async {
        let current = player.current?.id
        let seek = player.audioVisualizationSeek
        let route = player.audioOutputRoute
        if drawing { visuals.source = UUID() }
        visuals.frame = nil
        visuals.unavailable = false
        diagnostics.reset()
        player.setAudioVisualization(drawing, listener: visualListener)
        guard drawing else { return }
        let sampler = ImmersiveAudioSampler()
        let interval = Duration.microseconds(1_000_000 / analysisFPS)
        var next = ContinuousClock.now
        var lastUsable = next
        var foundTap = false
        while !Task.isCancelled {
            let result: ImmersiveAudioReading?
            let input = player.audioVisualizationInput
            if let input {
                foundTap = true
                let options = profile.visualization
                result = await sampler.read(input, near: player.audioVisualizationPlaybackTime, spectrum: analyzesSpectrum,
                    constrained: constrainedGraphics, window: options.scopeWindow,
                    points: profile.spectrum == .waveform ? waveformPoints : 2,
                    trigger: profile.spectrum == .waveform && options.scopeTrigger,
                    channel: options.scopeChannel.rawValue)
            } else { result = nil }
            guard !Task.isCancelled, player.current?.id == current, player.audioVisualizationSeek == seek,
                  player.audioOutputRoute == route, drawing else { return }
            if let result, input === player.audioVisualizationInput {
                lastUsable = .now
                visuals.frame = result
                if visuals.unavailable { visuals.unavailable = false }
                diagnostics.recordAnalysis(result)
            } else if lastUsable.duration(to: .now) > .milliseconds(350) {
                if !visuals.unavailable {
                    visuals.frame = nil
                    visuals.unavailable = true
                }
                // An installed tap can resume after the output stalls. Probe it
                // gently until fresh PCM returns; skip the FFT while it is absent.
                if !foundTap, lastUsable.duration(to: .now) > .seconds(4) {
                    player.setAudioVisualization(false, listener: visualListener)
                    return
                }
            }
            let delay = lastUsable.duration(to: .now) > .seconds(1) ? Duration.milliseconds(250) : interval
            next += delay
            if next < .now { next = .now + delay }
            do { try await Task.sleep(until: next, clock: .continuous) } catch { return }
        }
    }

    private func updateSystemLimits() {
        let system = ProcessInfo.processInfo
        lowPower = system.isLowPowerModeEnabled
        thermal = system.thermalState
        constrained = lowPower || thermal != .nominal
        pressure = memoryConstrained || thermal == .serious || thermal == .critical
        updateDiagnostics()
    }

    private func updateDiagnostics() {
        diagnostics.update(request: profile.fps, maximum: maximumFPS, effective: fps,
            active: profile.spectrumEnabled, bands: profile.bands == 0 ? bandLimit : min(profile.bands, bandLimit),
            savedPower: lowPower, thermal: thermalLabel, throttle: resourceLabel)
    }

    private func updateScreen() {
        screen.update(screen: window?.windowScene?.screen, active: awake, keepAwake: preferences.keepScreenAwake,
                      brightness: preferences.customBrightness ? preferences.brightness : nil)
    }

    private func updateWindow(_ host: UIWindow?) {
        window = host
        updateScreen()
    }

    private func toggleControls() {
        guard !lock.isLocked, !showSettings, tool == nil, !scrubbing else { return }
        transition { controlsVisible.toggle() }
        if controlsVisible { scheduleHide() } else { overlayTask?.cancel() }
    }

    private func scheduleHide() {
        overlayTask?.cancel()
        if lock.isLocked, let expiry = lock.revealUntil {
            overlayTask = Task {
                do { try await Task.sleep(for: max(.zero, ContinuousClock.now.duration(to: expiry))) } catch { return }
                transition { lock.hideIfExpired(at: .now) }
            }
        } else if !lock.isLocked, profile.autoHide > 0, !showSettings, tool == nil, !voiceOver, !scrubbing {
            overlayTask = Task {
                do { try await Task.sleep(for: .seconds(profile.autoHide)) } catch { return }
                transition { controlsVisible = false }
            }
        }
    }

    private func transition(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18), change)
    }

    private var lockOverlay: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: revealLock) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ignoresSafeArea()
            .accessibilityLabel("Show Unlock Button")
            .accessibilityHidden(lock.revealUntil != nil)
            .accessibilityIdentifier("immersive.lock.shield")
            if lock.revealUntil != nil {
                Button {
                    if lock.unlock(at: .now) {
                        controlsVisible = true
                        scheduleHide()
                    } else { revealLock() }
                } label: {
                    Image(systemName: "lock.fill").font(.body.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(width: 44, height: 44)
                        .background(.white, in: Circle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 12)
                .padding(.top, 4)
                .accessibilityLabel("Unlock Touch Controls")
                .accessibilityIdentifier("immersive.lock.unlock")
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func revealLock() {
        lock.hideIfExpired(at: .now)
        guard lock.revealUntil == nil else { return }
        transition { lock.showIfHidden(at: .now) }
        scheduleHide()
    }

    private var background: some View {
        ZStack {
            Color.black
            switch profile.background {
            case .black: Color.clear
            case .artwork:
                if !reduceTransparency {
                    GeometryReader { geometry in
                        ArtworkView(artwork: player.current?.artwork, size: max(geometry.size.width, geometry.size.height), fillsFrame: true)
                            .blur(radius: profile.backgroundBlur)
                            .scaleEffect(1.12)
                    }
                }
            case .palette:
                LinearGradient(colors: app.settings.playbackPalette(album: app.nowPlayingPalette.palette).mesh, startPoint: .topLeading, endPoint: .bottomTrailing)
            case .gradient: LinearGradient(colors: [Color.indigo, Color.black], startPoint: .top, endPoint: .bottom)
            case .color: profile.backgroundColor.color
            case .motion:
                MeshBackground(palette: app.settings.playbackPalette(album: app.nowPlayingPalette.palette),
                               isAnimating: visualSurfaceVisible && !showSettings && player.wantsToPlay && !constrainedGraphics && !reduceMotion)
            }
            Color.black.opacity(max(0.44, 1 - profile.backgroundBrightness))
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture { toggleControls() }
        .allowsHitTesting(!lock.isLocked)
        .accessibilityHidden(true)
    }

    private func playerStage(wide: Bool) -> some View {
        let active = controlsVisible && !lock.isLocked
        return VStack(spacing: 4) {
            if active || profile.showsSong || preferences.last != .spectrum || profile.spectrumLayout != .full {
                header(wide: wide, interactive: active)
                    .frame(height: 44)
                    .clipped()
            }
            if profile.controlsOnTop { dock(visible: active) }
            GeometryReader { geometry in
                content(size: geometry.size, wide: wide)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                    .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: toggleControls) }
            }
            if !profile.controlsOnTop { dock(visible: active) }
        }
        .padding(.horizontal, wide ? 12 : 10)
        .padding(.vertical, 4)
        .accessibilityHidden(lock.isLocked)
        .allowsHitTesting(!lock.isLocked)
    }

    private func settingsStage(size: CGSize, wide: Bool) -> some View {
        HStack(spacing: 14) {
            if wide && size.width > 590 {
                VStack(spacing: 4) {
                    if profile.showsSong && (preferences.last != .album || !profile.artwork) {
                        songDescription(compact: true)
                            .frame(height: 38)
                            .clipped()
                    }
                    if profile.passiveProgress && profile.controlsOnTop { ImmersivePassiveProgress() }
                    GeometryReader { geometry in
                        content(size: geometry.size, wide: geometry.size.width > geometry.size.height)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                    }
                    if profile.passiveProgress && !profile.controlsOnTop { ImmersivePassiveProgress() }
                }
                .padding(8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            ImmersiveSettingsView(maximumFrameRate: maximumFPS, diagnostics: diagnostics, close: dismissSettings)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(width: wide && size.width > 590 ? min(380, size.width * 0.53) : nil)
                .clipped()
                .background(reduceTransparency ? AnyShapeStyle(Color.black) : AnyShapeStyle(.regularMaterial),
                            in: RoundedRectangle(cornerRadius: 20))
        }
        .padding(6)
    }

    private func content(size: CGSize, wide: Bool) -> some View {
        let mainStyle = preferences.last == .spectrum
        let mode = mainStyle ? profile.spectrumLayout : .custom
        let placement = spectrumPlacement
        let inBackground = profile.spectrumEnabled && placement == .background
        let aroundArtwork = profile.spectrumEnabled && profile.spectrum == .ring
            && placement == .aroundCover && profile.artwork
        let separateSpectrum = profile.spectrumEnabled && !inBackground && !aroundArtwork
        let horizontalSpectrum = wide && [.left, .right].contains(placement)
        let spectrumFirst = [.top, .left].contains(placement)
        let hasLyrics = app.lyricsTranslation.versions.current?.songID == player.current?.id && player.current != nil

        return Group {
            if profile.spectrumEnabled && mode == .full {
                spectrumRegion(width: size.width, height: size.height)
            } else if separateSpectrum && (hasLyrics || !mainStyle || profile.artwork) {
                let layout = horizontalSpectrum ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 4))
                let plain: Bool = if case .plain? = app.lyricsTranslation.versions.current?.lyrics { true } else { false }
                let primaryShare = plain ? 0.35 : showSettings ? 0.52 : 0.58
                let spectrumWidth = horizontalSpectrum ? max(0, size.width * (mainStyle ? primaryShare : 0.21) - 4) : size.width
                let proportion: Double = mainStyle ? primaryShare : profile.spectrum == .ring ? 0.42 : 0.23
                let spectrumHeight = horizontalSpectrum ? size.height : max(0, size.height * proportion - 2)
                let innerSize = CGSize(width: max(0, size.width - (horizontalSpectrum ? spectrumWidth + 8 : 0)),
                                       height: max(0, size.height - (horizontalSpectrum ? 0 : spectrumHeight + 4)))
                layout {
                    if spectrumFirst { spectrumRegion(width: spectrumWidth, height: spectrumHeight) }
                    mainContent(size: innerSize, wide: wide)
                    if !spectrumFirst { spectrumRegion(width: spectrumWidth, height: spectrumHeight) }
                }
            } else if separateSpectrum && mainStyle {
                spectrumRegion(width: size.width, height: size.height)
            } else {
                mainContent(size: size, wide: wide)
            }
        }
        .background {
            if inBackground && spectrumIsVisible {
                spectrum.opacity(profile.backdropOpacity).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func spectrumRegion(width: CGFloat, height: CGFloat) -> some View {
        spectrum.frame(width: width, height: height)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("immersive.region.spectrum")
            .accessibilityLabel("Audio Visualization")
    }

    @ViewBuilder private func mainContent(size: CGSize, wide: Bool) -> some View {
        let side = profile.artwork && wide && (preferences.last == .album || preferences.last == .theater)
        let gap: CGFloat = side ? 14 : 5
        let artworkFraction = preferences.last == .album ? 0.48 : 0.28
        let lyricFraction = preferences.last == .minimal || preferences.last == .spectrum
            ? 0.74 : min(0.82, max(0.43, profile.lyricsFraction))
        let artWidth = side ? max(0, (size.width - gap) * min(0.57, max(0.18, 1 - lyricFraction))) : size.width
        let artHeight = side ? size.height : max(0, (size.height - gap) * artworkFraction)
        if profile.artwork {
            let layout = side ? AnyLayout(HStackLayout(spacing: gap)) : AnyLayout(VStackLayout(spacing: gap))
            layout {
                if profile.artworkBeforeLyrics { artworkRegion(width: artWidth, height: artHeight, showInfo: preferences.last == .album) }
                lyricsRegion(width: side ? max(0, size.width - artWidth - gap) : size.width,
                             height: side ? size.height : max(0, size.height - artHeight - gap), wide: wide)
                if !profile.artworkBeforeLyrics { artworkRegion(width: artWidth, height: artHeight, showInfo: preferences.last == .album) }
            }
        } else {
            lyricsRegion(width: size.width, height: size.height, wide: wide)
        }
    }

    private func artworkRegion(width: CGFloat, height: CGFloat, showInfo: Bool) -> some View {
        VStack(spacing: 3) {
            GeometryReader { geometry in
                let dimension = max(0, min(profile.artworkSize, geometry.size.width - 8, geometry.size.height - 4))
                if dimension >= 20 {
                    cover(size: dimension)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
            if showInfo && profile.showsSong && height >= 74 { songDescription() }
        }
        .frame(width: width, height: height)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("immersive.region.artwork")
        .accessibilityLabel("Cover")
    }

    private func lyricsRegion(width: CGFloat, height: CGFloat, wide: Bool) -> some View {
        ImmersiveLyricDisplay(profile: profile, wide: wide, onControlsTap: toggleControls,
                              plainReadingRow: showSettings ? .constant(plainReadingRow) : $plainReadingRow)
            .frame(width: width, height: height)
            .clipped()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("immersive.region.lyrics")
            .accessibilityLabel("Lyrics")
    }

    private var spectrum: some View {
        ImmersiveVizLayer(model: visuals, profile: profile, limit: bandLimit, active: drawing, mayRender: visualSurfaceVisible && !pressure, fps: fps,
                          albumColor: app.settings.playbackPalette(album: app.nowPlayingPalette.palette).accent, diagnostics: diagnostics)
    }

    private func cover(size: CGFloat) -> some View {
        ZStack {
            if profile.spectrumEnabled && profile.spectrum == .ring && profile.spectrumPlacement == .aroundCover
                && (preferences.last != .spectrum || profile.spectrumLayout == .custom) {
                spectrum.frame(width: size, height: size)
            }
            let coverSize = profile.spectrumEnabled && profile.spectrum == .ring && profile.spectrumPlacement == .aroundCover
                ? size * profile.ringRadius * 0.86 : size
            switch profile.coverStyle {
            case .square:
                ArtworkView(artwork: player.current?.artwork, size: coverSize, cornerRadius: 12)
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)) }
                    .shadow(color: .black.opacity(0.36), radius: 7, y: 4)
            case .glass:
                ArtworkView(artwork: player.current?.artwork, size: coverSize * 0.86, cornerRadius: 15)
                    .padding(7).glassEffect(in: .rect(cornerRadius: 18))
            case .record:
                TimelineView(.animation(minimumInterval: 1.0 / 30,
                               paused: !visualSurfaceVisible || !player.wantsToPlay || reduceMotion || constrainedGraphics)) { _ in
                    ZStack {
                        Circle().fill(.black.opacity(0.84))
                        ForEach(1..<6) { index in
                            Circle().strokeBorder(.white.opacity(index.isMultiple(of: 2) ? 0.14 : 0.07), lineWidth: 1)
                                .padding(Double(index) * coverSize / 16)
                        }
                        AngularGradient(colors: [.clear, .white.opacity(0.12), .clear, .white.opacity(0.08), .clear],
                                        center: .center)
                            .clipShape(.circle)
                        ArtworkView(artwork: player.current?.artwork, size: coverSize * 0.57, circle: true)
                            .rotationEffect(.degrees(reduceMotion || constrainedGraphics ? 0 : player.position() * 24))
                        Circle().fill(.black).frame(width: 6, height: 6)
                    }
                    .frame(width: coverSize, height: coverSize)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func songDescription(compact: Bool = false) -> some View {
        VStack(spacing: compact ? 0 : 3) {
            if let song = player.current {
                Text(song.title).font(.headline.weight(.semibold)).lineLimit(compact ? 1 : 2)
                    .truncationMode(compact ? .middle : .tail)
                    .minimumScaleFactor(0.75)
                Text(song.artistLine).font(compact ? .caption : .subheadline).foregroundStyle(.white.opacity(0.76))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
        }
        .multilineTextAlignment(.center)
    }

    private func dismissSettings() {
        transition {
            showSettings = false
            controlsVisible = true
        }
        scheduleHide()
    }

    private func header(wide: Bool, interactive: Bool) -> some View {
        HStack(spacing: 4) {
            if interactive {
                icon("Close", "xmark") { close() }
                    .glassEffect(in: .circle)
                    .accessibilityIdentifier("immersive.close")
                    .transition(.identity)
            } else {
                Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
            }
            Group {
                if profile.showsSong && (preferences.last != .album || !profile.artwork) {
                    songDescription(compact: true)
                } else if let song = player.current {
                    Color.clear
                        .accessibilityLabel(Text(song.title))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier(wide ? "immersive.song.landscape" : "immersive.song.portrait")
            if interactive {
                HStack(spacing: 4) {
                    Menu {
                        Picker("Immersive Style", selection: Binding(get: { preferences.last }, set: { app.settings.immersive.last = $0; scheduleHide() })) {
                            ForEach(ImmersiveLayout.allCases) { Text($0.title).tag($0) }
                        }
                        Button("Immersive Settings", systemImage: "slider.horizontal.3") {
                            transition { showSettings = true }
                            overlayTask?.cancel()
                        }
                        .accessibilityIdentifier("immersive.settings.open")
                        Button("Lyrics Sources", systemImage: "square.stack") { tool = .sources }
                        Button("Exit Immersive Listening", systemImage: "xmark") { close() }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(in: .circle)
                    .accessibilityLabel("Immersive Settings")
                    .accessibilityIdentifier("immersive.settings")

                    icon("Lock Touch Controls", "lock.open") {
                        guard tool == nil, !showSettings, !scrubbing else { return }
                        lock.lock(at: .now)
                        controlsVisible = false
                        scheduleHide()
                    }
                    .glassEffect(in: .circle)
                    .accessibilityIdentifier("immersive.lock.lock")
                }
                .transition(.identity)
            } else {
                Color.clear.frame(width: 92, height: 44).accessibilityHidden(true)
            }
        }
    }

    private func dock(visible: Bool) -> some View {
        Group {
            if visible {
                VStack(spacing: 0) {
                    Scrubber(compact: true, height: 44, onScrubbing: { active in
                        scrubbing = active
                        scheduleHide()
                    })
                    ViewThatFits(in: .horizontal) {
                        transportButtons
                        ScrollView(.horizontal) { transportButtons }.scrollIndicators(.hidden)
                    }
                    if profile.volume { VolumeSlider().frame(height: 34) }
                }
                .padding(.horizontal, 6)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("immersive.region.transport")
                .accessibilityLabel("Playback Controls")
                .transition(.identity)
            } else if profile.passiveProgress {
                ImmersivePassiveProgress()
            }
        }
    }

    private var transportButtons: some View {
        HStack(spacing: 3) {
            if profile.skips { icon("Jump Back", app.settings.skipInterval.backSymbol) { player.seek(to: player.position() - app.settings.skipInterval.seconds) } }
            icon("Previous", "backward.fill") { player.previous() }
            icon(player.wantsToPlay ? "Pause" : "Play", player.wantsToPlay ? "pause.fill" : "play.fill") {
                player.togglePlayPause(from: "Immersive Listening")
            }.accessibilityIdentifier("immersive.transport")
            icon("Next", "forward.fill") { player.next() }
            if profile.skips { icon("Jump Forward", app.settings.skipInterval.forwardSymbol) { player.seek(to: player.position() + app.settings.skipInterval.seconds) } }
            if profile.airPlay { AirPlayButton().frame(width: 44, height: 44) }
            if profile.favorite, let song = player.current {
                icon("Like", library.isLiked(song) ? "heart.fill" : "heart") { library.toggleLike(song) }
            }
            if profile.queue { icon("Queue", "list.bullet") { tool = .queue } }
            if profile.sleep { icon("Sleep Timer", "moon") { tool = .sleep } }
        }
        .glassEffect(in: Capsule())
    }

    private func icon(_ title: LocalizedStringKey, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            scheduleHide()
            action()
        } label: {
            Image(systemName: symbol).font(.body.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }
}

@MainActor @Observable private final class ImmersiveVisualFrame {
    var frame: ImmersiveAudioReading?
    var source = UUID()
    var unavailable = false
}

private struct ImmersiveVizLayer: View {
    let model: ImmersiveVisualFrame
    let profile: ImmersiveProfile
    let limit: Int
    let active: Bool
    let mayRender: Bool
    let fps: Int
    let albumColor: Color
    let diagnostics: ImmersiveVisualDiagnostics

    var body: some View {
        ImmersiveSpectrumView(frame: model.frame, source: model.source, profile: profile, bandLimit: limit, active: active,
                              waiting: model.unavailable, mayRender: mayRender, fps: fps, albumColor: albumColor, diagnostics: diagnostics)
    }
}

private struct ImmersivePassiveProgress: View {
    @Environment(Player.self) private var player
    @Environment(\.scenePhase) private var scene

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.25, paused: scene != .active || !player.wantsToPlay)) { clock in
            GeometryReader { geometry in
                let fraction = min(1, max(0, player.position(at: clock.date) / max(1, player.duration)))
                Capsule().fill(.white.opacity(0.22))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.62)).frame(width: fraction * geometry.size.width)
                    }
            }
        }
        .frame(height: 2)
        .padding(.horizontal, 15)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
