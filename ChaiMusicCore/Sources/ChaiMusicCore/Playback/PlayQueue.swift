import Foundation

/// One occurrence of a song in the queue. The same song can be queued twice,
/// so anything planned across a suspension (preloading, a retry, a skip)
/// anchors on this id, never on an index or the video id.
public struct QueueItem: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var song: Song

    public init(song: Song, id: UUID = UUID()) {
        self.id = id
        self.song = song
    }
}

public enum RepeatMode: String, Codable, Sendable, CaseIterable {
    case off, all, one

    public var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}

/// The play queue: what plays now, what came before and what comes next.
///
/// `items` is always the order playback follows, so a queue screen draws it
/// as is. Shuffle reorders `items` and remembers the order it replaced; turning
/// shuffle off puts that order back with the current song still current.
public struct PlayQueue: Codable, Sendable, Equatable {
    /// Flow changes this listening queue only. A later ordinary queue restores the
    /// previous repeat preference; the source guard survives cold queue restoration.
    public struct FlowContext: Codable, Sendable, Equatable {
        public var sourceID: String
        public var previousRepeatMode: RepeatMode
    }

    public private(set) var items: [QueueItem] = []
    public private(set) var currentIndex: Int?
    public private(set) var isShuffled = false
    public private(set) var isSmartShuffled = false
    /// Occurrences explicitly placed by the listener are never moved by smart shuffle.
    private var protectedUpcoming: Set<UUID> = []
    public var repeatMode: RepeatMode = .off {
        didSet {
            if repeatMode != oldValue { session?.nextCycle = nil }
        }
    }
    public private(set) var session: PlaybackSession?
    public private(set) var flowContext: FlowContext?
    /// The order before shuffle, by occurrence. Empty while not shuffled.
    private var unshuffledOrder: [UUID] = []
    /// A finite collection remains available for repeat/shuffle after its songs have played.
    /// Radio additions are not retained here, so their old history can still be bounded.
    private var retainedCollectionOccurrenceIDs: Set<UUID> = []
    public static let maximumRetainedCollectionCount = 20_000

    public init() {}

    /// Old queue files have none of the smart-shuffle fields. Decode them without changing
    /// their order, and sanitize invalid indexes/duplicate occurrence IDs before array access.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([QueueItem].self, forKey: .items) ?? []
        var seen: Set<UUID> = []
        let storedSession = try c.decodeIfPresent(PlaybackSession.self, forKey: .session)
        let hasSession = storedSession != nil
        if hasSession {
            guard items.allSatisfy({ seen.insert($0.id).inserted }) else { throw IntegrityError.invalidOccurrences }
        } else {
            items = items.map { item in
                seen.insert(item.id).inserted ? item : QueueItem(song: item.song)
            }
        }
        let savedIndex = try c.decodeIfPresent(Int.self, forKey: .currentIndex)
        if hasSession, savedIndex.map({ items.indices.contains($0) }) != true { throw IntegrityError.invalidCurrent }
        currentIndex = items.isEmpty ? nil : min(max(savedIndex ?? 0, 0), items.count - 1)
        isShuffled = try c.decodeIfPresent(Bool.self, forKey: .isShuffled) ?? false
        isSmartShuffled = try c.decodeIfPresent(Bool.self, forKey: .isSmartShuffled) ?? false
        if isSmartShuffled { isShuffled = true }
        repeatMode = (try c.decodeIfPresent(String.self, forKey: .repeatMode)).flatMap(RepeatMode.init(rawValue:)) ?? .off
        flowContext = try c.decodeIfPresent(FlowContext.self, forKey: .flowContext)
        if items.isEmpty { flowContext = nil }
        unshuffledOrder = try c.decodeIfPresent([UUID].self, forKey: .unshuffledOrder) ?? []
        let available = Set(items.map(\.id))
        var restored: Set<UUID> = []
        unshuffledOrder = unshuffledOrder.filter { available.contains($0) && restored.insert($0).inserted }
        protectedUpcoming = (try c.decodeIfPresent(Set<UUID>.self, forKey: .protectedUpcoming) ?? []).intersection(available)
        let retained: Set<UUID>
        if c.contains(.retainedCollectionOccurrenceIDs) {
            // An explicitly empty set belongs to a newer queue that chose bounded history.
            retained = (try c.decodeIfPresent(Set<UUID>.self, forKey: .retainedCollectionOccurrenceIDs) ?? []).intersection(available)
        } else {
            // An older snapshot cannot identify its source, but every occurrence still in
            // that bounded snapshot is known. Preserve that pool once; later radio additions
            // remain unretained. Songs already removed by an older build cannot be invented.
            retained = items.count <= Self.maximumRetainedCollectionCount ? available : []
        }
        retainedCollectionOccurrenceIDs = hasSession || retained.count <= Self.maximumRetainedCollectionCount ? retained : []
        session = storedSession
        try validateSession()
    }

    public var current: QueueItem? { currentIndex.map { items[$0] } }
    public var isEmpty: Bool { items.isEmpty }

    /// What plays after the current song, in order.
    public var upcoming: ArraySlice<QueueItem> {
        guard let currentIndex else { return items[...] }
        guard let session else { return items[(currentIndex + 1)...] }
        let tail = items[(currentIndex + 1)...].filter { session.outcomes[$0.id] == nil }
        return (tail + items[..<currentIndex].filter {
            retainedCollectionOccurrenceIDs.contains($0.id) && session.outcomes[$0.id] == nil
        })[...]
    }

    /// Lyrics may look into a committed playback plan. Reading a preview must never
    /// simulate a departure or generate a shuffle for a future cycle.
    func lyricsLookahead(pending: ArraySlice<QueueItem>) -> [Song] {
        let candidates: [QueueItem]
        if pending.isEmpty, let plan = session?.nextCycle {
            let prefix = plan.order.prefix(6)
            let ids = Set(prefix)
            let byID = Dictionary(uniqueKeysWithValues: items.lazy.filter { ids.contains($0.id) }.map { ($0.id, $0) })
            candidates = prefix.compactMap { byID[$0] }
        } else {
            candidates = Array(pending.prefix(6))
        }
        var seen = Set(current.map { [$0.song.id] } ?? [])
        return Array(candidates.compactMap { seen.insert($0.song.id).inserted ? $0.song : nil }.prefix(5))
    }

    /// What already played, oldest first.
    public var history: ArraySlice<QueueItem> {
        guard let currentIndex else { return [] }
        return items[..<currentIndex]
    }

    // MARK: Replacing

    /// Play `songs` starting at `startIndex`; shuffled, the start song plays first and the rest follow in random order.
    public mutating func replace(with songs: [Song], startAt startIndex: Int = 0, shuffled: Bool = false) {
        var rng = SystemRandomNumberGenerator()
        replace(with: songs, startAt: startIndex, shuffled: shuffled, using: &rng)
    }

    public mutating func replace<R: RandomNumberGenerator>(with songs: [Song], startAt startIndex: Int, shuffled: Bool, using rng: inout R) {
        restoreRepeatAfterFlow()
        let fresh = songs.map { QueueItem(song: $0) }
        guard !fresh.isEmpty else {
            self = PlayQueue(repeatMode: repeatMode)
            return
        }
        let start = min(max(startIndex, 0), fresh.count - 1)
        items = fresh
        currentIndex = start
        isShuffled = false
        isSmartShuffled = false
        protectedUpcoming = []
        unshuffledOrder = []
        retainedCollectionOccurrenceIDs = []
        session = nil
        if shuffled { setShuffle(true, using: &rng) }
    }

    /// Start a once-through queue from an already prepared, explicitly selected source.
    /// Manual queue edits remain available; automatic radio extension is never allowed.
    @discardableResult
    public mutating func replaceFlow(with songs: [Song], sourceID: String) -> Bool {
        guard !songs.isEmpty, !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        replace(with: songs)
        flowContext = FlowContext(sourceID: sourceID, previousRepeatMode: repeatMode)
        repeatMode = .off
        retainCurrentCollection(source: .init(playlistID: sourceID, kind: .flow))
        return true
    }

    private mutating func restoreRepeatAfterFlow() {
        if let flowContext { repeatMode = flowContext.previousRepeatMode }
        flowContext = nil
    }

    /// Mark a complete, explicitly selected collection before playback trims its history.
    /// The pagination limit also bounds this set; future radio results never grow it.
    public mutating func retainCurrentCollection(source: PlaybackSession.Source = .init()) {
        guard items.count <= Self.maximumRetainedCollectionCount, let currentIndex else { return }
        retainedCollectionOccurrenceIDs = Set(items.map(\.id))
        let order = unshuffledOrder.isEmpty ? items.map(\.id) : unshuffledOrder
        session = PlaybackSession(source: source, order: order, inferred: items[..<currentIndex].map(\.id))
    }

    mutating func migrateSession() {
        guard session == nil, !retainedCollectionOccurrenceIDs.isEmpty, let currentIndex else { return }
        let order = unshuffledOrder.isEmpty ? items.map(\.id) : unshuffledOrder
        session = PlaybackSession(source: .init(), order: order.filter(retainedCollectionOccurrenceIDs.contains),
                                  inferred: items[..<currentIndex].map(\.id), migrated: true)
    }

    enum IntegrityError: Error { case invalidOccurrences, invalidCurrent, invalidCycle }

    func validateSession() throws {
        guard let session else { return }
        let available = Set(items.map(\.id))
        guard available.count == items.count, let currentIndex, items.indices.contains(currentIndex) else {
            throw IntegrityError.invalidCurrent
        }
        let source = Set(session.sourceOrder)
        guard source.count == session.sourceOrder.count, source.isSubset(of: available),
              source.isSubset(of: retainedCollectionOccurrenceIDs),
              Set(session.outcomes.keys).isSubset(of: available),
              session.failedOccurrence.map({ $0 == current?.id }) ?? true else {
            throw IntegrityError.invalidOccurrences
        }
        if let serverIDs = session.serverOccurrenceIDs {
            guard Set(serverIDs.keys).isSubset(of: source), Set(serverIDs.values).count == serverIDs.count else {
                throw IntegrityError.invalidOccurrences
            }
        }
        guard session.cycleNumber > 0, session.manualReplays >= 0 else { throw IntegrityError.invalidCycle }
        if let planned = session.nextCycle {
            let plannedIDs = Set(planned.order)
            guard planned.id != session.cycleID, repeatMode == .all,
                  plannedIDs.count == planned.order.count, plannedIDs == repeatPool,
                  nextPendingIndex() == nil else { throw IntegrityError.invalidCycle }
        }
    }

    public var isSessionOrderValid: Bool { (try? validateSession()) != nil }

    private var repeatPool: Set<UUID> { retainedCollectionOccurrenceIDs }

    private mutating func retainExplicitOccurrences(_ added: [QueueItem]) {
        guard session != nil else { return }
        let space = max(0, Self.maximumRetainedCollectionCount - retainedCollectionOccurrenceIDs.count)
        retainedCollectionOccurrenceIDs.formUnion(added.prefix(space).map(\.id))
    }

    private mutating func changedOrdering(_ reason: PlaybackSession.OrderingReason) {
        session?.nextCycle = nil
        session?.orderingRevision &+= 1
        session?.orderingReason = reason
    }

    public var orderFingerprint: String {
        var hash: UInt64 = 0xcbf29ce484222325
        for item in items {
            withUnsafeBytes(of: item.id.uuid) { bytes in
                for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            }
        }
        return String(hash, radix: 16)
    }

    /// A new shuffled collection has no played history: the tapped song starts first and
    /// every other source occurrence follows, including songs before the tapped index.
    public mutating func replaceSmart(with songs: [Song], startAt index: Int = 0,
                                      settings: SmartShuffleSettings, context: SmartShuffleContext) {
        var rng = SystemRandomNumberGenerator()
        replaceSmart(with: songs, startAt: index, settings: settings, context: context, using: &rng)
    }

    public mutating func replaceSmart<R: RandomNumberGenerator>(with songs: [Song], startAt index: Int,
                                                                settings: SmartShuffleSettings,
                                                                context: SmartShuffleContext, using rng: inout R) {
        replace(with: songs, startAt: index)
        guard let currentIndex else { return }
        unshuffledOrder = items.map(\.id)
        let first = items.remove(at: currentIndex)
        items.insert(first, at: 0)
        self.currentIndex = 0
        isShuffled = true
        setSmartShuffle(true, settings: settings, context: context, using: &rng)
    }

    private init(repeatMode: RepeatMode) {
        self.repeatMode = repeatMode
    }

    public mutating func clear() {
        restoreRepeatAfterFlow()
        self = PlayQueue(repeatMode: repeatMode)
    }

    // MARK: Adding and removing

    /// Insert right after the current song, in the order given.
    public mutating func playNext(_ songs: [Song]) {
        let added = songs.map { QueueItem(song: $0) }
        guard !added.isEmpty else { return }
        guard let currentIndex else {
            append(songs)
            return
        }
        items.insert(contentsOf: added, at: currentIndex + 1)
        protectedUpcoming.formUnion(added.map(\.id))
        retainExplicitOccurrences(added)
        changedOrdering(.queueEdited)
        if isShuffled, let anchor = unshuffledOrder.firstIndex(of: items[currentIndex].id) {
            unshuffledOrder.insert(contentsOf: added.map(\.id), at: anchor + 1)
        }
    }

    /// Add to the end of the queue.
    public mutating func append(_ songs: [Song], protectingOrder: Bool = true) {
        let added = songs.map { QueueItem(song: $0) }
        guard !added.isEmpty else { return }
        items += added
        if protectingOrder {
            protectedUpcoming.formUnion(added.map(\.id))
            retainExplicitOccurrences(added)
            changedOrdering(.queueEdited)
        } else { session?.nextCycle = nil }
        if isShuffled { unshuffledOrder += added.map(\.id) }
        if currentIndex == nil, !items.isEmpty { currentIndex = 0 }
    }

    /// Remove an occurrence. The current song cannot be removed this way; skip it instead.
    @discardableResult
    public mutating func remove(_ id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }), index != currentIndex else { return false }
        items.remove(at: index)
        unshuffledOrder.removeAll { $0 == id }
        protectedUpcoming.remove(id)
        retainedCollectionOccurrenceIDs.remove(id)
        session?.sourceOrder.removeAll { $0 == id }
        session?.serverOccurrenceIDs?[id] = nil
        session?.outcomes[id] = nil
        changedOrdering(.queueEdited)
        if let currentIndex, index < currentIndex { self.currentIndex = currentIndex - 1 }
        return true
    }

    /// Drop everything after the current song.
    public mutating func clearUpcoming() {
        guard let currentIndex else {
            clear()
            return
        }
        let active = items[currentIndex].id
        let dropped = Set(upcoming.map(\.id))
        items.removeAll { dropped.contains($0.id) }
        self.currentIndex = items.firstIndex { $0.id == active }
        session?.sourceOrder.removeAll { dropped.contains($0) }
        for id in dropped { session?.serverOccurrenceIDs?[id] = nil }
        changedOrdering(.queueEdited)
        unshuffledOrder.removeAll { dropped.contains($0) }
        protectedUpcoming.subtract(dropped)
        retainedCollectionOccurrenceIDs.subtract(dropped)
    }

    /// Undo Clear by putting those songs before whatever was queued afterward. Restored
    /// songs are new, manually protected occurrences; equal song IDs are never deduplicated.
    /// Current/history and every occurrence added since Clear remain intact. Keep the
    /// restored finite snapshot through history trimming, just as before it was cleared.
    public mutating func restoreClearedUpcoming(_ songs: [Song]) {
        let insertion = currentIndex.map { $0 + 1 } ?? 0
        playNext(songs)
        let available = max(0, Self.maximumRetainedCollectionCount - retainedCollectionOccurrenceIDs.count)
        let retainedCount = min(songs.count, available)
        if retainedCount > 0 {
            retainedCollectionOccurrenceIDs.formUnion(items[insertion..<(insertion + retainedCount)].map(\.id))
        }
    }

    /// Reorder within the upcoming songs; offsets count from the first upcoming song, as a list of them does.
    public mutating func moveUpcoming(fromOffsets source: IndexSet, toOffset destination: Int) {
        var upcoming = Array(self.upcoming)
        let pending = Set(upcoming.map(\.id))
        let slots = items.indices.filter { pending.contains(items[$0].id) }
        let pivot = slots.firstIndex { $0 > (currentIndex ?? -1) } ?? 0
        let orderedSlots = Array(slots[pivot...]) + Array(slots[..<pivot])
        let valid = source.filter { upcoming.indices.contains($0) }
        guard !valid.isEmpty else { return }
        let moving = valid.map { upcoming[$0] }
        let insertAt = min(max(destination, 0), upcoming.count) - valid.filter { $0 < destination }.count
        for index in valid.reversed() { upcoming.remove(at: index) }
        upcoming.insert(contentsOf: moving, at: insertAt)
        for (slot, item) in zip(orderedSlots, upcoming) { items[slot] = item }
        changedOrdering(.queueEdited)
        // A drag expresses the listener's order for the whole visible list, not just one row.
        protectedUpcoming.formUnion(upcoming.map(\.id))
    }

    /// Bound old radio/history additions while retaining an explicitly selected finite
    /// collection. Removing played collection occurrences would shrink repeat-all and
    /// future shuffle pools, including after restoring queue.json.
    public mutating func trimHistory(keeping: Int) {
        let keeping = max(0, keeping)
        guard let currentIndex, currentIndex > keeping else { return }
        let dropCount = currentIndex - keeping
        let retained = retainedCollectionOccurrenceIDs
        let dropped = Set(items[..<dropCount].lazy.map(\.id).filter { !retained.contains($0) })
        guard !dropped.isEmpty else { return }
        items.removeAll { dropped.contains($0.id) }
        self.currentIndex = currentIndex - dropped.count
        if isShuffled { unshuffledOrder.removeAll { dropped.contains($0) } }
        protectedUpcoming.subtract(dropped)
        for id in dropped { session?.outcomes[id] = nil }
    }

    // MARK: Moving through the queue

    /// Explicit navigation consumes only the departing occurrence. Pending rows
    /// before the selected row remain eligible when forward traversal reaches the end.
    @discardableResult
    public mutating func jump(to id: UUID) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return false }
        if index != currentIndex {
            recordDeparture(.skipped)
            selectExplicitly(index)
        }
        return true
    }

    private mutating func selectExplicitly(_ index: Int) {
        currentIndex = index
        if session?.outcomes[items[index].id] != nil { session?.manualReplays += 1 }
        session?.nextCycle = nil
    }

    private mutating func recordDeparture(_ outcome: PlaybackSession.Outcome) {
        guard session != nil, let id = current?.id else { return }
        if session?.outcomes[id] == nil { session?.outcomes[id] = outcome }
        session?.failedOccurrence = nil
    }

    public mutating func markCurrentFailed() {
        let id = current?.id
        session?.failedOccurrence = id
    }

    public mutating func clearCurrentFailure() {
        if session?.failedOccurrence != nil { session?.failedOccurrence = nil }
    }

    private func nextPendingIndex() -> Int? {
        guard let currentIndex, let session else { return nil }
        return items.indices.dropFirst(currentIndex + 1).first { session.outcomes[items[$0].id] == nil }
            ?? items.indices.prefix(currentIndex).first {
                let id = items[$0].id
                return retainedCollectionOccurrenceIDs.contains(id) && session.outcomes[id] == nil
            }
    }

    /// The index in the current array of the planned next occurrence.
    public func nextIndex(automatic: Bool) -> Int? {
        guard let currentIndex else { return items.isEmpty ? nil : 0 }
        if automatic, repeatMode == .one { return currentIndex }
        if session != nil {
            if let pending = nextPendingIndex() { return pending }
            if repeatMode == .one { return (currentIndex + 1) % items.count }
            if repeatMode == .all {
                if let first = session?.nextCycle?.order.first { return items.firstIndex { $0.id == first } }
                if isShuffled { return nil }
                return items.firstIndex { retainedCollectionOccurrenceIDs.contains($0.id) }
            }
        } else if currentIndex + 1 < items.count {
            return currentIndex + 1
        }
        return repeatMode == .off ? nil : 0
    }

    public func peekNext(automatic: Bool) -> QueueItem? {
        nextIndex(automatic: automatic).map { items[$0] }
    }

    struct NextTarget: Equatable, Sendable {
        let occurrenceID: UUID
        let sessionID: UUID?
        let cycleID: UUID?
        let orderingRevision: UInt64?
    }

    func nextTarget(automatic: Bool) -> NextTarget? {
        guard let item = peekNext(automatic: automatic) else { return nil }
        let cycle: UUID?
        if !(automatic && repeatMode == .one), let planned = session?.nextCycle {
            cycle = planned.id
        } else {
            cycle = session?.cycleID
        }
        return NextTarget(occurrenceID: item.id, sessionID: session?.id, cycleID: cycle,
                          orderingRevision: session?.orderingRevision)
    }

    func isCurrent(_ target: NextTarget) -> Bool {
        current?.id == target.occurrenceID && target.sessionID == session?.id && target.cycleID == session?.cycleID
    }

    /// The audio pipeline calls this before running ahead at the end of the cycle.
    /// Once saved, peeks and cold restores all see the same next occurrence.
    @discardableResult
    public mutating func prepareNextCycle(settings: SmartShuffleSettings = .init(),
                                          context: SmartShuffleContext = .init()) -> Bool {
        var rng = SystemRandomNumberGenerator()
        return prepareNextCycle(settings: settings, context: context, using: &rng)
    }

    @discardableResult
    public mutating func prepareNextCycle<R: RandomNumberGenerator>(settings: SmartShuffleSettings = .init(),
                                                                    context: SmartShuffleContext = .init(),
                                                                    using rng: inout R) -> Bool {
        guard let session, session.nextCycle == nil, let current, repeatMode == .all,
              nextPendingIndex() == nil else { return false }
        let pool = repeatPool
        let candidates = items.filter { pool.contains($0.id) }
        guard !candidates.isEmpty else { return false }
        var ordered = isSmartShuffled
            ? SmartShuffle.order(candidates, after: current.song, settings: settings, context: context, using: &rng)
            : isShuffled ? candidates.shuffled(using: &rng) : candidates
        // Every eligible first position is equally likely for ordinary shuffle.
        if isShuffled, ordered.first?.song.id == current.song.id,
           let alternative = ordered.indices.filter({ ordered[$0].song.id != current.song.id }).randomElement(using: &rng) {
            ordered.swapAt(0, alternative)
        }
        // Preserve the boundary choice while avoiding the previous full order.
        if isShuffled, ordered.count > 2, ordered.elementsEqual(candidates) {
            ordered.swapAt(1, Int.random(in: 2..<ordered.count, using: &rng))
        }
        self.session?.nextCycle = .init(id: UUID(), order: ordered.map(\.id))
        return true
    }

    @discardableResult
    public mutating func advance(automatic: Bool) -> QueueItem? {
        guard session != nil, currentIndex != nil else {
            guard let next = nextIndex(automatic: automatic) else { return nil }
            currentIndex = next
            return items[next]
        }
        if automatic, repeatMode == .one { return current }
        recordDeparture(automatic ? .finished : (session?.failedOccurrence != nil ? .failed : .skipped))
        if let next = nextPendingIndex() {
            currentIndex = next
            return current
        }
        if repeatMode == .one, let next = nextIndex(automatic: false) {
            selectExplicitly(next)
            return current
        }
        guard repeatMode == .all else { return nil }
        prepareNextCycle()
        let nextCycle = session?.nextCycle
        if let nextCycle {
            let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            items = nextCycle.order.compactMap { byID[$0] }
        } else {
            let pool = repeatPool
            let next = items.filter { pool.contains($0.id) }
            guard !next.isEmpty else { return nil }
            items = next
        }
        currentIndex = 0
        session?.outcomes.removeAll(keepingCapacity: true)
        changedOrdering(.cycleCompleted)
        session?.cycleID = nextCycle?.id ?? UUID()
        session?.cycleNumber += 1
        return current
    }

    /// Manual previous keeps the option to replay. Automatic advancement still
    /// uses the pending membership rather than playing every following row again.
    @discardableResult
    public mutating func retreat() -> QueueItem? {
        guard let currentIndex else { return nil }
        if currentIndex > 0 {
            recordDeparture(.skipped)
            selectExplicitly(currentIndex - 1)
        } else if repeatMode != .off, items.count > 1 {
            recordDeparture(.skipped)
            selectExplicitly(items.count - 1)
        }
        return current
    }

    // MARK: Smart shuffle

    public mutating func setSmartShuffle(_ on: Bool, settings: SmartShuffleSettings, context: SmartShuffleContext) {
        var rng = SystemRandomNumberGenerator()
        setSmartShuffle(on, settings: settings, context: context, using: &rng)
    }

    /// Reorders only unprotected upcoming slots. Current/history, occurrence IDs and manually
    /// placed rows remain fixed, so preloading, previous, repeat and AutoMix keep their anchors.
    public mutating func setSmartShuffle<R: RandomNumberGenerator>(_ on: Bool, settings: SmartShuffleSettings,
                                                                  context: SmartShuffleContext, using rng: inout R) {
        guard on != isSmartShuffled else { return }
        if on, !isShuffled { prepareFirstShuffle() }
        let base = (currentIndex ?? -1) + 1
        let slots = shuffleSlots(startingAt: base)
        changedOrdering(.strategyChanged)
        if on {
            let candidates = slots.map { items[$0] }
            let ranked = SmartShuffle.order(candidates, after: current?.song, settings: settings, context: context, using: &rng)
            for (slot, item) in zip(slots, ranked) { items[slot] = item }
            isShuffled = true
            isSmartShuffled = true
        } else {
            if protectedUpcoming.isEmpty {
                // With no manual edits, disabling shuffle restores the collection's original
                // order exactly, as ordinary shuffle does, keeping the same occurrence current.
                let currentID = current?.id
                let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                let known = Set(unshuffledOrder)
                items = unshuffledOrder.compactMap { byID[$0] } + items.filter { !known.contains($0.id) }
                currentIndex = currentID.flatMap { id in items.firstIndex { $0.id == id } }
                isShuffled = false
                isSmartShuffled = false
                unshuffledOrder = []
                return
            }
            let candidates = Dictionary(uniqueKeysWithValues: slots.map { (items[$0].id, items[$0]) })
            var restored = unshuffledOrder.compactMap { candidates[$0] }
            let known = Set(restored.map(\.id))
            restored += slots.map { items[$0] }.filter { !known.contains($0.id) }
            for (slot, item) in zip(slots, restored) { items[slot] = item }
            isShuffled = false
            isSmartShuffled = false
            unshuffledOrder = []
        }
    }

    // MARK: Shuffle

    public mutating func setShuffle(_ on: Bool) {
        var rng = SystemRandomNumberGenerator()
        setShuffle(on, using: &rng)
    }

    /// On: the current song stays current and every other song follows in random order.
    /// Off: the order from before shuffle comes back, songs added meanwhile kept where they were added.
    public mutating func setShuffle<R: RandomNumberGenerator>(_ on: Bool, using rng: inout R) {
        if isSmartShuffled {
            if !on {
                setSmartShuffle(false, settings: SmartShuffleSettings(), context: SmartShuffleContext(), using: &rng)
                return
            }
            // An explicit ordinary-shuffle request retains the original undo order.
            let original = unshuffledOrder
            isSmartShuffled = false
            isShuffled = false
            setShuffle(true, using: &rng)
            unshuffledOrder = original
            return
        }
        guard on != isShuffled else { return }
        if on { prepareFirstShuffle() }
        changedOrdering(.strategyChanged)
        if on {
            guard let currentIndex else {
                items.shuffle(using: &rng)
                isShuffled = true
                return
            }
            if session != nil {
                shufflePending(using: &rng)
                isShuffled = true
                return
            }
            let current = items[currentIndex]
            var rest = items
            rest.remove(at: currentIndex)
            rest.shuffle(using: &rng)
            items = [current] + rest
            self.currentIndex = 0
        } else {
            if session != nil, !protectedUpcoming.isEmpty {
                let slots = shuffleSlots(startingAt: (currentIndex ?? -1) + 1)
                restoreSlots(slots)
                unshuffledOrder = []
                isShuffled = false
                return
            }
            let currentId = current?.id
            let byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            var restored = unshuffledOrder.compactMap { byId[$0] }
            // Anything the shuffled order gained that the old order never saw goes at the end.
            let known = Set(unshuffledOrder)
            restored += items.filter { !known.contains($0.id) }
            items = restored
            currentIndex = currentId.flatMap { id in items.firstIndex { $0.id == id } } ?? (items.isEmpty ? nil : 0)
            unshuffledOrder = []
        }
        isShuffled = on
    }

    private mutating func prepareFirstShuffle() {
        unshuffledOrder = items.map(\.id)
        // Starting a sequential playlist at a later row bypasses its prefix. If shuffle
        // opens before playback advances, those bypassed rows have still never played.
        guard let currentIndex, currentIndex > 0, let session, session.cycleNumber == 1,
              session.orderingReason == .sourceSelected, session.manualReplays == 0,
              session.outcomes.count == currentIndex,
              items.prefix(currentIndex).allSatisfy({ session.outcomes[$0.id] == .inferred }) else { return }
        self.session?.outcomes.removeAll()
        let selected = items.remove(at: currentIndex)
        items.insert(selected, at: 0)
        self.currentIndex = 0
    }

    private func shuffleSlots(startingAt base: Int) -> [Int] {
        guard let session else { return (base..<items.count).filter { !protectedUpcoming.contains(items[$0].id) } }
        return items.indices.filter { index in
            let id = items[index].id
            return index != currentIndex && session.outcomes[id] == nil && !protectedUpcoming.contains(id)
                && (index >= base || retainedCollectionOccurrenceIDs.contains(id))
        }
    }

    private mutating func shufflePending<R: RandomNumberGenerator>(using rng: inout R) {
        let slots = shuffleSlots(startingAt: (currentIndex ?? -1) + 1)
        let reordered = slots.map { items[$0] }.shuffled(using: &rng)
        for (slot, item) in zip(slots, reordered) { items[slot] = item }
    }

    private mutating func restoreSlots(_ slots: [Int]) {
        let candidates = Dictionary(uniqueKeysWithValues: slots.map { (items[$0].id, items[$0]) })
        let restored = unshuffledOrder.compactMap { candidates[$0] }
        let known = Set(restored.map(\.id))
        let remaining = slots.map { items[$0] }.filter { !known.contains($0.id) }
        for (slot, item) in zip(slots, restored + remaining) { items[slot] = item }
    }

    public mutating func reshuffleRemaining(settings: SmartShuffleSettings, context: SmartShuffleContext) {
        guard isShuffled else { return }
        var rng = SystemRandomNumberGenerator()
        if isSmartShuffled {
            let slots = shuffleSlots(startingAt: (currentIndex ?? -1) + 1)
            let ranked = SmartShuffle.order(slots.map { items[$0] }, after: current?.song,
                                            settings: settings, context: context, using: &rng)
            for (slot, item) in zip(slots, ranked) { items[slot] = item }
        } else { shufflePending(using: &rng) }
        changedOrdering(.userReshuffle)
    }

}
