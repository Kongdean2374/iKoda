import Foundation
import Testing
@testable import ChaiMusicCore

private func catalogJSON(_ text: String) throws -> JSON { try JSON(data: Data(text.utf8)) }
private func catalogPlaylist(_ id: String, title: String? = nil) -> PlaylistSummary {
    .init(id: id, title: title ?? id)
}

private actor CatalogPageFixture {
    let pages: [String: CloudPlaylistCatalogPage]
    let failure: String?
    let cancellation: Bool
    let failureError: MusicError
    private(set) var calls: [String] = []

    init(pages: [String: CloudPlaylistCatalogPage], failure: String? = nil, cancellation: Bool = false,
         failureError: MusicError = .network) {
        self.pages = pages
        self.failure = failure
        self.cancellation = cancellation
        self.failureError = failureError
    }

    func fetch(_ cursor: String?) throws -> CloudPlaylistCatalogPage {
        let key = cursor ?? "first"
        calls.append(key)
        if key == failure {
            if cancellation { throw CancellationError() }
            throw failureError
        }
        guard let page = pages[key] else { throw MusicError.badResponse(500) }
        return page
    }
}

private actor CatalogProgressProbe {
    private(set) var updates: [CloudPlaylistCatalogDiagnostics] = []
    func record(_ diagnostics: CloudPlaylistCatalogDiagnostics) { updates.append(diagnostics) }
}

@Suite struct CloudPlaylistCompatibilityTests {
    // Reduced service shapes, not a capture of the user's account. Title navigation
    // follows sigma67/ytmusicapi parsers/browsing.py parse_playlist. Container/control
    // shapes also appear in TeamPiped/rustypipe testfiles/music_userdata/saved_playlists.json
    // and nick42d/youtui ytmapi-rs/test_json/get_library_playlists.json.
    @Test func titleLinkedCloudCardIsNotRejectedAsAnUnknownPlaylist() throws {
        let value = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"Travel","navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLtravel"}}}]},"subtitle":{"runs":[{"text":"Owner","navigationEndpoint":{"browseEndpoint":{"browseId":"UCowner"}}}]}}}]}}"#)
        let strict = try AccountPages.completeLibraryItems(value)
        #expect(strict.count == 1)
        guard case .playlist(let playlist) = strict[0] else { Issue.record("Expected a playlist"); return }
        #expect(playlist.id == "PLtravel")
        #expect(playlist.title == "Travel")
        let display = AccountPages.playlistCatalogPage(value)
        #expect(display.playlists == [playlist])
        #expect(display.issues.isEmpty)
    }

    @Test func titleLinkedListRowKeepsItsPlaylistIdentity() throws {
        let value = try catalogJSON(#"{"musicShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Evening","navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLnight"}}}]}}},{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Owner","navigationEndpoint":{"browseEndpoint":{"browseId":"UCowner"}}}]}}}]}}]}}"#)
        #expect(try AccountPages.completeLibraryItems(value).count == 1)
        #expect(AccountPages.playlistCatalogPage(value).playlists.map(\.id) == ["PLnight"])
    }

    @Test func explicitPodcastCardDoesNotBlockMusicPlaylistCatalog() throws {
        let page = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"navigationEndpoint":{"browseEndpoint":{"browseId":"MPSPstory","browseEndpointContextSupportedConfigs":{"browseEndpointContextMusicConfig":{"pageType":"MUSIC_PAGE_TYPE_PODCAST_SHOW_DETAIL_PAGE"}}}},"title":{"simpleText":"Story"} }},{"musicTwoRowItemRenderer":{"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLsongs"}},"title":{"simpleText":"Music queue"}}}]}}"#)
        let catalog = AccountPages.playlistCatalogPage(page)
        #expect(catalog.issues.isEmpty)
        #expect(catalog.playlists.map(\.id) == ["PLsongs"])
        #expect(try AccountPages.completeLibraryItems(page, expectedKind: .playlist).count == 1)
        #expect(throws: CloudPlaylistError.incompleteResponse) {
            try AccountPages.completeLibraryItems(page, expectedKind: .album)
        }
    }

    @Test func playlistTitleNavigationTakesPrecedenceOverPreviewVideo() throws {
        let page = try catalogJSON(#"{"musicShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"preview"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Collection","navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLcollection"}}}]}}}]}}]}}"#)
        let result = AccountPages.playlistCatalogPage(page)
        #expect(result.issues.isEmpty)
        #expect(result.playlists.map(\.id) == ["PLcollection"])
        #expect(try AccountPages.completeLibraryItems(page, expectedKind: .playlist).count == 1)
    }

    @Test func conflictingTitleLinksDoNotInventAPlaylistIdentity() throws {
        let value = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"One","navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLone"}}},{"text":"Two","navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLtwo"}}}]}}}]}}"#)
        #expect(throws: CloudPlaylistError.incompleteResponse) { try AccountPages.completeLibraryItems(value) }
        #expect(AccountPages.playlistCatalogPage(value).playlists.isEmpty)
        #expect(AccountPages.playlistCatalogPage(value).issues == [.unrecognizedEntries(1)])
    }

    @Test func newPlaylistTitleCommandIsAControlRatherThanAMissingPlaylist() throws {
        let value = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"runs":[{"text":"New playlist","navigationEndpoint":{"createPlaylistEndpoint":{}}}]}}}]}}"#)
        #expect(try AccountPages.completeLibraryItems(value).isEmpty)
        #expect(AccountPages.playlistCatalogPage(value).issues.isEmpty)
    }

    @Test func unknownCardRetainsKnownIDsForDisplayButCannotAuthorizeAFullReplace() throws {
        let value = try catalogJSON(#"{"gridRenderer":{"items":[{"unknownPlaylistRenderer":{"id":"PLunknown"}},{"musicTwoRowItemRenderer":{"title":{"simpleText":"Known"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLknown"}}}},{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"next"}}}}]}}"#)
        #expect(throws: CloudPlaylistError.incompleteResponse) { try AccountPages.completeLibraryItems(value) }
        let page = AccountPages.playlistCatalogPage(value)
        #expect(page.playlists.map(\.id) == ["PLknown"])
        #expect(page.continuation == "next")
        #expect(page.issues == [.unrecognizedEntries(1)])
    }

    @Test func unknownOrMalformedPageIsNotACompleteEmptyDirectory() throws {
        for text in [#"{"messageRenderer":{"text":{"simpleText":"Sign in"}}}"#,
                     #"{"gridRenderer":{}}"#, #"{"gridContinuation":{"items":null}}"#] {
            let page = AccountPages.playlistCatalogPage(try catalogJSON(text))
            #expect(page.playlists.isEmpty)
            #expect(page.issues.contains(.unrecognizedPage))
        }
    }

    @Test func twoPageCatalogDoesNotTreatCardMetadataAsAnotherPage() async throws {
        let rows = (0..<10).map { index in
            #"{"musicTwoRowItemRenderer":{"title":{"simpleText":"Playlist"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPL"#
            + String(index)
            + #""}},"menu":{"gridContinuation":{"items":null,"continuations":[{"nextContinuationData":{"continuation":"unrelated"}}]}}}}"#
        }
        let system = [#"{"musicTwoRowItemRenderer":{"navigationEndpoint":{"createPlaylistEndpoint":{}}}}"#,
                      #"{"musicTwoRowItemRenderer":{"navigationEndpoint":{"browseEndpoint":{"browseId":"VLLM"}}}}"#]
        let first = try catalogJSON(#"{"gridRenderer":{"items":["# + (rows + system).joined(separator: ",")
            + #"],"continuations":[{"nextContinuationData":{"continuation":"second"}}]}}"#)
        let terminal = try catalogJSON(#"{"continuationContents":{"gridContinuation":{"items":[]}}}"#)
        let result = try await CloudPlaylistCatalogLoader.load { token in
            AccountPages.playlistCatalogPage(token == nil ? first : terminal)
        }
        #expect(result.isComplete)
        #expect(result.playlists.map(\.id) == (0..<10).map { "PL\($0)" })
        #expect(result.diagnostics.successfulPages == 2)
        #expect(result.diagnostics.systemCards == 2)
        #expect(result.diagnostics.unknownCards == 0)
        #expect(result.diagnostics.pageFormats == [])
        #expect(try AccountPages.completeLibraryContinuation(first) == "second")
    }

    @Test func twoFetchedPagesCanReportAnUnknownTerminalShapeWithoutLosingTheOldCatalog() async throws {
        let first = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"simpleText":"New"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLnew"}}}}],"continuations":[{"nextContinuationData":{"continuation":"private-continuation"}}]}}"#)
        let terminal = try catalogJSON(#"{"continuationContents":{"newLibraryContinuation":{"privateValue":"private-token","menuRenderer":{"title":"private-title"}}}}"#)
        let result = try await CloudPlaylistCatalogLoader.load { token in
            AccountPages.playlistCatalogPage(token == nil ? first : terminal)
        }
        #expect(result.issues == [.unrecognizedPage])
        #expect(result.diagnostics.successfulPages == 2)
        #expect(result.diagnostics.failedPages == 0)
        #expect(result.diagnostics.unknownCards == 0)
        #expect(result.diagnostics.cursorIsValid == true)
        let problem = try #require(result.diagnostics.pageFormats?.first)
        #expect(problem.page == 2)
        #expect(problem.kind == .missingContainer)
        #expect(problem.rendererTypes.contains("newLibraryContinuation"))
        #expect(result.mergingForDisplay(previous: [catalogPlaylist("PLcached")]).map(\.id) == ["PLnew", "PLcached"])
        let data = try JSONEncoder().encode(result.diagnostics)
        let report = String(decoding: data, as: UTF8.self)
        #expect(!report.contains("private-token"))
        #expect(!report.contains("private-title"))
        #expect(!report.contains("private-continuation"))
        #expect(try JSONDecoder().decode(CloudPlaylistCatalogDiagnostics.self, from: data) == result.diagnostics)
    }

    @Test(arguments: [#"{"items":null,"trackingParams":"opaque"}"#,
                      #"{"trackingParams":"opaque"}"#, #"{"continuations":[]}"#])
    func directEmptyGridContinuationFinishesAnAccountCatalog(rows: String) async throws {
        let cards = (0..<9).map { index in
            #"{"musicTwoRowItemRenderer":{"title":{"simpleText":"Playlist"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPL"#
            + String(index) + #""}}}}"#
        }
        let system = [#"{"musicTwoRowItemRenderer":{"navigationEndpoint":{"createPlaylistEndpoint":{}}}}"#,
                      #"{"musicTwoRowItemRenderer":{"navigationEndpoint":{"browseEndpoint":{"browseId":"VLLM"}}}}"#]
        let first = try catalogJSON(#"{"gridRenderer":{"items":["# + (cards + system).joined(separator: ",")
            + #"],"continuations":[{"nextContinuationData":{"continuation":"last"}}]}}"#)
        let second = try catalogJSON(#"{"continuationContents":{"gridContinuation":"# + rows + "}}")
        let result = try await CloudPlaylistCatalogLoader.load { cursor in
            AccountPages.playlistCatalogPage(cursor == nil ? first : second, isContinuation: cursor != nil)
        }
        #expect(result.isComplete)
        #expect(result.playlists.map(\.id) == (0..<9).map { "PL\($0)" })
        #expect(result.diagnostics.successfulPages == 2)
        #expect(result.diagnostics.systemCards == 2 && result.diagnostics.unknownCards == 0)
        #expect(result.diagnostics.pageFormats == [])
        #expect(AccountPages.playlistCatalogPage(second).issues == [.unrecognizedPage])
        #expect(throws: CloudPlaylistError.incompleteResponse) { try AccountPages.completeLibraryItems(second) }
    }

    @Test func malformedDirectGridContinuationReportsOnlyFieldTypes() throws {
        let page = try catalogJSON(#"{"continuationContents":{"gridContinuation":{"items":"private-value","trackingParams":"private-metadata"}}}"#)
        let result = AccountPages.playlistCatalogPage(page, isContinuation: true)
        #expect(result.issues == [.unrecognizedPage])
        let format = try #require(result.pageFormat)
        #expect(format.rendererTypes == ["gridContinuation"])
        #expect(format.rowFieldShapes?.contains("gridContinuation.items=scalar") == true)
        #expect(!String(decoding: try JSONEncoder().encode(format), as: UTF8.self).contains("private-"))
    }

    @Test func malformedSiblingContainerStillBlocksAuthoritativeReplacement() throws {
        let root = try catalogJSON(#"{"contents":[{"gridRenderer":{"items":[]}},{"gridContinuation":{"items":null}}]}"#)
        let page = AccountPages.playlistCatalogPage(root)
        #expect(page.issues == [.unrecognizedPage])
        #expect(page.pageFormat?.kind == .invalidContainer)
        #expect(page.pageFormat?.rendererTypes == ["gridContinuation"])
        #expect(throws: CloudPlaylistError.incompleteResponse) { try AccountPages.completeLibraryItems(root) }
    }

    @Test func sectionReloadTokenDoesNotBecomeAnotherPlaylistPage() throws {
        // rustypipe's saved_playlists fixture uses this exact outer response family.
        // The outer reload token changes sort/filter state; it is not pagination.
        let value = try catalogJSON(#"{"continuationContents":{"sectionListContinuation":{"contents":[{"gridRenderer":{"items":[]}}],"continuations":[{"reloadContinuationData":{"continuation":"reload"}}]}}}"#)
        let page = AccountPages.playlistCatalogPage(value)
        #expect(page.issues.isEmpty)
        #expect(page.continuation == nil)
        #expect(try AccountPages.completeLibraryItems(value).isEmpty)
    }

    @Test func malformedNextTokenRetainsReadableCardsWithoutClaimingCompleteness() throws {
        let value = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"simpleText":"Known"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLknown"}}}}],"continuations":[{"nextContinuationData":{}}]}}"#)
        let page = AccountPages.playlistCatalogPage(value)
        #expect(page.playlists.map(\.id) == ["PLknown"])
        #expect(page.issues == [.invalidContinuation])
        #expect(throws: CloudPlaylistError.incompleteResponse) { try AccountPages.completeLibraryItems(value) }
    }

    @Test func partialPageStillLoadsEveryKnownFollowingPageOnce() async throws {
        let fixture = CatalogPageFixture(pages: [
            "first": .init(playlists: [catalogPlaylist("a")], continuation: "two", issues: [.unrecognizedEntries(1)]),
            "two": .init(playlists: [catalogPlaylist("b")], continuation: "three"),
            "three": .init(playlists: [catalogPlaylist("c")], continuation: nil),
        ])
        let result = try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) }
        #expect(result.playlists.map(\.id) == ["a", "b", "c"])
        #expect(!result.isComplete)
        #expect(result.displayMessage != nil)
        #expect(await fixture.calls == ["first", "two", "three"])
    }

    @Test func laterNetworkFailureKeepsKnownCardsAsExplicitlyPartial() async throws {
        let fixture = CatalogPageFixture(pages: ["first": .init(playlists: [catalogPlaylist("a")], continuation: "two")], failure: "two")
        let result = try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) }
        #expect(result.playlists.map(\.id) == ["a"])
        #expect(result.issues == [.pageRequestFailed])
        #expect(result.diagnostics.successfulPages == 1)
        #expect(result.diagnostics.failedPage == 2)
        #expect(result.diagnostics.failure?.kind == .network)
        #expect(await fixture.calls == ["first", "two"])
    }

    @Test func firstPageNetworkFailureStillPropagates() async throws {
        let fixture = CatalogPageFixture(pages: [:], failure: "first")
        await #expect(throws: MusicError.network) { try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) } }
    }

    @Test func firstPageFailureReportsPositionAndHTTPStatusWithoutAnEmptyDirectory() async throws {
        let fixture = CatalogPageFixture(pages: [:], failure: "first", failureError: .badResponse(503))
        let progress = CatalogProgressProbe()
        await #expect(throws: MusicError.badResponse(503)) {
            try await CloudPlaylistCatalogLoader.load(onProgress: { await progress.record($0) }) {
                try await fixture.fetch($0)
            }
        }
        let updates = await progress.updates
        #expect(updates.first?.currentPage == 1)
        #expect(updates.last?.failedPage == 1)
        #expect(updates.last?.successfulPages == 0)
        #expect(updates.last?.failure?.httpStatus == 503)
    }

    @Test func knownReloadWrapperAndShuffleControlAreRecognizedButUnknownCardIsReported() throws {
        let page = try catalogJSON(#"{"onResponseReceivedActions":[{"reloadContinuationItemsCommand":{"continuationItems":[{"musicResponsiveListItemRenderer":{"navigationEndpoint":{"watchPlaylistEndpoint":{"playlistId":"MLCT"}},"thumbnail":{"musicIconBadgeRenderer":{"icon":{"iconType":"MUSIC_SHUFFLE"}}}}},{"musicTwoRowItemRenderer":{"title":{"simpleText":"Generated"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLRDCLAKgenerated"}}}},{"newServiceRenderer":{"token":"fixture-private-token"}}]}}]}"#)
        let result = AccountPages.playlistCatalogPage(page)
        #expect(result.playlists.map(\.id) == ["RDCLAKgenerated"])
        #expect(result.systemCards == 1)
        #expect(result.issues == [.unrecognizedEntries(1)])
        #expect(result.unknownRendererTypes == ["newServiceRenderer"])
    }

    @Test func catalogDiagnosticsAreBoundedAndScopedWithoutDiscardingLastSuccess() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = folder.appending(path: "first"), second = folder.appending(path: "second")
        let journal = CloudPlaylistJournal()
        let start = Date(timeIntervalSince1970: 1000)
        let success = CloudPlaylistCatalogAttempt(startedAt: start, completedAt: start, outcome: .complete,
            account: .signedIn, usedCache: false, elapsedSeconds: 0.1, diagnostics: .init(successfulPages: 2))
        try await journal.recordCatalogAttempt(success, in: first)
        for offset in 1...22 {
            let later = start.addingTimeInterval(Double(offset))
            var details = CloudPlaylistCatalogDiagnostics(successfulPages: 1)
            details.recordFailure(CloudPlaylistCatalogFailure(kind: .rateLimit, httpStatus: 429, retryAt: later), page: 2)
            try await journal.recordCatalogAttempt(.init(startedAt: later, completedAt: later,
                outcome: .partial, account: .signedIn, usedCache: true, elapsedSeconds: 0.2, diagnostics: details), in: first)
        }
        let restored = await CloudPlaylistJournal().loadCatalogHistory(in: first)
        #expect(restored.attempts.count == 20)
        #expect(restored.lastSuccess?.id == success.id)
        #expect(restored.lastPartial?.diagnostics.failedPage == 2)
        #expect(restored.lastFailure?.failure?.httpStatus == 429)
        let other = await journal.loadCatalogHistory(in: second)
        #expect(other.attempts.isEmpty)
        let persisted = String(decoding: try JSONEncoder().encode(restored), as: UTF8.self)
        #expect(!persisted.contains("fixture-private-token"))
        #expect(!persisted.contains("Authorization"))
        let retryAt = start.addingTimeInterval(60)
        #expect(CloudPlaylistCachePolicy.catalog.decision(fetchedAt: nil, failedAt: start, force: true,
            isInFlight: false, serverRetryAt: retryAt, now: start) == .useCache)
        #expect(CloudPlaylistCachePolicy.catalog.decision(fetchedAt: nil, failedAt: start, force: true,
            isInFlight: false, serverRetryAt: retryAt, now: retryAt) == .fetch)
    }

    @Test func cancellationNeverPublishesAnOldPartialResult() async throws {
        let fixture = CatalogPageFixture(pages: ["first": .init(playlists: [catalogPlaylist("a")], continuation: "two")], failure: "two", cancellation: true)
        await #expect(throws: CancellationError.self) { try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) } }
    }

    @Test func expiredAuthorizationIsNotConvertedIntoSuccessWithPartialCards() async throws {
        let fixture = CatalogPageFixture(pages: ["first": .init(playlists: [catalogPlaylist("a")], continuation: "two")],
                                         failure: "two", failureError: .signedOut)
        await #expect(throws: MusicError.signedOut) { try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) } }
    }

    @Test func catalogCompatibilityDoesNotRelaxSongReadbackRequirements() throws {
        let tracks = try catalogJSON(#"{"musicPlaylistShelfRenderer":{"contents":[{"musicResponsiveListItemRenderer":{"playlistItemData":{"videoId":"a","playlistSetVideoId":"set-a"},"flexColumns":[{"musicResponsiveListItemFlexColumnRenderer":{"text":{"runs":[{"text":"Track"}]}}}]}},{"unknownTrackRenderer":{"videoId":"b"}}]}}"#)
        #expect(throws: CloudPlaylistError.incompleteResponse) { try CloudPlaylistPages.rows(tracks, startingAt: 0) }
        let catalog = try catalogJSON(#"{"gridRenderer":{"items":[{"musicTwoRowItemRenderer":{"title":{"simpleText":"Known"},"navigationEndpoint":{"browseEndpoint":{"browseId":"VLPLknown"}}}}]}}"#)
        #expect(AccountPages.playlistCatalogPage(catalog).playlists.count == 1)
        #expect(throws: CloudPlaylistError.incompleteResponse) { try CloudPlaylistPages.rows(catalog, startingAt: 0) }
    }

    @Test func repeatedCursorStopsWithoutDiscardingTheDirectory() async throws {
        let fixture = CatalogPageFixture(pages: [
            "first": .init(playlists: [catalogPlaylist("a")], continuation: "two"),
            "two": .init(playlists: [catalogPlaylist("b")], continuation: "two"),
        ])
        let result = try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) }
        #expect(result.playlists.map(\.id) == ["a", "b"])
        #expect(result.issues == [.repeatedContinuation])
        #expect(await fixture.calls.count == 2)
    }

    @Test func pageLimitReturnsPartialProgressRatherThanAnApparentlyFullList() async throws {
        let fixture = CatalogPageFixture(pages: ["first": .init(playlists: [catalogPlaylist("a")], continuation: "two")])
        let result = try await CloudPlaylistCatalogLoader.load(limits: .init(maxPages: 1, maxPlaylists: 100)) { try await fixture.fetch($0) }
        #expect(result.playlists.map(\.id) == ["a"])
        #expect(result.issues == [.pageLimitReached])
    }

    @Test func playlistLimitDoesNotPretendThatRemainingCardsWereDeleted() async throws {
        let fixture = CatalogPageFixture(pages: ["first": .init(playlists: [catalogPlaylist("a"), catalogPlaylist("b")], continuation: nil)])
        let result = try await CloudPlaylistCatalogLoader.load(limits: .init(maxPages: 10, maxPlaylists: 1)) { try await fixture.fetch($0) }
        #expect(result.playlists.map(\.id) == ["a"])
        #expect(result.issues == [.playlistLimitReached])
    }

    @Test func partialDirectoryDoesNotRemoveEntriesFromTheCompleteCache() {
        let previous = [catalogPlaylist("a", title: "Old title"), catalogPlaylist("b")]
        let result = CloudPlaylistCatalogResult(playlists: [catalogPlaylist("a", title: "New title"), catalogPlaylist("c")], issues: [.unrecognizedEntries(1)])
        let display = result.mergingForDisplay(previous: previous)
        #expect(display.map(\.id) == ["a", "c", "b"])
        #expect(display.first?.title == "New title")
        #expect(previous.first?.title == "Old title")
        #expect(!result.isComplete)
    }

    @Test func confirmedEmptyDirectoryCanReplaceTheOldCache() async throws {
        let fixture = CatalogPageFixture(pages: ["first": .init(playlists: [], continuation: nil)])
        let result = try await CloudPlaylistCatalogLoader.load { try await fixture.fetch($0) }
        #expect(result.isComplete)
        #expect(result.mergingForDisplay(previous: [catalogPlaylist("old")]).isEmpty)
        #expect(result.displayMessage == nil)
    }
}
