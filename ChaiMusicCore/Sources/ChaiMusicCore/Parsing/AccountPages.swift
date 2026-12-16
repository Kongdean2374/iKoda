import Foundation

// Signed-in WEB_REMIX responses: the account menu, the library pages and the
// answers to account writes. ChaiMusic can't sign in to probe these, so the paths
// follow Koda for Android's production parsers (YouTubeAccount.kt,
// MusicResponseParsers.kt, PlaylistEditing.kt, PlaylistMembership.kt); the rows
// inside them are the same renderers Rows reads signed out. The verdict and the
// signed-out answers were probed in October 2026.

enum AccountPages {
    // MARK: Verdict

    /// YouTube's `logged_in` for the request, from `responseContext.serviceTrackingParams`
    /// (GFEEDBACK carries it): false when a signed request was answered as anonymous.
    /// Nil when the response doesn't say, which proves nothing either way.
    static func signedIn(_ root: JSON) -> Bool? {
        for service in root["responseContext"]["serviceTrackingParams"].array {
            for param in service["params"].array where param["key"].string == "logged_in" {
                switch param["value"].string {
                case "1": return true
                case "0": return false
                default: break
                }
            }
        }
        return nil
    }

    // MARK: Account menu (account/account_menu)

    static func accountInfo(_ root: JSON) -> AccountInfo? {
        let popup = root["actions"][0]["openPopupAction"]["popup"]["multiPageMenuRenderer"]
        let header = popup["header"]["activeAccountHeaderRenderer"].exists
            ? popup["header"]["activeAccountHeaderRenderer"]
            : root.first("activeAccountHeaderRenderer")
        guard let name = header["accountName"].text.nonEmptyString else { return nil }
        let photo = header["accountPhoto"].bestThumbnail ?? header["avatar"].bestThumbnail ?? header.bestThumbnail
        // "Your channel" links the account's own channel; the menu's other links go elsewhere.
        let channel = popup["sections"].objects("compactLinkRenderer").lazy
            .compactMap { $0["navigationEndpoint"].browseTarget?.id }
            .first { $0.hasPrefix("UC") }
        return AccountInfo(
            name: name,
            handle: header["channelHandle"].text.nonEmptyString,
            channelId: channel,
            photo: photo,
            datasyncId: root["responseContext"]["mainAppWebResponseContext"]["datasyncId"].nonEmpty)
    }

    // MARK: Library pages (FEmusic_liked_videos, _liked_playlists, _liked_albums, _library_corpus_artists)

    /// Where a library page and its continuations keep their items: a list shelf of rows
    /// or a grid of cards first, then the legacy and modern continuation shapes.
    private static let libraryContainerKeys = ["musicShelfRenderer", "gridRenderer", "musicShelfContinuation",
                                               "gridContinuation", "appendContinuationItemsAction", "reloadContinuationItemsCommand"]

    /// A collection owns its immediate rows and cursor. A matching key inside a
    /// row, menu or other shelf metadata is not another collection page. Include
    /// malformed siblings so a valid shelf cannot hide missing remote data.
    private static func libraryScopes(_ root: JSON) -> [(key: String, contents: JSON)] {
        var scopes: [String: [JSON]] = [:]
        func collect(_ node: JSON) {
            if node.isObject {
                for key in node.keys.sorted() {
                    if libraryContainerKeys.contains(key) { scopes[key, default: []].append(node[key]) }
                    else { collect(node[key]) }
                }
            } else {
                for child in node.array { collect(child) }
            }
        }
        collect(root)
        return libraryContainerKeys.flatMap { key in (scopes[key] ?? []).map { (key, $0) } }
    }

    private static func libraryContainers(_ root: JSON) -> [JSON] {
        libraryScopes(root).map(\.contents)
    }

    static func hasLibraryContainer(_ root: JSON) -> Bool {
        let containers = libraryContainers(root)
        return !containers.isEmpty && containers.allSatisfy(hasValidLibraryContents)
    }

    private static func hasValidLibraryContents(_ container: JSON) -> Bool {
        let present = ["contents", "items", "continuationItems"].filter { container[$0].raw != nil }
        return !present.isEmpty && present.allSatisfy { container[$0].raw is [Any] }
    }

    private static let catalogRowFields = ["contents", "items", "continuationItems"]

    /// An empty continuation can omit its rows or encode them as null. Accept
    /// this only in the direct browse continuation envelope, with page metadata.
    private static func isEmptyCatalogGridContinuation(_ container: JSON) -> Bool {
        guard container.isObject,
              Set(container.keys).isSubset(of: Set(catalogRowFields + ["trackingParams", "continuations"])),
              container["trackingParams"].nonEmpty != nil || container["continuations"].raw is [Any] else { return false }
        return catalogRowFields.allSatisfy { key in
            guard let value = container[key].raw else { return true }
            return value is NSNull || (value as? [Any])?.isEmpty == true
        }
    }

    private static func catalogRowShapes(_ container: JSON) -> [String] {
        guard container.isObject else { return ["container=\(catalogValueShape(container.raw))"] }
        return catalogRowFields.map { "\($0)=\(catalogValueShape(container[$0].raw))" }
    }

    private static func catalogValueShape(_ value: Any?) -> String {
        switch value {
        case nil: "missing"
        case is NSNull: "null"
        case is [Any]: "array"
        case is [String: Any]: "object"
        default: "scalar"
        }
    }

    /// An authoritative directory may remove formerly cached entries. An unknown
    /// row or malformed container must therefore fail, never become an empty catalog.
    static func completeLibraryItems(_ root: JSON, expectedKind: LibraryChange.Kind? = nil) throws -> [MusicItem] {
        let containers = libraryContainers(root)
        guard !containers.isEmpty, containers.allSatisfy(hasValidLibraryContents) else { throw CloudPlaylistError.incompleteResponse }
        for scope in containers where scope["continuations"].raw != nil {
            guard scope["continuations"].raw is [Any], scope["continuations"].array.allSatisfy({
                $0["nextContinuationData"]["continuation"].nonEmpty != nil
            }) else { throw CloudPlaylistError.incompleteResponse }
        }
        let entries = containers.flatMap { $0["contents"].array + $0["items"].array + $0["continuationItems"].array }
        var items: [MusicItem] = []
        for entry in entries {
            if expectedKind == .playlist && (isPodcastMediaCard(entry) || isLibraryShuffleControl(entry)) { continue }
            if let item = libraryItem(entry) {
                if let expectedKind, !matches(item, expectedKind: expectedKind) { throw CloudPlaylistError.incompleteResponse }
                items.append(item)
            } else if entry["continuationItemRenderer"].exists {
                // Pagination controls are not playlists, but a missing token cannot
                // be mistaken for the end of an otherwise complete directory.
                guard entry["continuationItemRenderer"].first("continuationCommand")["token"].nonEmpty != nil else {
                    throw CloudPlaylistError.incompleteResponse
                }
            } else if isNewPlaylistCard(entry), expectedKind == nil || expectedKind == .playlist {
                // The library's New playlist card does not represent a remote item.
                continue
            } else if expectedKind == .liked, isLibraryShuffleControl(entry) {
                continue
            } else {
                throw CloudPlaylistError.incompleteResponse
            }
        }
        _ = try completeLibraryContinuation(in: containers)
        return Pages.dedupe(items)
    }

    static func libraryItems(_ root: JSON) -> [MusicItem] {
        let entries = libraryContainers(root).flatMap { $0["contents"].array + $0["items"].array + $0["continuationItems"].array }
        return Pages.dedupe(entries.compactMap(libraryItem))
    }

    /// Unknown cards can coexist with known remote IDs in the browsing directory.
    /// Unlike completeLibraryItems, this explicitly reports any discarded content;
    /// it can never be mistaken for an authoritative empty library.
    static func playlistCatalogPage(_ root: JSON, isContinuation: Bool = false) -> CloudPlaylistCatalogPage {
        let scopes = libraryScopes(root)
        let containers = scopes.map(\.contents)
        var issues: [CloudPlaylistCatalogIssue] = []
        var playlists: [PlaylistSummary] = []
        var unknownEntries = 0
        var podcastCards = 0
        var systemCards = 0
        var invalidContinuation = false
        var unknownRendererTypes = Set<String>()
        func noteUnknown(_ entry: JSON) {
            unknownEntries += 1
            guard let object = entry.raw as? [String: Any] else { return }
            for key in object.keys.sorted() where unknownRendererTypes.count < 20 {
                if key.range(of: #"^[A-Za-z][A-Za-z0-9]{0,61}Renderer$"#, options: .regularExpression) != nil {
                    unknownRendererTypes.insert(key)
                }
            }
        }
        let hasEmptyContinuation = isContinuation && scopes.count == 1 && scopes[0].key == "gridContinuation"
            && isEmptyCatalogGridContinuation(root["continuationContents"]["gridContinuation"])
        let invalidContainers = hasEmptyContinuation ? [] : scopes.filter { !hasValidLibraryContents($0.contents) }
        let pageFormat: CloudPlaylistCatalogPageFormat?
        if containers.isEmpty {
            pageFormat = .init(kind: .missingContainer, rendererTypes: catalogEnvelopeTypes(root))
        } else if !invalidContainers.isEmpty {
            let types = Array(Set(invalidContainers.map(\.key))).sorted()
            let shapes = Array(Set(invalidContainers.flatMap { scope in
                catalogRowShapes(scope.contents).map { "\(scope.key).\($0)" }
            })).sorted().prefix(12)
            pageFormat = .init(kind: .invalidContainer, rendererTypes: types, rowFieldShapes: Array(shapes))
        } else {
            pageFormat = nil
        }
        if pageFormat != nil { issues.append(.unrecognizedPage) }
        for scope in containers {
            if scope["continuations"].raw != nil,
               !(scope["continuations"].raw is [Any]) || !scope["continuations"].array.allSatisfy({
                   $0["nextContinuationData"]["continuation"].nonEmpty != nil
               }) {
                invalidContinuation = true
            }
            for entry in scope["contents"].array + scope["items"].array + scope["continuationItems"].array {
                if isPodcastMediaCard(entry) { podcastCards += 1; continue }
                if isNewPlaylistCard(entry) || isSystemCatalogCard(entry) || isLibraryShuffleControl(entry) {
                    systemCards += 1
                    continue
                }
                if let item = libraryItem(entry) {
                    if case .playlist(let playlist) = item {
                        playlists.append(playlist)
                    } else {
                        // A response of the wrong collection type cannot prove
                        // that previously saved playlists disappeared.
                        noteUnknown(entry)
                    }
                } else if entry["continuationItemRenderer"].exists {
                    if entry["continuationItemRenderer"].first("continuationCommand")["token"].nonEmpty == nil {
                        invalidContinuation = true
                    }
                } else {
                    noteUnknown(entry)
                }
            }
        }
        let continuation: String?
        do { continuation = try completeLibraryContinuation(in: containers) }
        catch { invalidContinuation = true; continuation = nil }
        if unknownEntries > 0 { issues.append(.unrecognizedEntries(unknownEntries)) }
        if invalidContinuation { issues.append(.invalidContinuation) }
        return .init(playlists: Pages.dedupe(playlists), continuation: continuation, issues: issues,
                     podcastCards: podcastCards, systemCards: systemCards, unknownRendererTypes: unknownRendererTypes.sorted(),
                     pageFormat: pageFormat)
    }

    /// Capture only bounded schema key names, never values or renderer data.
    private static func catalogEnvelopeTypes(_ root: JSON) -> [String] {
        let envelopes: Set<String> = ["contents", "content", "continuationContents", "tabs", "items", "header",
                                      "onResponseReceivedActions", "onResponseReceivedEndpoints", "onResponseReceivedCommands"]
        var keys = Set<String>()
        var remaining = 64
        func collect(_ node: JSON, depth: Int) {
            guard depth < 12, remaining > 0, keys.count < 12 else { return }
            remaining -= 1
            for key in node.keys.sorted() {
                let isType = key.range(of: #"^[A-Za-z][A-Za-z0-9]{0,50}(Renderer|Continuation|Command|Action|ViewModel)$"#,
                                       options: .regularExpression) != nil
                if isType, keys.count < 12 { keys.insert(key) }
                if isType || envelopes.contains(key) { collect(node[key], depth: depth + 1) }
            }
            for child in node.array { collect(child, depth: depth + 1) }
        }
        collect(root, depth: 0)
        return keys.sorted()
    }

    /// The service places navigation on either the card or its title runs. The
    /// latter is the path used by ytmusicapi/parsers/browsing.py parse_playlist.
    /// Restrict the fallback to the title; artist links in the subtitle are not
    /// the identity of the playlist itself.
    private static func libraryItem(_ entry: JSON) -> MusicItem? {
        let isCard = entry["musicTwoRowItemRenderer"].exists
        let row = isCard ? entry["musicTwoRowItemRenderer"] : entry["musicResponsiveListItemRenderer"]
        let direct = row["navigationEndpoint"]
        let original = Rows.item(entry: entry)
        // A playlist can carry a preview video in playlistItemData. Explicit
        // title navigation is still the collection's identity in that case.
        if row.exists, !direct["browseEndpoint"].exists, !direct["watchEndpoint"].exists {
            let title = isCard ? row["title"].runs : (Rows.columns(row).first?.runs ?? [])
            let linked = title.filter { $0.link != nil }
            if let first = linked.first, first.link?.isPlaylist == true || original == nil {
                guard let id = first.link?.id, linked.allSatisfy({ $0.link?.id == id }),
                      var fields = row.raw as? [String: Any] else { return nil }
                fields["navigationEndpoint"] = first["navigationEndpoint"].raw
                let parsed = isCard ? Rows.item(twoRow: JSON(fields)) : Rows.item(listRow: JSON(fields))
                return parsed.flatMap { hasValidIdentity($0) ? $0 : nil }
            }
        }
        guard let item = original, hasValidIdentity(item) else { return nil }
        return item
    }

    /// The public explore fixture records the two explicit podcast media page
    /// types and their browse ID shapes. Neither is a playlist. Unknown cards
    /// and malformed or conflicting targets still make the catalog partial.
    private static func isPodcastMediaCard(_ entry: JSON) -> Bool {
        let card = entry["musicTwoRowItemRenderer"]
        let row = card.exists ? card : entry["musicResponsiveListItemRenderer"]
        guard row.exists, !row["navigationEndpoint"]["watchEndpoint"].exists else { return false }
        let navigation = row["navigationEndpoint"]["browseEndpoint"]
        let title = card.exists ? row["title"].runs : Rows.columns(row).first?.runs ?? []
        let titleTargets = title.map { $0["navigationEndpoint"]["browseEndpoint"] }.filter(\.exists)
        let targets = (navigation.exists ? [navigation] : []) + titleTargets
        guard let id = targets.first?["browseId"].nonEmpty else { return false }
        return targets.allSatisfy { target in
            guard id == target["browseId"].nonEmpty else { return false }
            let type = target["browseEndpointContextSupportedConfigs"]["browseEndpointContextMusicConfig"]["pageType"].string
            return type == "MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE" && id.hasPrefix("MPSP")
                || type == "MUSIC_PAGE_TYPE_NON_MUSIC_AUDIO_TRACK_PAGE" && id.hasPrefix("MPED")
        }
    }

    private static func hasValidIdentity(_ item: MusicItem) -> Bool {
        let id: String = switch item {
        case .song(let song): song.id
        case .album(let album): album.id
        case .playlist(let playlist): playlist.id
        case .artist(let artist): artist.id
        }
        return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func isNewPlaylistCard(_ entry: JSON) -> Bool {
        let card = entry["musicTwoRowItemRenderer"]
        let row = card.exists ? card : entry["musicResponsiveListItemRenderer"]
        guard row.exists else { return false }
        let title = card.exists ? row["title"].runs : Rows.columns(row).first?.runs ?? []
        let endpoints = [row["navigationEndpoint"]] + title.map { $0["navigationEndpoint"] }
        guard !endpoints.contains(where: { $0["browseEndpoint"].exists || $0["watchEndpoint"].exists }) else { return false }
        return endpoints.contains { $0["createPlaylistEndpoint"].exists }
    }

    /// Built-in collections are surfaced elsewhere in ChaiMusic. Recognize stable
    /// service IDs only with agreeing navigation, including preview cards.
    private static func isSystemCatalogCard(_ entry: JSON) -> Bool {
        let card = entry["musicTwoRowItemRenderer"]
        let row = card.exists ? card : entry["musicResponsiveListItemRenderer"]
        guard row.exists else { return false }
        let title = card.exists ? row["title"].runs : Rows.columns(row).first?.runs ?? []
        let targets = ([row["navigationEndpoint"]] + title.map { $0["navigationEndpoint"] })
            .map { $0["browseEndpoint"] }.filter(\.exists)
        guard let id = targets.first?["browseId"].nonEmpty, ["VLLM", "VLSE", "LM", "SE"].contains(id) else { return false }
        return targets.allSatisfy { $0["browseId"].nonEmpty == id }
    }

    private static func matches(_ item: MusicItem, expectedKind: LibraryChange.Kind) -> Bool {
        switch (item, expectedKind) {
        case (.song, .liked), (.album, .album), (.playlist, .playlist), (.artist, .artist): return true
        default: return false
        }
    }

    /// The real library Shuffle all row has a collection endpoint and shuffle
    /// badge (rustypipe music_userdata/saved_tracks.json). Text or row position alone
    /// cannot distinguish a control from a malformed song and is never sufficient.
    private static func isLibraryShuffleControl(_ entry: JSON) -> Bool {
        let row = entry["musicResponsiveListItemRenderer"]
        return row.exists && Rows.videoId(row) == nil && !row["navigationEndpoint"]["browseEndpoint"].exists
            && row["navigationEndpoint"]["watchPlaylistEndpoint"]["playlistId"].nonEmpty != nil
            && row["thumbnail"]["musicIconBadgeRenderer"]["icon"]["iconType"].string == "MUSIC_SHUFFLE"
    }

    static func librarySongs(_ root: JSON) -> [Song] {
        libraryItems(root).compactMap { if case .song(let song) = $0 { return song }; return nil }
    }

    /// Only the library container's own token: the section list around it can carry one
    /// of its own that leads to other shelves, not more of the library.
    static func libraryContinuation(_ root: JSON) -> String? {
        for scope in libraryContainers(root) {
            if let token = scope["continuations"].objects("nextContinuationData").first?["continuation"].nonEmpty { return token }
            let entries = scope["contents"].array + scope["items"].array + scope["continuationItems"].array
            if let token = entries.lazy.compactMap({
                $0["continuationItemRenderer"].first("continuationCommand")["token"].nonEmpty
            }).first { return token }
        }
        return nil
    }

    /// One response may repeat the same cursor, but distinct cursors describe
    /// independent unfinished chains. Following only the first cannot prove a
    /// complete account library. Outer section reload tokens are not track pages.
    static func completeLibraryContinuation(_ root: JSON) throws -> String? {
        try completeLibraryContinuation(in: libraryContainers(root))
    }

    private static func completeLibraryContinuation(in containers: [JSON]) throws -> String? {
        var tokens = Set<String>()
        for scope in containers {
            if scope["continuations"].raw != nil {
                guard scope["continuations"].raw is [Any] else { throw CloudPlaylistError.incompleteResponse }
                for value in scope["continuations"].array {
                    guard let token = value["nextContinuationData"]["continuation"].nonEmpty else {
                        throw CloudPlaylistError.incompleteResponse
                    }
                    tokens.insert(token)
                }
            }
            let entries = scope["contents"].array + scope["items"].array + scope["continuationItems"].array
            for entry in entries where entry["continuationItemRenderer"].exists {
                let commands = entry["continuationItemRenderer"].objects("continuationCommand")
                guard !commands.isEmpty, commands.allSatisfy({ $0["token"].nonEmpty != nil }) else {
                    throw CloudPlaylistError.incompleteResponse
                }
                tokens.formUnion(commands.compactMap { $0["token"].nonEmpty })
            }
        }
        guard tokens.count <= 1 else { throw CloudPlaylistError.incompleteResponse }
        return tokens.first
    }

    // MARK: Writes

    /// The account's playlists in a `playlist/get_add_to_playlist` answer. Watch Later and
    /// Liked Music are left out: neither takes songs added by hand.
    static func addToPlaylistOptions(_ root: JSON) -> [EditablePlaylist] {
        let options = root.objects("playlistAddToOptionRenderer").compactMap { option -> EditablePlaylist? in
            guard option["isDisabled"].bool != true, option["disabled"].bool != true,
                  let id = option["playlistId"].nonEmpty.map({ String($0.trimmingPrefix("VL")) }),
                  id != "WL", id != "LM", let title = option["title"].text.nonEmptyString else { return nil }
            let contains: Bool? = switch option["containsSelectedVideos"].string {
            case "ALL", "SOME": true
            case "NONE": false
            default: nil
            }
            return EditablePlaylist(id: id, title: title, containsSongs: contains)
        }
        return Pages.dedupe(options)
    }

    /// `playlist/create` answers with the new playlist's id.
    static func createdPlaylistId(_ root: JSON) -> String? {
        root["playlistId"].nonEmpty
    }

    /// `browse/edit_playlist` reports success in a top-level status; account writes answer
    /// 200 to requests they did not act on, so the status is what counts.
    static func editSucceeded(_ root: JSON) -> Bool {
        root["status"].string == "STATUS_SUCCEEDED"
    }
}
