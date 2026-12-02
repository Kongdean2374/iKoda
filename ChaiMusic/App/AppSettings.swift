import ChaiMusicCore
import SwiftUI

/// The listener's preferences, each saved the moment it changes.
@MainActor
@Observable
final class AppSettings {
    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark

        var id: Self { self }
        var title: String {
            switch self {
            case .system: String(localized: "Automatic")
            case .light: String(localized: "Light")
            case .dark: String(localized: "Dark")
            }
        }
        var colorScheme: ColorScheme? {
            switch self {
            case .system: nil
            case .light: .light
            case .dark: .dark
            }
        }
    }

    enum LyricsSize: String, CaseIterable, Identifiable {
        case small, standard, large

        var id: Self { self }
        var title: String {
            switch self {
            case .small: String(localized: "Small")
            case .standard: String(localized: "Default")
            case .large: String(localized: "Large")
            }
        }
        /// Point size of a sung line; backing vocals are drawn at 70% of it.
        var fontSize: CGFloat {
            switch self {
            case .small: 25
            case .standard: 30
            case .large: 35
            }
        }
    }

    /// The most the songs kept from listening may take; downloads don't count.
    enum CacheLimit: Int64, CaseIterable, Identifiable {
        case small = 500_000_000
        case standard = 1_000_000_000
        case large = 2_000_000_000
        case huge = 5_000_000_000

        var id: Self { self }
        var title: String { rawValue.formatted(.byteCount(style: .file)) }
    }

    /// How far the skip buttons jump. Each has an SF Symbol drawing its number.
    enum SkipInterval: Int, CaseIterable, Identifiable {
        case five = 5, ten = 10, fifteen = 15, thirty = 30

        var id: Self { self }
        var seconds: TimeInterval { TimeInterval(rawValue) }
        var title: String { String(localized: "\(rawValue) Seconds") }
        var backSymbol: String { "gobackward.\(rawValue)" }
        var forwardSymbol: String { "goforward.\(rawValue)" }
    }

    /// Songs or videos: which the app is showing. Each has its own tabs (iPhone) and sidebar (Mac).
    enum Mode: String, CaseIterable, Identifiable {
        case music, video
        var id: Self { self }
        var title: String { self == .music ? String(localized: "Music") : String(localized: "Video") }
        var systemImage: String { self == .music ? "music.note" : "play.rectangle.fill" }
    }

    /// Album covers that move in Now Playing and on the Lock Screen, as Music's Animated Art.
    enum AnimatedArt: String, CaseIterable, Identifiable {
        case on, wifiOnly, off

        var id: Self { self }
        var title: String {
            switch self {
            case .on: String(localized: "On")
            case .wifiOnly: String(localized: "Wi\u{2011}Fi Only")
            case .off: String(localized: "Off")
            }
        }
        /// Loops already kept play whatever the network; this is only about fetching new ones.
        var allowsCellular: Bool { self == .on }
    }

    /// What shows under each line of lyrics in another language or script, as Music's
    /// Translation and Pronunciation.
    enum LyricsExtra: String, CaseIterable, Identifiable {
        case off, translation, pronunciation

        var id: Self { self }
        var title: String {
            switch self {
            case .off: String(localized: "Off")
            case .translation: String(localized: "Translation")
            case .pronunciation: String(localized: "Pronunciation")
            }
        }
        var systemImage: String {
            switch self {
            case .off: "text.bubble"
            case .translation: "translate"
            case .pronunciation: "character.phonetic"
            }
        }
    }

    private let defaults = UserDefaults.standard

    /// Automatic translation stays on-device; imports override matching lines when enabled.
    var automaticLyricsTranslation: Bool { didSet { defaults.set(automaticLyricsTranslation, forKey: "chaimusic.lyrics.automatic.enabled") } }
    /// Imported translations are opt-in; the original lyric presentation stays the default.
    var importedLyricsEnabled: Bool { didSet { defaults.set(importedLyricsEnabled, forKey: "chaimusic.lyrics.imported.enabled") } }
    var prefetchTranslations = true {
        didSet { defaults.set(prefetchTranslations, forKey: "chaimusic.lyrics.translation.prefetch") }
    }
    var lyricsCacheMegabytes = 50 {
        didSet { defaults.set(lyricsCacheMegabytes, forKey: "chaimusic.lyrics.cacheMegabytes") }
    }
    var compactBilingualPlayer = true {
        didSet { defaults.set(compactBilingualPlayer, forKey: "chaimusic.lyrics.compactBilingualPlayer") }
    }
    var lyricsPrefetchLimit = 5 {
        didSet { defaults.set(lyricsPrefetchLimit, forKey: "chaimusic.lyrics.prefetchLimit") }
    }
    var lyricsDisplayMode: LyricsDisplayMode { didSet { defaults.set(lyricsDisplayMode.rawValue, forKey: "chaimusic.lyrics.imported.mode") } }
    /// The player offers a single switch. Retain the old persisted mode key for compatibility,
    /// but new presentation always keeps the original sentence above its translation.
    var showsLyricsTranslation: Bool {
        get { lyricsDisplayMode != .original }
        set {
            lyricsDisplayMode = newValue ? .bilingual : .original
            if newValue, !automaticLyricsTranslation, !importedLyricsEnabled { automaticLyricsTranslation = true }
        }
    }
    var translationFontSize: Double { didSet { defaults.set(translationFontSize, forKey: "chaimusic.lyrics.imported.fontSize") } }
    var translationOpacity: Double { didSet { defaults.set(translationOpacity, forKey: "chaimusic.lyrics.imported.opacity") } }
    var translationSpacing: Double { didSet { defaults.set(translationSpacing, forKey: "chaimusic.lyrics.imported.spacing") } }
    /// Invalidates only imported lyric display after a user import/removal; never playback.
    var lyricsTranslationRevision = 0

    var immersive: ImmersivePreferences {
        didSet {
            if let data = try? JSONEncoder().encode(immersive) { defaults.set(data, forKey: "chaimusic.immersive.v1") }
        }
    }
    var immersiveTranslationsVisible = false

    var brand: ChaiBrand { didSet { defaults.set(brand.rawValue, forKey: Keys.brand) } }
    var brandAccent: UInt32 { didSet { defaults.set(Int(brandAccent), forKey: Keys.brandAccent) } }
    var usesAlbumColours: Bool { didSet { defaults.set(usesAlbumColours, forKey: Keys.albumColours) } }

    func appearanceTint(for appearance: ColorScheme) -> Color {
        brand == .custom ? ChaiBrand.color(brandAccent) : brand.tint(for: appearance)
    }

    func playbackPalette(album: Palette) -> Palette {
        if usesAlbumColours { return album }
        let canvas = ChaiBrand.color(brand.canvas)
        let surface = ChaiBrand.color(brand.surface)
        return Palette(mesh: [surface, canvas, surface, canvas, surface, canvas, canvas, canvas, surface],
                       accent: ChaiBrand.color(brand == .custom ? brandAccent : brand.primary), isLight: false)
    }

    var theme: Theme { didSet { defaults.set(theme.rawValue, forKey: Keys.theme) } }
    /// The cover's colours drift behind Now Playing; off, they hold still.
    var animatesPlayerBackground: Bool { didSet { defaults.set(animatesPlayerBackground, forKey: Keys.animatedBackground) } }
    var animatedArt: AnimatedArt { didSet { defaults.set(animatedArt.rawValue, forKey: Keys.animatedArt) } }
    /// YouTube Music's charts as a row on Home: the one row there not built from the listener.
    var showsChartsOnHome: Bool { didSet { defaults.set(showsChartsOnHome, forKey: Keys.homeCharts) } }
    /// Every lyrics service, best first; the order decides which answer wins.
    var lyricsSourceOrder: [LyricsSource] { didSet { defaults.set(lyricsSourceOrder.map(\.rawValue), forKey: Keys.lyricsOrder) } }
    var disabledLyricsSources: Set<LyricsSource> { didSet { defaults.set(disabledLyricsSources.map(\.rawValue), forKey: Keys.lyricsDisabled) } }
    var customLyricsSources: [CustomLyricsSource] {
        didSet {
            if let data = try? JSONEncoder().encode(customLyricsSources) { defaults.set(data, forKey: "chaimusic.lyrics.customSources") }
        }
    }
    /// Words rise as they start and held notes swell.
    var lyricsMotion: Bool { didSet { defaults.set(lyricsMotion, forKey: Keys.lyricsMotion) } }
    var lyricsSize: LyricsSize { didSet { defaults.set(lyricsSize.rawValue, forKey: Keys.lyricsSize) } }
    var lyricsExtra: LyricsExtra { didSet { defaults.set(lyricsExtra.rawValue, forKey: Keys.lyricsExtra) } }
    var showsBackingVocals: Bool { didSet { defaults.set(showsBackingVocals, forKey: Keys.backingVocals) } }
    /// The second singer of a duet on the right; off, every line sits on the left.
    var duetSides: Bool { didSet { defaults.set(duetSides, forKey: Keys.duetSides) } }
    /// Off, nothing played is added to history, Quick picks or stats.
    var savesListeningHistory: Bool { didSet { defaults.set(savesListeningHistory, forKey: Keys.listeningHistory) } }
    var savesSearchHistory: Bool { didSet { defaults.set(savesSearchHistory, forKey: Keys.searchHistory) } }
    var cacheLimit: CacheLimit { didSet { defaults.set(cacheLimit.rawValue, forKey: Keys.cacheLimit) } }
    /// Buttons beside previous and next that jump back or ahead within the song.
    var showsSkipButtons: Bool { didSet { defaults.set(showsSkipButtons, forKey: Keys.skipButtons) } }
    var skipInterval: SkipInterval { didSet { defaults.set(skipInterval.rawValue, forKey: Keys.skipInterval) } }
    /// The playing song on the listener's Discord profile, through the Discord app on the Mac.
    var sharesOnDiscord: Bool { didSet { defaults.set(sharesOnDiscord, forKey: Keys.discordPresence) } }
    var mode: Mode { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    /// Video mode (YouTube itself) and the Music/Video switch that leads to it. Off until turned
    /// on in Settings or onboarding; turning it off goes back to music.
    var videoModeEnabled: Bool {
        didSet {
            defaults.set(videoModeEnabled, forKey: Keys.videoModeEnabled)
            if !videoModeEnabled, mode == .video { mode = .music }
        }
    }
    /// The tallest picture a video starts at, in lines (720, 1080…); 0 lets it follow the
    /// connection. 1080p unless chosen otherwise.
    var videoQuality: Int { didSet { defaults.set(videoQuality, forKey: Keys.videoQuality) } }
    /// Every quality Settings offers, tallest first; 0 is Auto. A video offering less plays its best.
    static let videoQualities = [0, 2160, 1440, 1080, 720, 480, 360, 240, 144]
    /// The Mac's watch page in theater mode: the video across the whole page on black, the
    /// details and Up Next under it; off, Up Next sits beside the video. Kept, as YouTube keeps it.
    var videoTheater: Bool { didSet { defaults.set(videoTheater, forKey: Keys.videoTheater) } }
    /// At a video's end, the next in Up Next starts after a short countdown.
    var autoplaysVideos: Bool { didSet { defaults.set(autoplaysVideos, forKey: Keys.videoAutoplay) } }
    /// Touching and holding a video plays it at 2× until the finger lifts.
    var holdsToSpeedUp: Bool { didSet { defaults.set(holdsToSpeedUp, forKey: Keys.videoHoldSpeed) } }
    /// In full screen on the iPhone, sliding up and down the left half sets the brightness.
    var swipesForBrightness: Bool { didSet { defaults.set(swipesForBrightness, forKey: Keys.videoBrightness) } }
    /// The welcome and taste setup have been offered on this device, finished or skipped.
    var hasSeenOnboarding: Bool { didSet { defaults.set(hasSeenOnboarding, forKey: Keys.onboarding) } }

    private enum Keys {
        static let brand = "chaimusic.brand.preset"
        static let brandAccent = "chaimusic.brand.accent"
        static let albumColours = "chaimusic.brand.albumColours"
        static let theme = "chaimusic.theme"
        static let animatedBackground = "chaimusic.player.animatedBackground"
        static let animatedArt = "chaimusic.player.animatedArt"
        static let homeCharts = "chaimusic.home.charts"
        static let lyricsOrder = "chaimusic.lyrics.order"
        static let lyricsDisabled = "chaimusic.lyrics.disabled"
        static let lyricsMotion = "chaimusic.lyrics.motion"
        static let lyricsSize = "chaimusic.lyrics.size"
        static let lyricsExtra = "chaimusic.lyrics.extra"
        static let backingVocals = "chaimusic.lyrics.backingVocals"
        static let duetSides = "chaimusic.lyrics.duetSides"
        static let listeningHistory = "chaimusic.history.listening"
        static let searchHistory = "chaimusic.history.search"
        static let cacheLimit = "chaimusic.cache.limit"
        static let skipButtons = "chaimusic.player.skipButtons"
        static let skipInterval = "chaimusic.player.skipInterval"
        static let discordPresence = "chaimusic.discord.presence"
        static let onboarding = "chaimusic.onboarding.seen"
        static let mode = "chaimusic.mode"
        static let videoModeEnabled = "chaimusic.video.enabled"
        static let videoQuality = "chaimusic.video.quality"
        static let videoAutoplay = "chaimusic.video.autoplay"
        static let videoTheater = "chaimusic.video.theater"
        static let videoHoldSpeed = "chaimusic.video.holdSpeed"
        static let videoBrightness = "chaimusic.video.brightnessSwipe"
    }

    init() {
        let d = UserDefaults.standard
        immersive = ImmersivePreferences.restore(d.data(forKey: "chaimusic.immersive.v1"))
        let previousNativeTranslation = d.string(forKey: Keys.lyricsExtra) == LyricsExtra.translation.rawValue
        let savedAutomatic = d.object(forKey: "chaimusic.lyrics.automatic.enabled") as? Bool
        automaticLyricsTranslation = savedAutomatic ?? true
        importedLyricsEnabled = d.bool(forKey: "chaimusic.lyrics.imported.enabled")
        var restoredLyricsMode = d.string(forKey: "chaimusic.lyrics.imported.mode").flatMap(LyricsDisplayMode.init(rawValue:)) ?? .original
        if savedAutomatic == nil, previousNativeTranslation, restoredLyricsMode == .original { restoredLyricsMode = .bilingual }
        if restoredLyricsMode == .translation { restoredLyricsMode = .bilingual }
        lyricsDisplayMode = restoredLyricsMode
        prefetchTranslations = d.object(forKey: "chaimusic.lyrics.translation.prefetch") as? Bool ?? true
        d.removeObject(forKey: "chaimusic.lyrics.translation.strategy")
        lyricsCacheMegabytes = (d.object(forKey: "chaimusic.lyrics.cacheMegabytes") as? Int).map { min(250, max(25, $0)) } ?? 50
        compactBilingualPlayer = d.object(forKey: "chaimusic.lyrics.compactBilingualPlayer") as? Bool ?? true
        lyricsPrefetchLimit = (d.object(forKey: "chaimusic.lyrics.prefetchLimit") as? Int).map { min(5, max(0, $0)) } ?? 5
        translationFontSize = min(32, max(12, d.object(forKey: "chaimusic.lyrics.imported.fontSize") as? Double ?? 18))
        translationOpacity = min(1, max(0.3, d.object(forKey: "chaimusic.lyrics.imported.opacity") as? Double ?? 0.75))
        translationSpacing = min(20, max(2, d.object(forKey: "chaimusic.lyrics.imported.spacing") as? Double ?? 6))
        brand = d.string(forKey: Keys.brand).flatMap(ChaiBrand.init(rawValue:)) ?? .midnight
        brandAccent = (d.object(forKey: Keys.brandAccent) as? Int)
            .flatMap { UInt32(exactly: $0) }.map { $0 & 0xFFFFFF } ?? ChaiBrand.midnight.primary
        usesAlbumColours = d.bool(forKey: Keys.albumColours)
        theme = d.string(forKey: Keys.theme).flatMap(Theme.init(rawValue:)) ?? .system
        animatesPlayerBackground = d.object(forKey: Keys.animatedBackground) as? Bool ?? true
        // Wi-Fi only to begin with: a new album's loop is a few megabytes, about a song's worth.
        animatedArt = d.string(forKey: Keys.animatedArt).flatMap(AnimatedArt.init(rawValue:)) ?? .wifiOnly
        showsChartsOnHome = d.object(forKey: Keys.homeCharts) as? Bool ?? true
        // Services added in a later version join at the end of a saved order.
        let saved = (d.stringArray(forKey: Keys.lyricsOrder) ?? []).compactMap(LyricsSource.init(rawValue:))
        lyricsSourceOrder = saved + LyricsSource.allCases.filter { !saved.contains($0) }
        disabledLyricsSources = Set((d.stringArray(forKey: Keys.lyricsDisabled) ?? []).compactMap(LyricsSource.init(rawValue:)))
        customLyricsSources = d.data(forKey: "chaimusic.lyrics.customSources")
            .flatMap { try? JSONDecoder().decode([CustomLyricsSource].self, from: $0) }
            .map { sources in
                var seen = Set<UUID>()
                return Array(sources.compactMap { try? $0.validated() }
                    .filter { seen.insert($0.id).inserted }.prefix(CustomLyricsSource.maximumCount))
            } ?? []
        lyricsMotion = d.object(forKey: Keys.lyricsMotion) as? Bool ?? true
        lyricsSize = d.string(forKey: Keys.lyricsSize).flatMap(LyricsSize.init(rawValue:)) ?? .standard
        let previousExtra = d.string(forKey: Keys.lyricsExtra).flatMap(LyricsExtra.init(rawValue:)) ?? .off
        lyricsExtra = previousExtra == .translation ? .off : previousExtra
        showsBackingVocals = d.object(forKey: Keys.backingVocals) as? Bool ?? true
        duetSides = d.object(forKey: Keys.duetSides) as? Bool ?? true
        savesListeningHistory = d.object(forKey: Keys.listeningHistory) as? Bool ?? true
        savesSearchHistory = d.object(forKey: Keys.searchHistory) as? Bool ?? true
        cacheLimit = (d.object(forKey: Keys.cacheLimit) as? Int64).flatMap(CacheLimit.init(rawValue:)) ?? .standard
        showsSkipButtons = d.object(forKey: Keys.skipButtons) as? Bool ?? true
        skipInterval = (d.object(forKey: Keys.skipInterval) as? Int).flatMap(SkipInterval.init(rawValue:)) ?? .ten
        sharesOnDiscord = d.object(forKey: Keys.discordPresence) as? Bool ?? false
        hasSeenOnboarding = d.bool(forKey: Keys.onboarding)
        let savedMode = d.string(forKey: Keys.mode).flatMap(Mode.init(rawValue:)) ?? .music
        mode = savedMode
        // Someone already in video mode keeps it.
        videoModeEnabled = d.object(forKey: Keys.videoModeEnabled) as? Bool ?? (savedMode == .video)
        videoQuality = d.object(forKey: Keys.videoQuality) as? Int ?? 1080
        autoplaysVideos = d.object(forKey: Keys.videoAutoplay) as? Bool ?? true
        videoTheater = d.bool(forKey: Keys.videoTheater)
        holdsToSpeedUp = d.object(forKey: Keys.videoHoldSpeed) as? Bool ?? true
        swipesForBrightness = d.object(forKey: Keys.videoBrightness) as? Bool ?? true
        if enabledLyricsSourceCount == 0, let fallback = lyricsSourceOrder.first { disabledLyricsSources.remove(fallback) }
        // Complete the one-time migration explicitly: property observers do not run
        // during initialization. Otherwise the old native-translation preference could
        // turn translation back on after the listener switches it off and relaunches.
        if savedAutomatic == nil { d.set(automaticLyricsTranslation, forKey: "chaimusic.lyrics.automatic.enabled") }
        d.set(restoredLyricsMode.rawValue, forKey: "chaimusic.lyrics.imported.mode")
        if previousExtra == .translation { d.set(LyricsExtra.off.rawValue, forKey: Keys.lyricsExtra) }
    }

    /// The services to ask, best first.
    var lyricsSources: [LyricsSource] { lyricsSourceOrder.filter { !disabledLyricsSources.contains($0) } }
    var enabledLyricsSourceCount: Int { lyricsSources.count + customLyricsSources.filter(\.isEnabled).count }

    func isEnabled(_ source: LyricsSource) -> Bool { !disabledLyricsSources.contains(source) }

    /// The last enabled service cannot be turned off; lyrics need somewhere to come from.
    func setEnabled(_ source: LyricsSource, _ on: Bool) {
        if on {
            disabledLyricsSources.remove(source)
        } else if enabledLyricsSourceCount > 1 {
            disabledLyricsSources.insert(source)
        }
    }
}
