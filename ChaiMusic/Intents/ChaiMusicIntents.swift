import AppIntents
import CoreSpotlight
import ChaiMusicCore

// Siri, Shortcuts, Spotlight and the Action button, on the iPhone and the Mac.
//
// These are the App Intents every Siri understands, through the App Shortcuts at the
// bottom ("Play Starboy in ChaiMusic"). On iOS 27, `SiriSchemas.swift` adds the audio schemas
// the new Siri matches without set phrases. Both run inside the app; an audio intent
// starts it in the background when it isn't running.

// MARK: - Entities

/// A song the listener has: liked, played, in a playlist of theirs, or just found by a search.
struct SongEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Song", numericFormat: "\(placeholder: .int) songs")
    static let defaultQuery = SongEntityQuery()

    let id: String
    var title: String
    var artist: String
    var artworkURL: URL?

    init(_ song: Song) {
        id = song.id
        title = song.title
        artist = song.artistLine
        artworkURL = song.artwork?.url(pixels: 300)
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(artist)", image: artworkURL.map { .init(url: $0) },
                              synonyms: ["\(title) by \(artist)"])
    }

    var song: Song {
        Song(id: id, title: title, artistLine: artist, artwork: artworkURL.map { Artwork(url: $0) })
    }
}

struct SongEntityQuery: EntityStringQuery {
    @Dependency private var app: AppModel

    @MainActor
    func entities(for identifiers: [String]) async throws -> [SongEntity] {
        let known = IntentSongs.known(app)
        return identifiers.compactMap { id in known[id].map(SongEntity.init) }
    }

    /// The library first; anything else from YouTube Music, remembered so Siri can come back for it.
    @MainActor
    func entities(matching string: String) async throws -> [SongEntity] {
        let mine = IntentSongs.library(app).filter { $0.matches(string) }
        if !mine.isEmpty { return mine.prefix(10).map(SongEntity.init) }
        let found = try await app.music.search(string, filter: .songs).songs
        IntentSongs.remember(found)
        return found.prefix(10).map(SongEntity.init)
    }

    @MainActor
    func suggestedEntities() async throws -> [SongEntity] {
        IntentSongs.library(app).prefix(50).map(SongEntity.init)
    }
}

/// Cloud IDs are the normal identity. UUID strings only resolve existing legacy
/// shortcuts; legacy playlists are never suggested or indexed as new destinations.
struct PlaylistEntity: AppEntity, IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Playlist", numericFormat: "\(placeholder: .int) playlists")
    static let defaultQuery = PlaylistEntityQuery()

    let id: String
    var name: String
    var count: Int?

    init(_ playlist: UserPlaylist) {
        id = playlist.id.uuidString
        name = playlist.name
        count = playlist.songs.count
    }

    init(_ playlist: PlaylistSummary, count: Int? = nil) {
        id = playlist.id
        name = playlist.title
        self.count = count
    }

    var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource? = count.map { "\($0) songs" }
        return DisplayRepresentation(title: "\(name)", subtitle: subtitle, image: .init(systemName: "music.note.list"),
                                     synonyms: ["\(name) playlist"])
    }
}

struct PlaylistEntityQuery: EntityStringQuery {
    @Dependency private var app: AppModel

    @MainActor
    func entities(for identifiers: [String]) async throws -> [PlaylistEntity] {
        // Older Shortcuts stored the UUID as their entity identifier. Keep that
        // identity resolvable without putting legacy data back in suggestions.
        if identifiers.allSatisfy({ UUID(uuidString: $0) != nil }) {
            return identifiers.compactMap { UUID(uuidString: $0).flatMap(app.library.userPlaylist).map(PlaylistEntity.init) }
        }
        let profileID = app.roster.activeID
        let scope = app.cloudPlaylists.captureScope()
        let catalog = try await IntentPlaylists.catalog(app)
        var result: [PlaylistEntity] = []
        for id in identifiers {
            try IntentPlaylists.validateProfile(profileID, app: app)
            if let uuid = UUID(uuidString: id) {
                if let legacy = app.library.userPlaylist(uuid) { result.append(PlaylistEntity(legacy)) }
            } else if let playlist = catalog.first(where: { $0.id == id }) {
                result.append(PlaylistEntity(playlist, count: app.cloudPlaylists.snapshots[id]?.rows.count))
            } else if app.cloudPlaylists.hasSession {
                let snapshot = try await app.cloudPlaylists.loadSnapshot(id: id, expectedScope: scope)
                try IntentPlaylists.validateProfile(profileID, app: app)
                result.append(PlaylistEntity(snapshot.playlist, count: snapshot.rows.count))
            }
        }
        return result
    }

    @MainActor
    func entities(matching string: String) async throws -> [PlaylistEntity] {
        try await IntentPlaylists.catalog(app).filter { $0.title.localizedStandardContains(string) }
            .map { PlaylistEntity($0, count: app.cloudPlaylists.snapshots[$0.id]?.rows.count) }
    }

    @MainActor
    func suggestedEntities() async throws -> [PlaylistEntity] {
        try await IntentPlaylists.catalog(app).map { PlaylistEntity($0, count: app.cloudPlaylists.snapshots[$0.id]?.rows.count) }
    }
}

@MainActor
enum IntentPlaylists {
    static func catalog(_ app: AppModel) async throws -> [PlaylistSummary] {
        let profileID = app.roster.activeID
        guard let scope = app.cloudPlaylists.captureScope() else { return [] }
        await app.cloudPlaylists.refresh(force: false, expectedScope: scope)
        try validateProfile(profileID, app: app)
        guard app.cloudPlaylists.captureScope() == scope else { throw CloudAccountAccessError.changed }
        return app.cloudPlaylists.catalog
    }

    static func validateProfile(_ profileID: UUID, app: AppModel) throws {
        try Task.checkCancellation()
        guard app.roster.activeID == profileID else { throw CloudAccountAccessError.changed }
    }
}

/// Where intents look songs up: the library, and songs a recent search turned up.
@MainActor
enum IntentSongs {
    private static var found: [String: Song] = [:]

    /// Liked, then recently played, then the listener's playlists; each song once.
    static func library(_ app: AppModel) -> [Song] {
        var seen = Set<String>()
        let all = app.library.liked + app.library.recent + app.library.userPlaylists.flatMap(\.songs)
        return all.filter { seen.insert($0.id).inserted }
    }

    static func known(_ app: AppModel) -> [String: Song] {
        var songs = found
        for song in library(app) { songs[song.id] = song }
        return songs
    }

    static func remember(_ songs: [Song]) {
        for song in songs.prefix(20) { found[song.id] = song }
    }
}

private extension Song {
    func matches(_ text: String) -> Bool {
        title.localizedStandardContains(text) || artistLine.localizedStandardContains(text)
            || "\(title) \(artistLine)".localizedStandardContains(text)
    }
}

// MARK: - Playing

enum PlaylistIntentError: Error, LocalizedError, CustomLocalizedStringResourceConvertible {
    case preparationFailed
    case legacyRequiresMigration

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .preparationFailed: "ChaiMusic couldn't prepare the complete playlist. Open ChaiMusic to retry."
        case .legacyRequiresMigration: "Open ChaiMusic and copy this legacy playlist to YouTube Music before adding songs."
        }
    }

    var errorDescription: String? { String(localized: localizedStringResource) }
}

/// Siri must wait for the complete collection before announcing that playback started.
/// Cancelling an intent also cancels its own metadata request, never a newer selection.
@MainActor
enum IntentPlaylistPlayback {
    static func start(id: String, app: AppModel, shuffled: Bool = false, repeatMode: RepeatMode? = nil) async throws {
        try Task.checkCancellation()
        let request = app.player.playPlaylist(id: id, shuffled: shuffled, repeatMode: repeatMode)
        try await finish(request, app: app)
    }

    static func enqueue(id: String, app: AppModel, playNext: Bool) async throws {
        try Task.checkCancellation()
        let request = app.player.enqueuePlaylist(id: id, playNext: playNext)
        try await finish(request, app: app)
    }

    private static func finish(_ request: Task<Bool, Never>, app: AppModel) async throws {
        let started = await withTaskCancellationHandler {
            await request.value
        } onCancel: {
            request.cancel()
        }
        try Task.checkCancellation()
        guard !request.isCancelled else { throw CancellationError() }
        guard started else {
            // A newer playback action superseded this request; do not announce its result.
            guard app.player.playlistLoadingError != nil else { throw CancellationError() }
            throw PlaylistIntentError.preparationFailed
        }
    }
}

struct PlaySongIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Song"
    static let description = IntentDescription("Plays a song, followed by songs like it.", categoryName: "Playback")

    @Parameter(title: "Song", requestValueDialog: "Which song?")
    var song: SongEntity

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$song)") }

    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult {
        let chosen = IntentSongs.known(app)[song.id] ?? song.song
        app.player.startRadio(from: chosen)
        return .result()
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Playlist"
    static let description = IntentDescription("Plays a playlist from your YouTube Music library.", categoryName: "Playback")

    @Parameter(title: "Playlist", requestValueDialog: "Which playlist?")
    var playlist: PlaylistEntity

    @Parameter(title: "Shuffle", default: false)
    var shuffle: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Play \(\.$playlist)") { \.$shuffle }
    }

    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        if let uuid = UUID(uuidString: playlist.id) {
            guard let saved = app.library.userPlaylist(uuid), !saved.songs.isEmpty else {
                return .result(dialog: "That playlist is empty.")
            }
            app.player.play(saved.songs, startAt: shuffle ? Int.random(in: 0..<saved.songs.count) : 0, shuffled: shuffle)
            return .result(dialog: "Playing \(saved.name).")
        }
        try await IntentPlaylistPlayback.start(id: playlist.id, app: app, shuffled: shuffle)
        return .result(dialog: "Playing \(playlist.name).")
    }
}

/// "Play something" for any words: the best match on YouTube Music, as Search would show it.
struct SearchAndPlayIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Search and Play"
    static let description = IntentDescription("Finds a song, album, artist or playlist on YouTube Music and plays it.",
                                               categoryName: "Playback", searchKeywords: ["play", "music", "search", "listen"])

    @Parameter(title: "What to Play", requestValueDialog: "What would you like to hear?")
    var query: String

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$query)") }

    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let results = try await app.music.search(query)
        switch results.top {
        case .song(let song):
            app.player.startRadio(from: song)
            return .result(dialog: "Playing \(song.title) by \(song.artistLine).")
        case .album(let album):
            let songs = try await app.music.album(album.id).songs
            guard !songs.isEmpty else { break }
            app.player.play(songs)
            return .result(dialog: "Playing \(album.title).")
        case .playlist(let playlist):
            try await IntentPlaylistPlayback.start(id: playlist.id, app: app)
            return .result(dialog: "Playing \(playlist.title).")
        case .artist(let artist):
            let page = try await app.music.artist(artist.id)
            guard let first = page.topSongs.first else { break }
            app.player.play(page.topSongs)
            return .result(dialog: "Playing \(page.artist.name.isEmpty ? first.artistLine : page.artist.name).")
        case nil:
            break
        }
        guard let song = results.songs.first ?? results.topSongs.first else {
            return .result(dialog: "ChaiMusic couldn't find \(query).")
        }
        app.player.startRadio(from: song)
        return .result(dialog: "Playing \(song.title) by \(song.artistLine).")
    }
}

struct StartRadioIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Start Radio"
    static let description = IntentDescription("Plays songs like the one playing now.", categoryName: "Playback")

    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let song = app.player.current else { return .result(dialog: "Nothing is playing in ChaiMusic.") }
        app.player.startRadio(from: song)
        return .result(dialog: "Playing songs like \(song.title).")
    }
}

// MARK: - Library

struct LikeCurrentSongIntent: AppIntent {
    static let title: LocalizedStringResource = "Like Current Song"
    static let description = IntentDescription("Adds the song playing now to your liked songs.", categoryName: "Library")

    @Dependency private var app: AppModel

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let song = app.player.current else { return .result(dialog: "Nothing is playing in ChaiMusic.") }
        if app.library.isLiked(song) { return .result(dialog: "\(song.title) is already in your liked songs.") }
        app.library.toggleLike(song)
        return .result(dialog: "Liked \(song.title).")
    }
}

// MARK: - App Shortcuts

/// Phrases Siri knows without setup, and the actions Shortcuts and Spotlight show first.
struct ChaiMusicShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlaySongIntent(), phrases: [
            "Play \(\.$song) in \(.applicationName)",
            "Play \(\.$song) on \(.applicationName)",
        ], shortTitle: "Play Song", systemImageName: "music.note")
        AppShortcut(intent: PlayPlaylistIntent(), phrases: [
            "Play \(\.$playlist) in \(.applicationName)",
            "Play my \(\.$playlist) playlist in \(.applicationName)",
        ], shortTitle: "Play Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: PlayLikedSongsIntent(), phrases: [
            "Play my liked songs in \(.applicationName)",
            "Shuffle my liked songs in \(.applicationName)",
            "Play my favorites in \(.applicationName)",
        ], shortTitle: "Liked Songs", systemImageName: "heart.fill")
        AppShortcut(intent: SearchAndPlayIntent(), phrases: [
            "Play music in \(.applicationName)",
            "Play something in \(.applicationName)",
            "Search \(.applicationName)",
        ], shortTitle: "Search and Play", systemImageName: "magnifyingglass")
        AppShortcut(intent: StartRadioIntent(), phrases: [
            "Start a radio in \(.applicationName)",
            "Play more like this in \(.applicationName)",
        ], shortTitle: "Start Radio", systemImageName: "dot.radiowaves.left.and.right")
        AppShortcut(intent: LikeCurrentSongIntent(), phrases: [
            "Like this song in \(.applicationName)",
            "Love this song in \(.applicationName)",
        ], shortTitle: "Like Song", systemImageName: "heart")
    }
}

// MARK: - Spotlight

/// Puts liked songs and the listener's playlists in Spotlight, and tells Siri which song and
/// playlist names it can expect, whenever they change.
@MainActor
enum IntentsIndex {
    private static var indexingTask: Task<Void, Never>?

    static func update(_ app: AppModel) {
        let songs = app.library.liked.prefix(500).map(SongEntity.init)
        let playlists = app.cloudPlaylists.hasSession ? app.cloudPlaylists.catalog.map { PlaylistEntity($0) } : []
        ChaiMusicShortcuts.updateAppShortcutParameters()
        let previous = indexingTask
        previous?.cancel()
        // A previous account's in-flight indexing must finish before its successor
        // clears the index. Cancelling alone does not cancel a Spotlight write.
        indexingTask = Task(priority: .utility) {
            await previous?.value
            guard !Task.isCancelled else { return }
            let index = CSSearchableIndex.default()
            try? await index.deleteAppEntities(ofType: PlaylistEntity.self)
            guard !Task.isCancelled else { return }
            try? await index.deleteAppEntities(ofType: SongEntity.self)
            guard !Task.isCancelled else { return }
            try? await index.indexAppEntities(Array(songs))
            guard !Task.isCancelled else { return }
            try? await index.indexAppEntities(playlists)
        }
        #if canImport(MediaIntents) && !targetEnvironment(macCatalyst)
        if #available(iOS 27, *) { SchemaIndex.update(app) }
        #endif
    }
}
