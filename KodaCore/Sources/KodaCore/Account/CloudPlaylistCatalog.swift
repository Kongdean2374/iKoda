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

public struct CloudPlaylistCatalogDiagnostics: Sendable, Equatable {
    public internal(set) var successfulPages = 0
    public internal(set) var failedPages = 0
    public internal(set) var retries = 0
    public internal(set) var recognizedCards = 0
    public internal(set) var podcastCards = 0
    public internal(set) var systemCards = 0
    public internal(set) var unknownCards = 0
    public internal(set) var hasNextPage = false

    public init() {}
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
        return issues.first?.localizedDescription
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
}

enum CloudPlaylistCatalogLoader {
    struct Limits: Sendable {
        var maxPages = 80
        var maxPlaylists = 5_000
    }

    /// One traversal, even when an unfamiliar control/card is encountered. Known
    /// cursors are followed; a late failure returns what was read with partial status.
    static func load(limits: Limits = .init(), retryNetworkError: Bool = false,
                     fetch: @Sendable (String?) async throws -> CloudPlaylistCatalogPage) async throws -> CloudPlaylistCatalogResult {
        var playlists: [PlaylistSummary] = []
        var knownIDs = Set<String>()
        var issues: [CloudPlaylistCatalogIssue] = []
        var cursor: String?
        var seenCursors = Set<String>()
        var diagnostics = CloudPlaylistCatalogDiagnostics()
        func result() -> CloudPlaylistCatalogResult {
            .init(playlists: playlists, issues: issues, diagnostics: diagnostics)
        }
        guard limits.maxPages > 0, limits.maxPlaylists > 0 else {
            return .init(playlists: [], issues: [.pageLimitReached])
        }
        for pageNumber in 0..<limits.maxPages {
            try Task.checkCancellation()
            let page: CloudPlaylistCatalogPage
            do {
                do { page = try await fetch(cursor) }
                catch where mayRetry(error, retryNetworkError: retryNetworkError) {
                    try Task.checkCancellation()
                    diagnostics.retries += 1
                    try await Task.sleep(for: .milliseconds(350))
                    page = try await fetch(cursor)
                }
            }
            catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                if let musicError = error as? MusicError, case .signedOut = musicError { throw error }
                guard pageNumber > 0 else { throw error }
                issues.append(.pageRequestFailed)
                diagnostics.failedPages += 1
                return result()
            }
            try Task.checkCancellation()
            issues += page.issues
            diagnostics.successfulPages += 1
            diagnostics.recognizedCards += page.playlists.count
            diagnostics.podcastCards += page.podcastCards
            diagnostics.systemCards += page.systemCards
            for issue in page.issues {
                if case .unrecognizedEntries(let count) = issue { diagnostics.unknownCards += count }
            }
            diagnostics.hasNextPage = page.continuation != nil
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
                return result()
            }
            cursor = next
        }
        issues.append(.pageLimitReached)
        return result()
    }
    private static func mayRetry(_ error: Error, retryNetworkError: Bool) -> Bool {
        if let network = error as? URLError { return [.timedOut, .networkConnectionLost].contains(network.code) }
        guard retryNetworkError, let music = error as? MusicError else { return false }
        if case .network = music { return true }
        return false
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
        return NSLocalizedString(key, bundle: KodaLocalization.bundle, comment: "")
    }
}
