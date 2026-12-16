import Foundation

/// Bookkeeping owned by PlayQueue. QueueItem remains the only stored copy of
/// playable song metadata. The source and prepared cycle refer to those items by ID.
public struct PlaybackSession: Codable, Sendable, Equatable {
    public struct Source: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case collection, cloudPlaylist, localPlaylist, flow }
        public var kind: Kind?
        public var playlistID: String?
        public var title: String?
        public var expectedCount: Int?
        public var pageCount: Int
        public var profileID: UUID?
        var sourceRows: [String?]?
        public var unavailable: [UnavailablePlaylistOccurrence]

        public init(playlistID: String? = nil, title: String? = nil, expectedCount: Int? = nil,
                    pageCount: Int = 0, unavailable: [UnavailablePlaylistOccurrence] = [], kind: Kind? = nil) {
            self.kind = kind ?? (playlistID == nil ? .collection : .cloudPlaylist)
            self.playlistID = playlistID
            self.title = title
            self.expectedCount = expectedCount
            self.pageCount = pageCount
            self.unavailable = unavailable
        }
    }

    public enum OrderingReason: String, Codable, Sendable {
        case sourceSelected, strategyChanged, userReshuffle, queueEdited, cycleCompleted, legacyRestore
    }

    public enum Outcome: String, Codable, Sendable {
        case finished, skipped, failed, inferred
    }

    public struct NextCycle: Codable, Sendable, Equatable {
        public let id: UUID
        public let order: [UUID]
    }

    public let id: UUID
    public let source: Source
    public internal(set) var sourceOrder: [UUID]
    public internal(set) var serverOccurrenceIDs: [UUID: String]?
    public internal(set) var cycleID = UUID()
    public internal(set) var cycleNumber = 1
    public internal(set) var outcomes: [UUID: Outcome]
    public internal(set) var failedOccurrence: UUID?
    public internal(set) var manualReplays = 0
    public internal(set) var nextCycle: NextCycle?
    public internal(set) var orderingReason: OrderingReason
    public internal(set) var orderingRevision: UInt64 = 0
    public let startedAt: Date

    init(source: Source, order: [UUID], inferred: [UUID] = [], migrated: Bool = false) {
        id = UUID()
        var metadata = source
        metadata.sourceRows = nil
        self.source = metadata
        sourceOrder = order
        if let rows = source.sourceRows, rows.count == order.count {
            serverOccurrenceIDs = Dictionary(uniqueKeysWithValues: zip(order, rows).compactMap { occurrence, serverID in
                serverID.map { (occurrence, $0) }
            })
        }
        outcomes = Dictionary(uniqueKeysWithValues: inferred.map { ($0, .inferred) })
        orderingReason = migrated ? .legacyRestore : .sourceSelected
        startedAt = Date()
    }
}

public struct UnavailablePlaylistOccurrence: Codable, Sendable, Equatable {
    public let videoID: String?
    public let title: String
    public let sourceOccurrenceID: String?
    public let sourceIndex: Int?

    public init(videoID: String?, title: String, sourceOccurrenceID: String?, sourceIndex: Int? = nil) {
        self.videoID = videoID
        self.title = title
        self.sourceOccurrenceID = sourceOccurrenceID
        self.sourceIndex = sourceIndex
    }
}
