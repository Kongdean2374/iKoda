import SwiftUI
import ChaiMusicCore

enum ImmersiveLayout: String, CaseIterable, Identifiable, Codable {
    case theater, album, spectrum, minimal
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .theater: "Lyrics Theater"
        case .album: "Album Showcase"
        case .spectrum: "Audio Visualization"
        case .minimal: "Minimal Lyrics"
        }
    }
}

enum ImmersivePlacement: String, CaseIterable, Identifiable, Codable {
    case top, bottom, left, right, background, aroundCover
    var id: Self { self }
    var opposite: Self {
        switch self {
        case .top: .bottom
        case .bottom: .top
        case .left: .right
        case .right: .left
        case .background, .aroundCover: self
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .top: "Top"
        case .bottom: "Bottom"
        case .left: "Left"
        case .right: "Right"
        case .background: "Background"
        case .aroundCover: "Around the Cover"
        }
    }
}
enum ImmersiveAlignment: String, CaseIterable, Identifiable, Codable {
    case leading, center, trailing
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .leading: "Left"
        case .center: "Center"
        case .trailing: "Right"
        }
    }
    var horizontal: HorizontalAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
    var text: TextAlignment {
        switch self {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

enum ImmersiveBackground: String, CaseIterable, Identifiable, Codable {
    case black, artwork, palette, gradient, color, motion
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .black: "Pure Black"
        case .artwork: "Blurred Artwork"
        case .palette: "Album Colors"
        case .gradient: "Static Gradient"
        case .color: "Custom Color"
        case .motion: "Soft Motion"
        }
    }
}

enum ImmersiveSpectrumLayout: String, CaseIterable, Identifiable, Codable {
    case separate, backdrop, full, custom
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .separate: "Lyrics Above Spectrum"
        case .backdrop: "Spectrum Behind Lyrics"
        case .full: "Full-Screen Spectrum"
        case .custom: "Custom Placement"
        }
    }
}

enum ImmersiveCover: String, CaseIterable, Identifiable, Codable {
    case square, record, glass
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .square: "Square Cover"
        case .record: "Vinyl Record"
        case .glass: "Glass Frame"
        }
    }
}

enum ImmersiveSpectrum: String, CaseIterable, Identifiable, Codable {
    case bars, mirrored, waveform, ring, flow, led
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .bars: "Vertical Spectrum"
        case .mirrored: "Symmetric Spectrum"
        case .waveform: "PCM Oscilloscope"
        case .flow: "Rolling Amplitude"
        case .led: "Segmented LED"
        case .ring: "Circular Spectrum"
        }
    }
}

extension ImmersiveLyricsInteraction {
    var title: LocalizedStringKey {
        switch self {
        case .disabled: "Show Controls Only"
        case .hold: "Hold to Seek"
        case .doubleTap: "Double Tap to Seek"
        case .singleTap: "Single Tap to Seek"
        }
    }
}

enum ImmersiveScopeChannel: Int, CaseIterable, Identifiable, Codable {
    case mono, left, right, stereo
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .mono: "Mono"
        case .left: "Left"
        case .right: "Right"
        case .stereo: "Stereo"
        }
    }
}

enum ImmersiveRhythm: String, CaseIterable, Identifiable, Codable {
    case natural, balanced, punchy, highDynamic
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .natural: "Natural"
        case .balanced: "Balanced"
        case .punchy: "Punchy"
        case .highDynamic: "High Dynamic Range"
        }
    }
    var onset: Double {
        switch self {
        case .natural: 0
        case .balanced: 0.30
        case .punchy: 0.70
        case .highDynamic: 0.20
        }
    }
}

struct ImmersiveVisualizationOptions: Codable, Equatable {
    var dynamicRange = 62.0
    var automaticGain = true
    var rhythm = ImmersiveRhythm.balanced
    var glow = 0.20
    var corner = 0.45
    var peakHold = 0.10
    var peakRelease = 0.24
    var peakOpacity = 0.85
    var peakColor = ImmersiveColor(red: 1, green: 1, blue: 1)
    var ledSegments = 16
    var ledGap = 0.75
    var classicLED = false
    var scopePoints = 0
    var scopeWindow = 35
    var scopeChannel = ImmersiveScopeChannel.mono
    var scopeTrigger = true
    var historySeconds = 1.0
    var reverseHistory = false
    var historyUsesPeak = false
    var historyBars = false
    var historySymmetric = true
    var historyLayers = true
    var centerLine = false
    var symmetry = 0.5

    mutating func normalize() {
        func bounded(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        dynamicRange = bounded(dynamicRange, 40...90, 62)
        glow = bounded(glow, 0...0.7, 0.20)
        corner = bounded(corner, 0...1, 0.45)
        peakHold = bounded(peakHold, 0...0.30, 0.10)
        peakRelease = bounded(peakRelease, 0.04...0.65, 0.24)
        peakOpacity = bounded(peakOpacity, 0.15...1, 0.85)
        ledSegments = min(28, max(6, ledSegments))
        ledGap = bounded(ledGap, 0...3, 0.75)
        if ![0, 512, 1024, 2048].contains(scopePoints) { scopePoints = 0 }
        scopeWindow = min(100, max(10, scopeWindow))
        if ![0.5, 1, 2, 3].contains(historySeconds) { historySeconds = 1 }
        symmetry = bounded(symmetry, 0.30...0.70, 0.50)
    }
}

enum ImmersiveSpectrumTint: String, CaseIterable, Identifiable, Codable {
    case fixed, album, gradient, height, highContrast
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .fixed: "Custom Color"
        case .album: "Album Colors"
        case .gradient: "Album Gradient"
        case .height: "Height Gradient"
        case .highContrast: "High Contrast"
        }
    }
}

enum ImmersivePerformance: String, CaseIterable, Identifiable, Codable {
    case efficient, balanced, detailed
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .efficient: "Power Saving"
        case .balanced: "Balanced"
        case .detailed: "High Quality"
        }
    }
}

struct ImmersiveColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var color: Color {
        Color(red: min(1, max(0, red)), green: min(1, max(0, green)), blue: min(1, max(0, blue)))
    }
    var bindingColor: Color {
        get { color }
        set {
            var r: CGFloat = 0; var g: CGFloat = 0; var b: CGFloat = 0; var a: CGFloat = 0
            if UIColor(newValue).getRed(&r, green: &g, blue: &b, alpha: &a) {
                self = .init(red: Double(r), green: Double(g), blue: Double(b))
            }
        }
    }
}

enum ImmersiveChineseDisplay: String, CaseIterable, Identifiable, Codable {
    case original, traditional, bilingual
    var id: Self { self }
    var title: LocalizedStringKey {
        switch self {
        case .original: "Original Chinese"
        case .traditional: "Prefer Traditional Chinese"
        case .bilingual: "Original and Translation"
        }
    }
}

struct ImmersiveProfile: Codable, Equatable {
    var originalSize = 50.0
    var translationSize = 22.0
    var lineSpacing = 14.0
    var translationSpacing = 8.0
    /// Zero is the full scrollable transcript.
    var visibleLines = 3
    var plainVisibleLines = 5
    var plainFade = true
    var plainSnap = true
    var plainBounce = true
    var alignment = ImmersiveAlignment.leading
    var words = true
    var fadeNeighbors = true
    var translation = true
    var autoFollow = true
    var manualScroll = true
    var lyricsInteraction = ImmersiveLyricsInteraction.disabled
    var artwork = true
    var coverStyle = ImmersiveCover.square
    var artworkSize = 185.0
    var artworkBeforeLyrics = false
    var lyricsFraction = 0.70
    var showsSong = true
    var spectrumEnabled = false
    var spectrum = ImmersiveSpectrum.bars
    var spectrumLayout = ImmersiveSpectrumLayout.custom
    var backdropOpacity = 0.32
    var passiveProgress = true
    var spectrumPlacement = ImmersivePlacement.bottom
    var lyricsPlacement = ImmersivePlacement.bottom
    var sensitivity = 0.65
    var amplitude = 0.80
    var smoothness = 0.45
    var bands = 0
    var gap = 1.0
    var visualWidth = 0.90
    var spectrumAlignment = ImmersiveAlignment.center
    var reverseBands = false
    var bilateralBands = false
    var ringRadius = 0.58
    var spectrumOpacity = 0.85
    var spectrumTint = ImmersiveSpectrumTint.gradient
    var spectrumColor = ImmersiveColor(red: 0.55, green: 0.78, blue: 1)
    /// 0 delegates the refresh preference to the current screen and performance mode.
    var fps = 0
    var fitsLyrics = true
    var chineseDisplay = ImmersiveChineseDisplay.traditional
    var columnsWeight = 0.80
    var attack = 0.035
    var release = 0.16
    var showsPeaks = false
    var usesEnvelope = false
    private var visualizationOptions: [String: ImmersiveVisualizationOptions] = [:]
    var lineWeight = 2.0
    var ringAngle = 0.0
    var ringInward = false
    var background = ImmersiveBackground.palette
    var backgroundColor = ImmersiveColor(red: 0.13, green: 0.15, blue: 0.32)
    var lyricColor = ImmersiveColor(red: 1, green: 1, blue: 1)
    var backgroundBrightness = 0.65
    var backgroundBlur = 32.0
    var autoHide = 5
    var controlsOnTop = false
    var volume = false
    var airPlay = true
    var favorite = false
    var queue = false
    var skips = false
    var sleep = false

    var visualization: ImmersiveVisualizationOptions {
        get { visualizationOptions[spectrum.rawValue] ?? .init() }
        set { visualizationOptions[spectrum.rawValue] = newValue }
    }

    mutating func restoreRecommendedVisualization() {
        let preferred = Self()
        visualizationOptions[spectrum.rawValue] = nil
        bands = preferred.bands
        gap = preferred.gap
        columnsWeight = preferred.columnsWeight
        sensitivity = preferred.sensitivity
        attack = preferred.attack
        release = preferred.release
    }

    private enum CodingKeys: String, CodingKey {
        case originalSize, translationSize, lineSpacing, translationSpacing, visibleLines
        case plainVisibleLines, plainFade, plainSnap, plainBounce
        case alignment, words, fadeNeighbors, translation, autoFollow
        case manualScroll, lyricsInteraction, artwork, coverStyle, artworkSize
        case artworkBeforeLyrics, lyricsFraction, showsSong, spectrumEnabled, spectrum
        case spectrumLayout, backdropOpacity, passiveProgress
        case spectrumPlacement, lyricsPlacement, sensitivity, amplitude, smoothness
        case bands, gap, visualWidth, spectrumAlignment, reverseBands
        case bilateralBands, ringRadius, spectrumOpacity, spectrumTint, spectrumColor
        case fps, fitsLyrics, chineseDisplay, columnsWeight, attack
        case release, showsPeaks, usesEnvelope, visualizationOptions, lineWeight
        case ringAngle, ringInward, background, backgroundColor, lyricColor
        case backgroundBrightness, backgroundBlur, autoHide, controlsOnTop, volume
        case airPlay, favorite, queue, skips, sleep
    }

    init() {}

    init(from decoder: Decoder) throws {
        try self.init(from: decoder, defaults: Self())
    }

    fileprivate init(from decoder: Decoder, defaults: Self) throws {
        self = defaults
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? values.decode(T.self, forKey: key)) ?? fallback
        }
        originalSize = value(.originalSize, defaults.originalSize)
        translationSize = value(.translationSize, defaults.translationSize)
        lineSpacing = value(.lineSpacing, defaults.lineSpacing)
        translationSpacing = value(.translationSpacing, defaults.translationSpacing)
        visibleLines = value(.visibleLines, defaults.visibleLines)
        plainVisibleLines = value(.plainVisibleLines, defaults.plainVisibleLines)
        plainFade = value(.plainFade, defaults.plainFade)
        plainSnap = value(.plainSnap, defaults.plainSnap)
        plainBounce = value(.plainBounce, defaults.plainBounce)
        alignment = value(.alignment, defaults.alignment)
        words = value(.words, defaults.words)
        fadeNeighbors = value(.fadeNeighbors, defaults.fadeNeighbors)
        translation = value(.translation, defaults.translation)
        autoFollow = value(.autoFollow, defaults.autoFollow)
        manualScroll = value(.manualScroll, defaults.manualScroll)
        // The old Boolean default was true and did not encode explicit intent.
        lyricsInteraction = value(.lyricsInteraction, .disabled)
        artwork = value(.artwork, defaults.artwork)
        coverStyle = value(.coverStyle, defaults.coverStyle)
        artworkSize = value(.artworkSize, defaults.artworkSize)
        artworkBeforeLyrics = value(.artworkBeforeLyrics, defaults.artworkBeforeLyrics)
        lyricsFraction = value(.lyricsFraction, defaults.lyricsFraction)
        showsSong = value(.showsSong, defaults.showsSong)
        spectrumEnabled = value(.spectrumEnabled, defaults.spectrumEnabled)
        spectrum = value(.spectrum, defaults.spectrum)
        spectrumLayout = value(.spectrumLayout, .custom)
        backdropOpacity = value(.backdropOpacity, defaults.backdropOpacity)
        passiveProgress = value(.passiveProgress, defaults.passiveProgress)
        spectrumPlacement = value(.spectrumPlacement, defaults.spectrumPlacement)
        lyricsPlacement = value(.lyricsPlacement, defaults.lyricsPlacement)
        sensitivity = value(.sensitivity, defaults.sensitivity)
        amplitude = value(.amplitude, defaults.amplitude)
        smoothness = value(.smoothness, defaults.smoothness)
        bands = value(.bands, defaults.bands)
        gap = value(.gap, defaults.gap)
        visualWidth = value(.visualWidth, defaults.visualWidth)
        spectrumAlignment = value(.spectrumAlignment, defaults.spectrumAlignment)
        reverseBands = value(.reverseBands, defaults.reverseBands)
        bilateralBands = value(.bilateralBands, defaults.bilateralBands)
        ringRadius = value(.ringRadius, defaults.ringRadius)
        spectrumOpacity = value(.spectrumOpacity, defaults.spectrumOpacity)
        spectrumTint = value(.spectrumTint, defaults.spectrumTint)
        spectrumColor = value(.spectrumColor, defaults.spectrumColor)
        fps = value(.fps, defaults.fps)
        fitsLyrics = value(.fitsLyrics, defaults.fitsLyrics)
        chineseDisplay = value(.chineseDisplay, defaults.chineseDisplay)
        columnsWeight = value(.columnsWeight, defaults.columnsWeight)
        attack = value(.attack, defaults.attack)
        release = value(.release, defaults.release)
        showsPeaks = value(.showsPeaks, defaults.showsPeaks)
        usesEnvelope = value(.usesEnvelope, defaults.usesEnvelope)
        visualizationOptions = value(.visualizationOptions, defaults.visualizationOptions)
        lineWeight = value(.lineWeight, defaults.lineWeight)
        ringAngle = value(.ringAngle, defaults.ringAngle)
        ringInward = value(.ringInward, defaults.ringInward)
        background = value(.background, defaults.background)
        backgroundColor = value(.backgroundColor, defaults.backgroundColor)
        lyricColor = value(.lyricColor, defaults.lyricColor)
        backgroundBrightness = value(.backgroundBrightness, defaults.backgroundBrightness)
        backgroundBlur = value(.backgroundBlur, defaults.backgroundBlur)
        autoHide = value(.autoHide, defaults.autoHide)
        controlsOnTop = value(.controlsOnTop, defaults.controlsOnTop)
        volume = value(.volume, defaults.volume)
        airPlay = value(.airPlay, defaults.airPlay)
        favorite = value(.favorite, defaults.favorite)
        queue = value(.queue, defaults.queue)
        skips = value(.skips, defaults.skips)
        sleep = value(.sleep, defaults.sleep)
        normalize()
    }

    static func initial(for layout: ImmersiveLayout) -> Self {
        var profile = Self()
        switch layout {
        case .theater: break
        case .album:
            profile.artworkBeforeLyrics = true
            profile.artworkSize = 260
            profile.lyricsFraction = 0.50
            profile.originalSize = 37
        case .spectrum:
            profile.spectrumEnabled = true
            profile.spectrumLayout = .separate
            profile.spectrumPlacement = .top
            profile.artwork = false
            profile.visibleLines = 1
            profile.originalSize = 30
            profile.alignment = .center
        case .minimal:
            profile.artwork = false
            profile.originalSize = 56
            profile.alignment = .center
            profile.background = .black
        }
        return profile
    }

    mutating func normalize() {
        for style in visualizationOptions.keys { visualizationOptions[style]?.normalize() }
        func safe(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : fallback
        }
        originalSize = safe(originalSize, 20...80, 50)
        translationSize = safe(translationSize, 14...40, 22)
        lineSpacing = safe(lineSpacing, 0...32, 14)
        translationSpacing = safe(translationSpacing, 0...20, 8)
        artworkSize = safe(artworkSize, 64...360, 185)
        lyricsFraction = safe(lyricsFraction, 0.35...0.8, 0.70)
        sensitivity = safe(sensitivity, 0.1...1, 0.65)
        amplitude = safe(amplitude, 0.1...1, 0.8)
        smoothness = safe(smoothness, 0...0.9, 0.45)
        gap = safe(gap, 0...10, 3)
        visualWidth = safe(visualWidth, 0.3...1, 0.9)
        ringRadius = safe(ringRadius, 0.25...0.8, 0.58)
        spectrumOpacity = safe(spectrumOpacity, 0.1...1, 0.85)
        backgroundBrightness = safe(backgroundBrightness, 0.1...1, 0.65)
        backgroundBlur = safe(backgroundBlur, 4...65, 32)
        if ![0, 1, 2, 3, 5].contains(visibleLines) { visibleLines = 3 }
        if ![3, 5, 7].contains(plainVisibleLines) { plainVisibleLines = 5 }
        backdropOpacity = safe(backdropOpacity, 0.10...0.50, 0.32)
        if bands != 0 && !AudioVisualizationDisplay.densities.contains(bands) { bands = 0 }
        if ![0, 30, 60, 80, 120].contains(fps) { fps = 0 }
        columnsWeight = safe(columnsWeight, 0.2...1, 0.8)
        attack = safe(attack, 0.005...0.15, 0.035)
        release = safe(release, 0.03...0.50, 0.16)
        lineWeight = safe(lineWeight, 1...5, 2)
        ringAngle = safe(ringAngle, 0...360, 0)
        if ![0, 3, 5, 10].contains(autoHide) { autoHide = 5 }
        if spectrumPlacement == .aroundCover && (!artwork || spectrum != .ring) { spectrumPlacement = .bottom }
    }
}

struct ImmersivePreferences: Codable, Equatable {
    var last = ImmersiveLayout.theater
    var automaticLandscape = false
    var keepScreenAwake = true
    var customBrightness = false
    var brightness = 0.5
    var performance = ImmersivePerformance.balanced
    private var profiles: [String: ImmersiveProfile] = [:]
    // Version 1 did not store a schema or per-field defaults.
    private var schemaVersion = 4

    private enum CodingKeys: String, CodingKey {
        case last, automaticLandscape, keepScreenAwake, customBrightness, brightness, performance, profiles, schemaVersion
    }

    private enum ProfileKey: String, CodingKey { case theater, album, spectrum, minimal }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        last = (try? container.decode(ImmersiveLayout.self, forKey: .last)) ?? .theater
        automaticLandscape = (try? container.decode(Bool.self, forKey: .automaticLandscape)) ?? false
        keepScreenAwake = (try? container.decode(Bool.self, forKey: .keepScreenAwake)) ?? true
        customBrightness = (try? container.decode(Bool.self, forKey: .customBrightness)) ?? false
        brightness = (try? container.decode(Double.self, forKey: .brightness)) ?? 0.5
        performance = (try? container.decode(ImmersivePerformance.self, forKey: .performance)) ?? .balanced
        if let saved = try? container.nestedContainer(keyedBy: ProfileKey.self, forKey: .profiles) {
            for layout in ImmersiveLayout.allCases {
                if let key = ProfileKey(rawValue: layout.rawValue),
                   saved.contains(key),
                   let decoder = try? saved.superDecoder(forKey: key),
                   let profile = try? ImmersiveProfile(from: decoder, defaults: .initial(for: layout)) {
                    self[layout] = profile
                }
            }
        }
    }

    subscript(_ layout: ImmersiveLayout) -> ImmersiveProfile {
        get { profiles[layout.rawValue] ?? .initial(for: layout) }
        set {
            var normalized = newValue
            normalized.normalize()
            profiles[layout.rawValue] = normalized
        }
    }

    mutating func resetCurrent() { profiles[last.rawValue] = nil }

    static func restore(_ data: Data?) -> Self {
        guard let data, var preferences = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if !preferences.brightness.isFinite { preferences.brightness = 0.5 }
        preferences.brightness = min(1, max(0.1, preferences.brightness))
        return preferences
    }
}
