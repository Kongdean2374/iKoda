import Foundation

/// Uses ChaiMusic's existing authenticated WEB_REMIX API. This is not an official Google API.
public struct YouTubeCloudPlaylistTransport: CloudPlaylistTransport {
    private let music: YouTubeMusic
    private let validate: @Sendable () async throws -> Void
    private let progress: @Sendable (Int) async -> Void

    public init(music: YouTubeMusic,
                validate: @escaping @Sendable () async throws -> Void = {},
                progress: @escaping @Sendable (Int) async -> Void = { _ in }) {
        self.music = music
        self.validate = validate
        self.progress = progress
    }

    public func readPlaylist(id: String) async throws -> CloudPlaylistSnapshot {
        try await music.cloudPlaylist(id: id, progress: progress, validate: validate)
    }

    public func editablePlaylists(videoIDs: [String]) async throws -> [EditablePlaylist] {
        try await validate()
        try Task.checkCancellation()
        // An empty list used to fall back to every PL-prefixed library item, including
        // other people's saved playlists. That is never an edit-permission proof.
        guard !videoIDs.isEmpty else { return [] }
        let result = try await music.editablePlaylists(for: Array(videoIDs.prefix(50)))
        try await validate()
        try Task.checkCancellation()
        return result
    }

    public func createEmptyPlaylist(title: String) async throws -> String {
        try await validate()
        try Task.checkCancellation()
        // A single request lets the caller durably retain the ID before any song batch.
        // Do not check cancellation AFTER a successful response: the ID must be saved.
        return try await music.createPlaylist(title: title)
    }

    public func add(playlistID: String, videoIDs: [String]) async throws {
        guard (1...50).contains(videoIDs.count) else { throw CloudPlaylistError.invalidOperation }
        try await validate()
        try Task.checkCancellation()
        try await music.addToPlaylist(playlistId: playlistID, videoIds: videoIDs, allowDuplicates: true)
    }

    public func remove(playlistID: String, rows: [CloudPlaylistRow]) async throws {
        guard (1...50).contains(rows.count) else { throw CloudPlaylistError.invalidOperation }
        try await validate()
        try Task.checkCancellation()
        try await music.removePlaylistOccurrences(playlistId: playlistID, rows: rows)
    }

    public func rename(playlistID: String, title: String) async throws {
        try await validate()
        try Task.checkCancellation()
        try await music.renamePlaylist(playlistId: playlistID, title: title)
    }
}

extension YouTubeMusic {
    /// Fresh, complete account data. No PageCache access: explicit refresh and read-back
    /// must not be fulfilled by a stale request finishing after a cache invalidation.
    public func cloudPlaylist(id: String,
                              progress: @Sendable (Int) async -> Void = { _ in },
                              validate: @Sendable () async throws -> Void = {}) async throws -> CloudPlaylistSnapshot {
        let id = String(id.trimmingPrefix("VL"))
        guard !id.isEmpty else { throw CloudPlaylistError.invalidOperation }
        var rows: [CloudPlaylistRow] = []
        var metadata: CloudPlaylistSnapshot?
        var expectedCount: Int?
        var continuation: String?
        var seen = Set<String>()
        var unavailableRows: [CloudPlaylistUnavailableRow] = []
        for pageNumber in 0..<200 {
            try Task.checkCancellation()
            try await validate()
            let payload: [String: Any] = if let continuation { ["continuation": continuation] }
                else { ["browseId": "VL" + id] }
            let root = try await api.music("browse", payload, signing: .required)
            try await validate()
            try Task.checkCancellation()
            if pageNumber == 0 {
                guard let page = CloudPlaylistPages.first(root, id: id) else { throw CloudPlaylistError.incompleteResponse }
                metadata = page
                expectedCount = CloudPlaylistPages.expectedTrackCount(root)
            }
            let parsed = try CloudPlaylistPages.rows(root, startingAt: rows.count + unavailableRows.count)
            let pageRows = parsed.rows
            guard pageRows.count + parsed.unavailableRows.count <= 20_000 - rows.count - unavailableRows.count else {
                throw PlaylistQueueLoader.LoadingError.songLimitExceeded(20_000)
            }
            unavailableRows.append(contentsOf: parsed.unavailableRows)
            rows.append(contentsOf: pageRows)
            await progress(rows.count)
            let next = parsed.continuation
            if let next {
                guard next != continuation, seen.insert(next).inserted else {
                    throw PlaylistQueueLoader.LoadingError.repeatedContinuation
                }
                continuation = next
            } else {
                guard var snapshot = metadata,
                      expectedCount.map({ $0 == rows.count + unavailableRows.count }) ?? true
                else { throw CloudPlaylistError.incompleteResponse }
                snapshot.rows = rows
                snapshot.unavailableRows = unavailableRows
                snapshot.unavailableCount = unavailableRows.count
                snapshot.fetchedAt = Date()
                snapshot.expectedTrackCount = expectedCount
                snapshot.pageCount = pageNumber + 1
                // A duplicate setVideoId would make occurrence-targeted removal ambiguous,
                // including occurrences which became unplayable after selection.
                guard Set(snapshot.occurrenceIDs).count == snapshot.occurrenceIDs.count else { throw CloudPlaylistError.incompleteResponse }
                return snapshot
            }
        }
        throw PlaylistQueueLoader.LoadingError.pageLimitExceeded(200)
    }
}

enum CloudPlaylistPages {
    static func first(_ root: JSON, id: String) -> CloudPlaylistSnapshot? {
        guard let page = Pages.playlist(root, id: id) else { return nil }
        // This explicit renderer is the authenticated service's editor header. A PL
        // prefix, title, author name, or saved-library membership is not permission.
        let editor = root.first("musicEditablePlaylistDetailHeaderRenderer")
        let special = ["LM", "WL", "SE"].contains(id) || id.hasPrefix("RD") || id.hasPrefix("OLAK")
        let owned = editor.exists && !special
        return .init(playlist: page.playlist, rows: [],
                     capabilities: .init(canAdd: owned, canRemove: owned, canRename: owned),
                     author: page.author, detailLine: page.detailLine, description: page.description)
    }

    struct RowPage {
        var rows: [CloudPlaylistRow]
        var unavailableRows: [CloudPlaylistUnavailableRow]
        var unplayable: [UnavailablePlaylistOccurrence]
        var continuation: String?
        var unavailableCount: Int { unavailableRows.count }
    }

    static func rows(_ root: JSON, startingAt offset: Int) throws -> RowPage {
        let containers = trackContainers(in: root)
        guard !containers.isEmpty || expectedTrackCount(root) == 0 else { throw CloudPlaylistError.incompleteResponse }
        var cursors = Set<String>()
        var entries: [JSON] = []
        for scope in containers {
            let fields = ["contents", "continuationItems"].filter { scope[$0].exists }
            guard fields.count == 1, scope[fields[0]].raw is [Any] else { throw CloudPlaylistError.incompleteResponse }
            entries += scope[fields[0]].array
            if scope["continuations"].exists {
                guard scope["continuations"].raw is [Any] else { throw CloudPlaylistError.incompleteResponse }
                for continuation in scope["continuations"].array {
                    guard let token = continuation["nextContinuationData"]["continuation"].nonEmpty else {
                        throw CloudPlaylistError.incompleteResponse
                    }
                    cursors.insert(token)
                }
            }
        }
        var unavailableRows: [CloudPlaylistUnavailableRow] = []
        var rows: [CloudPlaylistRow] = []
        var unplayable: [UnavailablePlaylistOccurrence] = []
        var identities = Set<String>()
        for entry in entries {
                let row = entry["musicResponsiveListItemRenderer"]
                if !row.exists {
                    guard let token = entry["continuationItemRenderer"].first("continuationCommand")["token"].nonEmpty else {
                        throw CloudPlaylistError.incompleteResponse
                    }
                    cursors.insert(token)
                    continue
                }
                let removeAction = row.objects("playlistEditEndpoint").flatMap { $0["actions"].array }
                    .first(where: { $0["action"].string == "ACTION_REMOVE_VIDEO" })
                let setID = row["playlistItemData"]["playlistSetVideoId"].nonEmpty
                    ?? row["playlistItemData"]["setVideoId"].nonEmpty ?? removeAction?["setVideoId"].nonEmpty
                if let setID, !identities.insert(setID).inserted { throw CloudPlaylistError.incompleteResponse }
                let serviceIdentifiesMissingVideo = row["playlistItemData"].isObject && setID != nil
                    && Rows.videoId(row) == nil && !row["navigationEndpoint"]["browseEndpoint"].exists
                if row["isPlayable"].bool == false || row["isAvailable"].bool == false
                    || row["musicItemRendererDisplayPolicy"].string == "MUSIC_ITEM_RENDERER_DISPLAY_POLICY_GREY_OUT"
                    || serviceIdentifiesMissingVideo {
                    let videoID = row["playlistItemData"]["videoId"].nonEmpty
                        ?? row["navigationEndpoint"]["watchEndpoint"]["videoId"].nonEmpty
                        ?? row["flexColumns"].objects("watchEndpoint").compactMap { $0["videoId"].nonEmpty }.first
                        ?? removeAction?["removedVideoId"].nonEmpty
                    let title = Rows.columns(row).first?.text ?? ""
                    let sourceIndex = offset + rows.count + unavailableRows.count
                    unplayable.append(.init(videoID: videoID, title: title, sourceOccurrenceID: setID, sourceIndex: sourceIndex))
                    unavailableRows.append(.init(setVideoID: setID, videoID: videoID, title: title, sourceIndex: sourceIndex))
                    continue
                }
                guard let song = Rows.song(listRow: row) else { throw CloudPlaylistError.incompleteResponse }
                rows.append(CloudPlaylistRow(id: setID ?? "row:\(offset + rows.count):\(song.id)", song: song, setVideoID: setID))
        }
        guard cursors.count <= 1 else { throw CloudPlaylistError.incompleteResponse }
        return RowPage(rows: rows, unavailableRows: unavailableRows, unplayable: unplayable, continuation: cursors.first)
    }

    /// Walk in document order and stop at the track boundary, including when one
    /// renderer wraps another. Related/context shelves have independent pagination.
    private static func trackContainers(in root: JSON) -> [JSON] {
        let tracks = Set(["musicPlaylistShelfRenderer", "musicPlaylistShelfContinuation", "appendContinuationItemsAction"])
        let unrelated = Set(["musicCarouselShelfRenderer", "musicShelfRenderer", "gridRenderer",
                             "musicShelfContinuation", "sectionListContinuation", "menuRenderer"])
        var scopes: [JSON] = []
        func visit(_ node: JSON) {
            if node.raw is [Any] {
                for child in node.array { visit(child) }
            } else {
                for key in node.keys.sorted() where !unrelated.contains(key) {
                    let value = node[key]
                    if tracks.contains(key) {
                        let target = value["targetId"].string?.lowercased() ?? ""
                        if key == "appendContinuationItemsAction",
                           target.contains("related") || target.contains("recommend") { continue }
                        scopes.append(value)
                    } else { visit(value) }
                }
            }
        }
        visit(root)
        return scopes
    }

    static func expectedTrackCount(_ root: JSON) -> Int? {
        let header = root.first("musicResponsiveHeaderRenderer").exists
            ? root.first("musicResponsiveHeaderRenderer") : root.first("musicDetailHeaderRenderer")
        for key in ["trackCount", "songCount"] {
            if let count = header[key].int, count >= 0 { return count }
        }
        // Only an exact labelled count. Abbreviated values, views, durations and
        // counts without a recognised unit provide no cardinality evidence.
        for run in header["secondSubtitle"].runs {
            let text = run["text"].string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let range = text.range(of: #"^[0-9]+(?:,[0-9]{3})*(?= (?:song|songs|track|tracks)$|\s*首(?:歌曲)?$)"#,
                                         options: .regularExpression) else { continue }
            return Int(text[range].replacingOccurrences(of: ",", with: ""))
        }
        return nil
    }

    static func continuation(_ root: JSON) -> String? {
        (try? rows(root, startingAt: 0))?.continuation
    }

    static func playback(_ root: JSON, title: String? = nil) throws -> PlaylistQueueLoader.Page {
        do {
            let page = try rows(root, startingAt: 0)
            return .init(songs: page.rows.map(\.song), continuation: page.continuation,
                         unavailable: page.unplayable, sourceOccurrenceIDs: Set(page.rows.compactMap(\.setVideoID)
                            + page.unavailableRows.compactMap(\.setVideoID)),
                         playableSourceIDs: page.rows.map(\.setVideoID), expectedCount: expectedTrackCount(root), title: title)
        } catch { throw PlaylistQueueLoader.LoadingError.unrecognizedPage }
    }
}
