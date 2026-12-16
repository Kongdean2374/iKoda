import Foundation

/// Display diagnostics, never permission evidence or proof that a remote item was removed.
public enum CloudPlaylistCatalogIssue: Codable, Equatable, Sendable {
    case unrecognizedPage
    case unrecognizedEntries(Int)
    case invalidContinuation
    case repeatedContinuation
    case pageLimitReached
    case playlistLimitReached
    case pageRequestFailed
}

public struct CloudPlaylistCatalogFailure: Error, Sendable, Codable, Equatable {
    public enum Kind: String, Codable, Sendable { case network, http, authentication, rateLimit, unreadable, unknown }
    public var kind: Kind
    public var httpStatus: Int?
    public var retryAt: Date?

    public init(kind: Kind, httpStatus: Int? = nil, retryAt: Date? = nil) {
        self.kind = kind
        self.httpStatus = httpStatus
        self.retryAt = retryAt
    }

    public static func classify(_ error: Error) -> Self {
        if let failure = error as? Self { return failure }
        if error is URLError { return .init(kind: .network) }
        switch error as? MusicError {
        case .network: return .init(kind: .network)
        case .signedOut: return .init(kind: .authentication)
        case .rateLimited: return .init(kind: .rateLimit, httpStatus: 429, retryAt: Date().addingTimeInterval(60))
        case .badResponse(let status): return .init(kind: .http, httpStatus: status)
        default: return .init(kind: (error as? CloudPlaylistError) == .incompleteResponse ? .unreadable : .unknown)
        }
    }
}

extension CloudPlaylistCatalogFailure: LocalizedError {
    public var errorDescription: String? {
        let key: String = switch kind {
        case .network: "Cloud playlist network request failed."
        case .http: "YouTube returned a cloud playlist HTTP error."
        case .authentication: "YouTube could not verify this cloud playlist session."
        case .rateLimit: "YouTube is limiting cloud playlist requests."
        case .unreadable: "YouTube returned an unrecognized cloud playlist page."
        case .unknown: "A cloud playlist page could not be retrieved."
        }
        return NSLocalizedString(key, bundle: ChaiMusicLocalization.bundle, comment: "")
    }
}

public struct CloudPlaylistCatalogPageFormat: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case missingContainer, invalidContainer }
    public internal(set) var page: Int?
    public let kind: Kind
    public let rendererTypes: [String]
    public internal(set) var rowFieldShapes: [String]? = nil
}

public struct CloudPlaylistCatalogDiagnostics: Codable, Sendable, Equatable {
    public internal(set) var successfulPages = 0
    public internal(set) var failedPages = 0
    public internal(set) var retries = 0
    public internal(set) var recognizedCards = 0
    public internal(set) var podcastCards = 0
    public internal(set) var systemCards = 0
    public internal(set) var unknownCards = 0
    public internal(set) var hasNextPage = false
    public internal(set) var currentPage: Int?
    public internal(set) var failedPage: Int?
    public internal(set) var cursorIsValid: Bool?
    public internal(set) var unknownRendererTypes: [String] = []
    /// Nil in reports created before page-format diagnostics were introduced.
    public internal(set) var pageFormats: [CloudPlaylistCatalogPageFormat]?
    public internal(set) var failure: CloudPlaylistCatalogFailure?

    public init(successfulPages: Int = 0) {
        self.successfulPages = max(0, successfulPages)
    }

    public mutating func recordFailure(_ error: Error, page: Int?) {
        failure = .classify(error)
        if let page {
            currentPage = page
            failedPage = page
            failedPages = 1
        }
    }
}

/// An account-scoped diagnostic record. No request payload, credentials,
/// continuation values, or arbitrary error descriptions are persisted.
public struct CloudPlaylistCatalogAttempt: Identifiable, Codable, Equatable, Sendable {
    public enum Outcome: String, Codable, Sendable { case complete, partial, failed }
    public enum Account: String, Codable, Sendable { case signedIn, signedOut, expired }
    public let id: UUID
    public let startedAt: Date
    public let completedAt: Date
    public let outcome: Outcome
    public let account: Account
    public let usedCache: Bool
    public let elapsedSeconds: TimeInterval
    public let diagnostics: CloudPlaylistCatalogDiagnostics
    public let issues: [CloudPlaylistCatalogIssue]
    public let failure: CloudPlaylistCatalogFailure?

    public init(id: UUID = UUID(), startedAt: Date, completedAt: Date = Date(), outcome: Outcome,
                account: Account, usedCache: Bool, elapsedSeconds: TimeInterval,
                diagnostics: CloudPlaylistCatalogDiagnostics, issues: [CloudPlaylistCatalogIssue] = [],
                failure: CloudPlaylistCatalogFailure? = nil) {
        self.id = id
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.outcome = outcome
        self.account = account
        self.usedCache = usedCache
        self.elapsedSeconds = elapsedSeconds
        self.diagnostics = diagnostics
        self.issues = Array(issues.prefix(32))
        self.failure = failure ?? diagnostics.failure
    }
}

public struct CloudPlaylistCatalogHistory: Codable, Equatable, Sendable {
    public private(set) var attempts: [CloudPlaylistCatalogAttempt] = []
    public private(set) var lastSuccess: CloudPlaylistCatalogAttempt?
    public private(set) var lastPartial: CloudPlaylistCatalogAttempt?
    public private(set) var lastFailure: CloudPlaylistCatalogAttempt?

    public init() {}

    public mutating func record(_ attempt: CloudPlaylistCatalogAttempt) {
        if !attempts.contains(where: { $0.id == attempt.id }) {
            attempts = Array((attempts + [attempt]).sorted { $0.completedAt > $1.completedAt }.prefix(20))
        }
        switch attempt.outcome {
        case .complete:
            if lastSuccess.map({ $0.completedAt <= attempt.completedAt }) ?? true { lastSuccess = attempt }
        case .partial:
            if lastPartial.map({ $0.completedAt <= attempt.completedAt }) ?? true { lastPartial = attempt }
            fallthrough
        case .failed:
            if lastFailure.map({ $0.completedAt <= attempt.completedAt }) ?? true { lastFailure = attempt }
        }
    }
}

/// A directory for browsing. Only a complete result may replace an authoritative
/// cache; partial results may contribute known remote IDs without deleting old ones.
public struct CloudPlaylistCatalogResult: Sendable, Equatable {
    public var playlists: [PlaylistSummary]
    public var issues: [CloudPlaylistCatalogIssue]
    public var fetchedAt: Date
    public var diagnostics: CloudPlaylistCatalogDiagnostics
    public var isComplete: Bool { issues.isEmpty }

    public init(playlists: [PlaylistSummary], issues: [CloudPlaylistCatalogIssue] = [], fetchedAt: Date = Date(),
                diagnostics: CloudPlaylistCatalogDiagnostics = .init()) {
        self.playlists = playlists
        self.issues = issues
        self.fetchedAt = fetchedAt
        self.diagnostics = diagnostics
    }

    public var displayMessage: String? {
        guard !isComplete else { return nil }
        return diagnostics.failure?.localizedDescription ?? issues.first?.localizedDescription
    }

    public var issueDescriptions: [String] { issues.map(\.localizedDescription) }


    /// Keeps stale-but-known cards on a partial refresh, while updating metadata for
    /// IDs successfully read this time. Callers must not treat this merge as synced.
    public func mergingForDisplay(previous: [PlaylistSummary]) -> [PlaylistSummary] {
        let values = isComplete ? playlists : playlists + previous
        var seen = Set<String>()
        return values.filter { seen.insert($0.id).inserted }
    }
}

struct CloudPlaylistCatalogPage: Sendable {
    var playlists: [PlaylistSummary]
    var continuation: String?
    var issues: [CloudPlaylistCatalogIssue] = []
    var podcastCards = 0
    var systemCards = 0
    var unknownRendererTypes: [String] = []
    var pageFormat: CloudPlaylistCatalogPageFormat?
}

enum CloudPlaylistCatalogLoader {
    struct Limits: Sendable {
        var maxPages = 80
        var maxPlaylists = 5_000
    }

    /// One traversal, even when an unfamiliar control/card is encountered. Known
    /// cursors are followed; a late failure returns what was read with partial status.
    static func load(limits: Limits = .init(), retryNetworkError: Bool = false,
                     onProgress: @Sendable (CloudPlaylistCatalogDiagnostics) async -> Void = { _ in },
                     fetch: @Sendable (String?) async throws -> CloudPlaylistCatalogPage) async throws -> CloudPlaylistCatalogResult {
        var playlists: [PlaylistSummary] = []
        var knownIDs = Set<String>()
        var issues: [CloudPlaylistCatalogIssue] = []
        var cursor: String?
        var seenCursors = Set<String>()
        var diagnostics = CloudPlaylistCatalogDiagnostics()
        diagnostics.pageFormats = []
        func result() -> CloudPlaylistCatalogResult {
            .init(playlists: playlists, issues: issues, diagnostics: diagnostics)
        }
        guard limits.maxPages > 0, limits.maxPlaylists > 0 else {
            return .init(playlists: [], issues: [.pageLimitReached])
        }
        for pageNumber in 0..<limits.maxPages {
            try Task.checkCancellation()
            diagnostics.currentPage = pageNumber + 1
            await onProgress(diagnostics)
            let page: CloudPlaylistCatalogPage
            do {
                do { page = try await fetch(cursor) }
                catch where mayRetry(error, retryNetworkError: retryNetworkError) {
                    try Task.checkCancellation()
                    diagnostics.retries += 1
                    await onProgress(diagnostics)
                    try await Task.sleep(for: .milliseconds(350))
                    page = try await fetch(cursor)
                }
            }
            catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                diagnostics.recordFailure(error, page: pageNumber + 1)
                await onProgress(diagnostics)
                if diagnostics.failure?.kind == .authentication || pageNumber == 0 { throw error }
                issues.append(.pageRequestFailed)
                return result()
            }
            try Task.checkCancellation()
            issues += page.issues
            diagnostics.successfulPages += 1
            if var format = page.pageFormat, (diagnostics.pageFormats?.count ?? 0) < 20 {
                format.page = pageNumber + 1
                diagnostics.pageFormats?.append(format)
            }
            diagnostics.recognizedCards += page.playlists.count
            diagnostics.podcastCards += page.podcastCards
            diagnostics.systemCards += page.systemCards
            diagnostics.unknownRendererTypes = Array(Set(diagnostics.unknownRendererTypes + page.unknownRendererTypes)
                .sorted().prefix(20))
            for issue in page.issues {
                if case .unrecognizedEntries(let count) = issue { diagnostics.unknownCards += count }
            }
            diagnostics.hasNextPage = page.continuation != nil
            if page.issues.contains(.invalidContinuation) { diagnostics.cursorIsValid = false }
            else if diagnostics.cursorIsValid == nil, diagnostics.hasNextPage { diagnostics.cursorIsValid = true }
            for playlist in page.playlists where knownIDs.insert(playlist.id).inserted {
                guard playlists.count < limits.maxPlaylists else {
                    issues.append(.playlistLimitReached)
                    return result()
                }
                playlists.append(playlist)
            }
            guard let next = page.continuation else { return result() }
            guard next != cursor, seenCursors.insert(next).inserted else {
                issues.append(.repeatedContinuation)
                diagnostics.cursorIsValid = false
                return result()
            }
            cursor = next
        }
        issues.append(.pageLimitReached)
        return result()
    }
    private static func mayRetry(_ error: Error, retryNetworkError: Bool) -> Bool {
        if let network = error as? URLError { return [.timedOut, .networkConnectionLost].contains(network.code) }
        return retryNetworkError && CloudPlaylistCatalogFailure.classify(error).kind == .network
    }
}

extension CloudPlaylistCatalogIssue: LocalizedError {
    public var errorDescription: String? {
        let key: String
        switch self {
        case .unrecognizedPage: key = "YouTube returned an unrecognized cloud playlist page."
        case .unrecognizedEntries: key = "Some cloud playlist entries could not be identified."
        case .invalidContinuation: key = "The cloud playlist catalog returned invalid pagination."
        case .repeatedContinuation: key = "The cloud playlist catalog repeated a page."
        case .pageLimitReached, .playlistLimitReached: key = "The cloud playlist catalog exceeded its safe loading limit."
        case .pageRequestFailed: key = "A cloud playlist page could not be retrieved."
        }
        return NSLocalizedString(key, bundle: ChaiMusicLocalization.bundle, comment: "")
    }
}
