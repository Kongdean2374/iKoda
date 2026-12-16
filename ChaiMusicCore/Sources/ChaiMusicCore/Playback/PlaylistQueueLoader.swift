import Foundation

/// Collects playlist metadata independently of a scrolling view. Playback and shuffling can
/// begin only after `isComplete`, so every playable occurrence can be selected as the first song.
/// This does not resolve or download audio; the player's existing two-item pipeline still does that.
public enum PlaylistQueueLoader {
    public struct Page: Sendable {
        public var songs: [Song]
        public var continuation: String?
        public var unavailable: [UnavailablePlaylistOccurrence]
        public var sourceOccurrenceIDs: Set<String>
        public var playableSourceIDs: [String?]?
        public var expectedCount: Int?
        public var title: String?
        public var occurrenceCount: Int { songs.count + unavailable.count }

        public init(songs: [Song], continuation: String?, unavailable: [UnavailablePlaylistOccurrence] = [],
                    sourceOccurrenceIDs: Set<String> = [], playableSourceIDs: [String?]? = nil,
                    expectedCount: Int? = nil, title: String? = nil) {
            self.songs = songs
            self.continuation = continuation?.isEmpty == true ? nil : continuation
            self.unavailable = unavailable
            self.sourceOccurrenceIDs = sourceOccurrenceIDs
            self.playableSourceIDs = playableSourceIDs
            self.expectedCount = expectedCount
            self.title = title
        }

        fileprivate var alignedSourceIDs: [String?] {
            if let playableSourceIDs, playableSourceIDs.count == songs.count { return playableSourceIDs }
            return Array(repeating: nil, count: songs.count)
        }

    }

    public struct Limits: Sendable {
        public var maxPages: Int
        public var maxSongs: Int

        /// Explicit safety bounds. Exceeding either fails preparation rather than silently
        /// starting a truncated collection. These bounds are not an API page-size assumption.
        public init(maxPages: Int = 200, maxSongs: Int = 20_000) {
            self.maxPages = maxPages
            self.maxSongs = maxSongs
        }
    }

    /// A successful-page boundary, kept by Player while a request is active or awaits Retry.
    /// Tokens stay in memory and must not be included in diagnostics. The source playlist and
    /// request generation belong to the caller; a checkpoint is never reused for another source.
    public struct Checkpoint: Sendable {
        public fileprivate(set) var songs: [Song] = []
        public fileprivate(set) var continuation: String?
        public fileprivate(set) var pagesLoaded = 0
        public fileprivate(set) var hasFirstPage = false
        public fileprivate(set) var unavailable: [UnavailablePlaylistOccurrence] = []
        public fileprivate(set) var expectedCount: Int?
        public fileprivate(set) var title: String?
        public fileprivate(set) var sourceOccurrenceIDs: Set<String> = []
        fileprivate var playableSourceIDs: [String?] = []
        fileprivate var completedTokens: Set<String> = []

        public init() {}

        /// Seed with the source's first page, or its complete ordered prefix and matching
        /// continuation after browsing. Never use filtered or reordered viewport rows. Pass the
        /// successfully consumed continuation tokens when available so cycles into the browsed
        /// prefix and the full page budget are checked. Without that history, the prefix counts
        /// as one known batch; its entire song count is always checked against limits.
        public init(firstPage: Page, completedTokens: Set<String> = [], verifiedPageCount: Int? = nil) {
            songs = firstPage.songs
            unavailable = firstPage.unavailable
            expectedCount = firstPage.expectedCount
            title = firstPage.title
            sourceOccurrenceIDs = firstPage.sourceOccurrenceIDs
            playableSourceIDs = firstPage.alignedSourceIDs
            continuation = firstPage.continuation?.isEmpty == true ? nil : firstPage.continuation
            self.completedTokens = completedTokens
            pagesLoaded = max(1 + completedTokens.count, verifiedPageCount ?? 1)
            hasFirstPage = true
        }

        public var occurrenceCount: Int { songs.count + unavailable.count }
        public var isComplete: Bool {
            hasFirstPage && continuation == nil && (expectedCount.map { $0 == occurrenceCount } ?? true)
        }

        public func source(playlistID: String?) -> PlaybackSession.Source {
            var source = PlaybackSession.Source(playlistID: playlistID, title: title, expectedCount: expectedCount,
                                                pageCount: pagesLoaded, unavailable: unavailable)
            source.sourceRows = playableSourceIDs
            return source
        }

        public mutating func append(_ page: Page, requestedToken: String, limits: Limits = .init()) throws {
            guard hasFirstPage, continuation == requestedToken else { throw LoadingError.invalidCheckpoint }
            guard pagesLoaded < limits.maxPages else { throw LoadingError.pageLimitExceeded(limits.maxPages) }
            try accept(page, requestedToken: requestedToken, limits: limits)
        }

        fileprivate mutating func accept(_ page: Page, requestedToken: String?, limits: Limits) throws {
            if let next = page.continuation, next == requestedToken || completedTokens.contains(next) {
                throw LoadingError.repeatedContinuation
            }
            guard page.occurrenceCount <= limits.maxSongs - occurrenceCount else {
                throw LoadingError.songLimitExceeded(limits.maxSongs)
            }
            guard sourceOccurrenceIDs.isDisjoint(with: page.sourceOccurrenceIDs) else {
                throw LoadingError.duplicateSourceOccurrence
            }
            let expected = expectedCount ?? page.expectedCount
            let loaded = occurrenceCount + page.occurrenceCount
            if let expected, page.continuation == nil, expected != loaded {
                throw LoadingError.sourceCountMismatch(expected: expected, loaded: loaded)
            }
            let offset = occurrenceCount
            unavailable += page.unavailable.map {
                .init(videoID: $0.videoID, title: $0.title, sourceOccurrenceID: $0.sourceOccurrenceID,
                      sourceIndex: $0.sourceIndex.map { $0 + offset })
            }
            songs += page.songs
            playableSourceIDs += page.alignedSourceIDs
            sourceOccurrenceIDs.formUnion(page.sourceOccurrenceIDs)
            expectedCount = expected
            title = title ?? page.title
            continuation = page.continuation
            pagesLoaded += 1
            hasFirstPage = true
            if let requestedToken { completedTokens.insert(requestedToken) }
        }
        /// A browser that adopts this successful prefix must also adopt its cycle history.
        public var completedPageTokens: Set<String> { completedTokens }
    }

    public enum LoadingError: Error, Equatable, Sendable, LocalizedError {
        case repeatedContinuation
        case pageLimitExceeded(Int)
        case songLimitExceeded(Int)
        case invalidCheckpoint
        case invalidLimits
        case unrecognizedPage
        case duplicateSourceOccurrence
        case sourceCountMismatch(expected: Int, loaded: Int)

        public var errorDescription: String? {
            switch self {
            case .repeatedContinuation:
                NSLocalizedString("YouTube returned a repeated playlist page. The complete playlist could not be prepared.", bundle: ChaiMusicLocalization.bundle, comment: "")
            case .pageLimitExceeded(let limit):
                String(format: NSLocalizedString("This playlist exceeds the safe limit of %lld pages. No partial queue was started.", bundle: ChaiMusicLocalization.bundle, comment: ""), Int64(limit))
            case .songLimitExceeded(let limit):
                String(format: NSLocalizedString("This playlist exceeds the safe limit of %lld songs. No partial queue was started.", bundle: ChaiMusicLocalization.bundle, comment: ""), Int64(limit))
            case .unrecognizedPage:
                NSLocalizedString("YouTube returned an unrecognized playlist page.", bundle: ChaiMusicLocalization.bundle, comment: "")
            case .duplicateSourceOccurrence:
                NSLocalizedString("YouTube repeated a playlist entry across pages.", bundle: ChaiMusicLocalization.bundle, comment: "")
            case .sourceCountMismatch(let expected, let loaded):
                String(format: NSLocalizedString("The playlist reports %lld entries, but %lld were returned.", bundle: ChaiMusicLocalization.bundle, comment: ""),
                       Int64(expected), Int64(loaded))
            case .invalidCheckpoint, .invalidLimits:
                NSLocalizedString("The playlist preparation state is invalid. Start loading the playlist again.", bundle: ChaiMusicLocalization.bundle, comment: "")
            }
        }
    }

    /// Sequentially follows every continuation, including empty pages with a valid next token.
    /// `didLoadPage` receives only validated committed pages. If fetching fails, the caller can
    /// retry from its latest checkpoint: the failed token is fetched again, earlier pages are not.
    /// Neither successful duplicate song IDs nor repeated song occurrences are deduplicated.
    public static func load(
        from checkpoint: Checkpoint = .init(),
        limits: Limits = .init(),
        fetchFirst: @Sendable () async throws -> Page,
        fetchMore: @Sendable (String) async throws -> Page,
        didLoadPage: @Sendable (Checkpoint) async -> Void = { _ in }
    ) async throws -> Checkpoint {
        try Task.checkCancellation()
        guard limits.maxPages > 0, limits.maxSongs > 0 else { throw LoadingError.invalidLimits }
        try validate(checkpoint, limits: limits)
        var state = checkpoint
        while !state.isComplete {
            try Task.checkCancellation()
            // Refuse before issuing another request once the page budget is exhausted.
            guard state.pagesLoaded < limits.maxPages else { throw LoadingError.pageLimitExceeded(limits.maxPages) }
            let requestedToken = state.hasFirstPage ? state.continuation : nil
            if let requestedToken, state.completedTokens.contains(requestedToken) {
                throw LoadingError.repeatedContinuation
            }
            let page: Page
            do {
                if let requestedToken { page = try await fetchMore(requestedToken) }
                else { page = try await fetchFirst() }
            } catch {
                // Some URL loading implementations report cancellation as URLError.cancelled.
                // The task's cancellation must still propagate as CancellationError to Player.
                try Task.checkCancellation()
                throw error
            }
            try Task.checkCancellation()
            // Accept the entire page only after validating the cursor and source rows.
            try state.accept(page, requestedToken: requestedToken, limits: limits)
            await didLoadPage(state)
            try Task.checkCancellation()
        }
        return state
    }

    private static func validate(_ checkpoint: Checkpoint, limits: Limits) throws {
        guard checkpoint.pagesLoaded >= 0,
              checkpoint.hasFirstPage == (checkpoint.pagesLoaded > 0),
              checkpoint.hasFirstPage || (checkpoint.songs.isEmpty && checkpoint.continuation == nil && checkpoint.completedTokens.isEmpty)
        else { throw LoadingError.invalidCheckpoint }
        guard checkpoint.pagesLoaded <= limits.maxPages else { throw LoadingError.pageLimitExceeded(limits.maxPages) }
        guard checkpoint.occurrenceCount <= limits.maxSongs else { throw LoadingError.songLimitExceeded(limits.maxSongs) }
        if checkpoint.hasFirstPage, checkpoint.continuation == nil, let expected = checkpoint.expectedCount,
           checkpoint.occurrenceCount != expected {
            throw LoadingError.sourceCountMismatch(expected: expected, loaded: checkpoint.occurrenceCount)
        }
        if let token = checkpoint.continuation, checkpoint.completedTokens.contains(token) {
            throw LoadingError.repeatedContinuation
        }
    }
}

public struct PlaylistLoadReport: Equatable, Sendable {
    public enum Failure: String, Sendable {
        case request, unrecognizedPage, repeatedPage, occurrence, countMismatch, limit, invalidState
    }

    public let sourceID: String?
    public let title: String?
    public let pages: Int
    public let playable: Int
    public let unavailable: Int
    public private(set) var expected: Int?
    public let hasNextPage: Bool
    public let retries: Int
    public private(set) var failure: Failure?
    public private(set) var returnedCount: Int?

    init(checkpoint: PlaylistQueueLoader.Checkpoint, id: String?, retries: Int) {
        sourceID = id
        title = checkpoint.title
        pages = checkpoint.pagesLoaded
        playable = checkpoint.songs.count
        unavailable = checkpoint.unavailable.count
        expected = checkpoint.expectedCount
        hasNextPage = checkpoint.continuation != nil
        self.retries = retries
    }

    mutating func record(_ error: Error) {
        switch error as? PlaylistQueueLoader.LoadingError {
        case .unrecognizedPage: failure = .unrecognizedPage
        case .duplicateSourceOccurrence: failure = .occurrence
        case .repeatedContinuation: failure = .repeatedPage
        case .sourceCountMismatch(let wanted, let loaded):
            failure = .countMismatch
            expected = wanted
            returnedCount = loaded
        case .pageLimitExceeded, .songLimitExceeded: failure = .limit
        case .invalidCheckpoint, .invalidLimits: failure = .invalidState
        case nil: failure = .request
        }
    }
}
