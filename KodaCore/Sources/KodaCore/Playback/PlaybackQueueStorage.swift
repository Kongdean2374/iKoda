import Foundation

public struct PlaybackStorageDiagnostics: Sendable, Equatable {
    public enum Restore: String, Sendable { case none, primary, backup, migrated, unreadable }
    public enum Failure: String, Sendable { case encoding, write, positionWrite }

    public internal(set) var restore: Restore = .none
    public internal(set) var restoredCount: Int?
    public internal(set) var restoredFingerprint: String?
    public internal(set) var backupAvailable = false
    public internal(set) var pending = false
    public internal(set) var structureSavedAt: Date?
    public internal(set) var positionSavedAt: Date?
    public internal(set) var failure: Failure?
    public internal(set) var milliseconds: Double?
    public internal(set) var bytes: Int?
    public internal(set) var revision: UUID?
    public internal(set) var recoveryUsedBackup = false
    public let schemaVersion = PlaybackQueueSnapshot.currentSchema
}

struct PlaybackQueueSnapshot: Codable, Sendable {
    static let currentSchema = 3
    var queue: PlayQueue
    var position: TimeInterval
    var smartHistory: SmartShuffleHistory
    var wasPlaying: Bool
    var schemaVersion = Self.currentSchema
    var revision: UUID?
    var savedAt: Date?
    var currentOccurrenceID: UUID?
    var orderFingerprint: String?

    init(queue: PlayQueue, position: TimeInterval, smartHistory: SmartShuffleHistory,
         wasPlaying: Bool, revision: UUID, savedAt: Date) {
        self.queue = queue
        self.position = position.isFinite ? max(0, position) : 0
        self.smartHistory = smartHistory
        self.wasPlaying = wasPlaying
        self.revision = revision
        self.savedAt = savedAt
        currentOccurrenceID = queue.current?.id
        orderFingerprint = queue.orderFingerprint
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        queue = try c.decode(PlayQueue.self, forKey: .queue)
        let value = try c.decodeIfPresent(TimeInterval.self, forKey: .position) ?? 0
        position = value.isFinite ? max(0, value) : 0
        smartHistory = try c.decodeIfPresent(SmartShuffleHistory.self, forKey: .smartHistory) ?? .init()
        wasPlaying = try c.decodeIfPresent(Bool.self, forKey: .wasPlaying) ?? false
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        revision = try c.decodeIfPresent(UUID.self, forKey: .revision)
        savedAt = try c.decodeIfPresent(Date.self, forKey: .savedAt)
        currentOccurrenceID = try c.decodeIfPresent(UUID.self, forKey: .currentOccurrenceID)
        orderFingerprint = try c.decodeIfPresent(String.self, forKey: .orderFingerprint)
        guard (1...Self.currentSchema).contains(schemaVersion),
              schemaVersion < Self.currentSchema || (revision != nil && savedAt != nil
                  && currentOccurrenceID == queue.current?.id && orderFingerprint == queue.orderFingerprint) else {
            throw DecodingError.dataCorruptedError(forKey: .schemaVersion, in: c, debugDescription: "Invalid queue schema")
        }
    }

    static func decode(_ data: Data) throws -> Self {
        try JSONDecoder().decode(Self.self, from: data)
    }

    static func validate(_ data: Data) throws { _ = try decode(data) }

    static func read(_ file: URL?) -> Self? {
        guard let file, let data = try? Data(contentsOf: file) else { return nil }
        return try? decode(data)
    }
}

struct PlaybackPositionCheckpoint: Codable, Sendable {
    let revision: UUID
    let sessionID: UUID?
    let cycleID: UUID?
    let occurrenceID: UUID
    let seconds: TimeInterval
    let wasPlaying: Bool
    let savedAt: Date

    func matches(_ snapshot: PlaybackQueueSnapshot) -> Bool {
        revision == snapshot.revision && sessionID == snapshot.queue.session?.id
            && cycleID == snapshot.queue.session?.cycleID && occurrenceID == snapshot.queue.current?.id
            && seconds.isFinite && seconds >= 0 && savedAt >= (snapshot.savedAt ?? .distantPast)
    }
}
