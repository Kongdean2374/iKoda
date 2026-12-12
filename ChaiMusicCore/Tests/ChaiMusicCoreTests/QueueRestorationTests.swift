import Foundation
import Testing
@testable import ChaiMusicCore

@MainActor
@Suite(.serialized)
struct QueueRestorationTests {
    private func songs(_ count: Int, prefix: String = "collection") -> [Song] {
        (0..<count).map { Song(id: "\(prefix)-\($0)", title: "Song \($0)", artistLine: "Artist", duration: 180) }
    }

    @Test func systemShuffleCommandsDoNotEraseTheSavedSmartPreferenceOrReorderAnActiveCycle() async throws {
        let suite = "chaimusic.shuffle-preference." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let player = Player(music: YouTubeMusic(defaultsSuite: suite), defaults: defaults)
        player.audioSessionActivator = { false }
        player.setSmartShuffle(true)
        let tracks = songs(527)
        #expect(await player.playPlaylist(tracks, continuation: nil, startAt: 398, shuffled: true).value)
        #expect(player.current?.id == "collection-398")
        #expect(player.queue.currentIndex == 0 && player.upcoming.count == 526)
        let order = player.queue.items.map(\.id)
        player.setShuffle(true)
        #expect(player.queue.items.map(\.id) == order)
        #expect(player.isSmartShuffled)
        player.setShuffle(false)
        #expect(!player.isShuffled)
        #expect(player.smartShuffleSettings.enabled)

        let restored = Player(music: YouTubeMusic(defaultsSuite: suite), defaults: defaults)
        #expect(restored.smartShuffleSettings.enabled)
        restored.useOrdinaryShuffle()
        #expect(!Player(music: YouTubeMusic(defaultsSuite: suite), defaults: defaults).smartShuffleSettings.enabled)
    }

    /// Real Player save/recreate boundary, with audio-session activation rejected locally.
    /// No stream is loaded: the saved source must come from PlayQueue, not AVPlayer.items().
    @Test(arguments: [false, true])
    func sixHundredShuffledSongsSurviveColdRestoreAfterMovingPastHistoryLimit(smart: Bool) async throws {
        let suite = "chaimusic.queue-restoration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let player = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer {
            player.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        player.autoplay = false
        player.audioSessionActivator = { false }
        player.streamLoader = { _, _ in
            Issue.record("Restoring a logical queue must not request audio")
            throw MusicError.signedOut
        }
        player.smartShuffleSettings.enabled = smart
        player.playlistRandomIndex = { $0 - 1 }
        let source = songs(600)
        let started = await player.playPlaylist(source, continuation: nil, shuffled: true).value
        #expect(started)
        #expect(player.current?.id == "collection-599")
        #expect(player.queue.items.count == 600)
        let later = player.queue.items[450].id
        player.jump(to: later)
        player.setRepeat(.all)
        player.seek(to: 42)
        player.persistQueueNow()
        let saved = player.queue
        #expect(saved.currentIndex == 450)
        #expect(saved.items.count == 600)
        #expect(player.loadedItemCount == 0)

        let restored = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer { restored.stop() }
        #expect(restored.queue == saved)
        #expect(restored.queue.current?.id == later)
        #expect(restored.position() == 42)
        #expect(restored.repeatMode == .all)
        #expect(restored.isSmartShuffled == smart)
        #expect(restored.smartShuffleSettings.enabled == smart)
        #expect(!restored.wantsToPlay)
        #expect(restored.loadedItemCount == 0)
        #expect(Set(restored.queue.items.map(\.song.id)) == Set(source.map(\.id)))
        var nextCycle = restored.queue
        var visited: Set<UUID> = []
        let remaining = Set(saved.upcoming.map(\.id))
        for _ in remaining {
            if let item = nextCycle.advance(automatic: true) {
                let inserted = visited.insert(item.id).inserted
                #expect(inserted)
            }
            nextCycle.trimHistory(keeping: Player.historyLimit)
        }
        #expect(visited == remaining)
        #expect(nextCycle.items == saved.items, "Restoring and finishing the current round must not reshuffle early")
        let prepared = nextCycle.prepareNextCycle()
        #expect(prepared)
        let firstItem = nextCycle.advance(automatic: true)
        #expect(firstItem != nil)
        #expect(nextCycle.session?.cycleNumber == 2)
        #expect(Set(nextCycle.items.map(\.id)) == Set(saved.items.map(\.id)))
        #expect(nextCycle.items != saved.items)
    }

    @Test func aCorruptPrimaryRestoresTheLastValidatedQueueAndItsOwnClock() throws {
        let suite = "chaimusic.backup-restoration." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let primary = directory.appending(path: "queue.json")
        let backup = directory.appending(path: "queue.backup.json")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        var queue = PlayQueue()
        var rng = SeededGenerator(state: 12)
        queue.replace(with: songs(529), startAt: 0, shuffled: true, using: &rng)
        queue.retainCurrentCollection()
        let backupQueue = queue
        let writer = QueueSnapshotWriter()
        let saved = PlaybackQueueSnapshot(queue: queue, position: 42, smartHistory: .init(),
                                          wasPlaying: false, revision: UUID(), savedAt: Date())
        #expect(try writer.write(JSONEncoder().encode(saved), version: writer.reserve(), to: primary,
                                 backup: backup, validate: PlaybackQueueSnapshot.validate))
        queue.advance(automatic: true)
        let changed = PlaybackQueueSnapshot(queue: queue, position: 12, smartHistory: .init(),
                                             wasPlaying: false, revision: UUID(), savedAt: Date())
        #expect(try writer.write(JSONEncoder().encode(changed), version: writer.reserve(), to: primary,
                                 backup: backup, validate: PlaybackQueueSnapshot.validate))
        let changedID = try #require(queue.current?.id)
        let position = PlaybackPositionCheckpoint(revision: try #require(changed.revision), sessionID: queue.session?.id,
            cycleID: queue.session?.cycleID, occurrenceID: changedID, seconds: 13, wasPlaying: true, savedAt: Date())
        try JSONEncoder().encode(position).write(to: directory.appending(path: "queue.position.json"))
        try Data("interrupted".utf8).write(to: primary)
        let restored = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer { restored.stop() }
        #expect(restored.playbackStorage.recoveryUsedBackup)
        #expect(restored.playbackStorage.restore == .backup)
        #expect(restored.queue == backupQueue)
        #expect(restored.queue.items.count == 529)
        #expect(restored.position() == 42)
        #expect(!restored.wantsToPlay)
        #expect(restored.loadedItemCount == 0)
    }

    @Test func aFiniteCollectionKeepsEveryOccurrenceAcrossRepeatedCycles() throws {
        var queue = PlayQueue()
        var random = SeededGenerator(state: 42)
        queue.replace(with: songs(600), startAt: 599, shuffled: true, using: &random)
        queue.retainCurrentCollection()
        queue.repeatMode = .all
        let original = queue.items
        for _ in 0..<1_250 {
            queue.advance(automatic: true)
            queue.trimHistory(keeping: 100)
        }
        #expect(Set(queue.items.map(\.id)) == Set(original.map(\.id)))
        #expect(queue.items.count == original.count)
        #expect(queue.items != original)
        #expect(queue.session?.cycleNumber == 3)
        let restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
        #expect(restored == queue)
        queue.setShuffle(false)
        #expect(queue.items.map(\.song.id) == songs(600).map(\.id))
    }

    @Test func undoingClearRetainsAllSixHundredSongsAfterPlaybackAndColdRestoreWithoutRemovingNewSongs() async throws {
        let suite = "chaimusic.undo-queue-restoration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let player = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer {
            player.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        player.autoplay = false
        player.audioSessionActivator = { false }
        player.streamLoader = { _, _ in throw MusicError.signedOut }
        let source = songs(600)
        let started = await player.playPlaylist(source, continuation: nil).value
        #expect(started)
        let current = player.queue.current
        let removed = player.queue.upcoming.map(\.song)
        player.clearUpcoming()
        let manual = songs(2, prefix: "new-manual")
        player.addToQueue(manual)
        let manualOccurrences = Array(player.queue.upcoming)
        player.restoreClearedUpcoming(removed)
        #expect(player.queue.current == current)
        #expect(player.queue.items.map(\.song.id) == (source + manual).map(\.id))
        #expect(Array(player.queue.items.suffix(2)) == manualOccurrences)

        let later = player.queue.items[450].id
        player.jump(to: later)
        player.setRepeat(.all)
        player.seek(to: 42)
        player.persistQueueNow()
        let saved = player.queue
        #expect(saved.items.count == 602)
        #expect(saved.currentIndex == 450)
        let restored = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer { restored.stop() }
        #expect(restored.queue == saved)
        #expect(restored.position() == 42)
        #expect(restored.loadedItemCount == 0)
        #expect(restored.queue.items.map(\.song.id) == (source + manual).map(\.id))
        #expect(Array(restored.queue.items.suffix(2)) == manualOccurrences)
    }

    @Test func oversizedUndoPreservesExistingRetentionAndStillBoundsLaterRadioHistory() {
        var queue = PlayQueue()
        queue.replace(with: songs(1))
        queue.retainCurrentCollection()
        let retainedCurrent = queue.current
        queue.restoreClearedUpcoming(songs(PlayQueue.maximumRetainedCollectionCount + 1, prefix: "undo"))
        queue.append(songs(500, prefix: "new-radio"), protectingOrder: false)
        let latest = queue.items.last!.id
        queue.jump(to: latest)
        queue.trimHistory(keeping: 100)
        #expect(queue.items.first == retainedCurrent)
        #expect(queue.items.filter { $0.song.id.hasPrefix("undo-") }.count == PlayQueue.maximumRetainedCollectionCount - 1)
        #expect(queue.history.filter { $0.song.id.hasPrefix("new-radio-") }.count == 100)
        #expect(queue.items.count == PlayQueue.maximumRetainedCollectionCount + 101)
        #expect(queue.current?.id == latest)
    }

    @Test(arguments: [false, true])
    func aCompleteCollectionEnqueuedIntoAnEmptyPlayerRetainsItsPool(playNext: Bool) async throws {
        let suite = "chaimusic.empty-queue-restoration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let player = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer {
            player.stop()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        player.autoplay = false
        player.audioSessionActivator = { false }
        player.streamLoader = { _, _ in throw MusicError.signedOut }
        let source = songs(600)
        let started = await player.enqueuePlaylist(source, continuation: nil, playNext: playNext).value
        #expect(started)
        let later = player.queue.items[450].id
        player.jump(to: later)
        player.persistQueueNow()
        #expect(player.queue.items.map(\.song.id) == source.map(\.id))
        #expect(player.loadedItemCount == 0)
        let restored = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer { restored.stop() }
        #expect(restored.queue == player.queue)
        #expect(restored.queue.currentIndex == 450)
        #expect(restored.queue.items.count == 600)
        #expect(restored.loadedItemCount == 0)
    }

    @Test func radioHistoryStaysBoundedOutsideTheRetainedCollection() {
        var queue = PlayQueue()
        queue.replace(with: songs(600))
        queue.retainCurrentCollection()
        let source = queue.items
        queue.append(songs(1_000, prefix: "radio"), protectingOrder: false)
        let current = queue.items[1_450].id
        queue.jump(to: current)
        queue.trimHistory(keeping: 100)
        #expect(queue.current?.id == current)
        #expect(Array(queue.items.prefix(600)) == source)
        #expect(queue.history.filter { $0.song.id.hasPrefix("radio-") }.count == 100)
        let pending = queue.upcoming
        #expect(pending.prefix(149).allSatisfy { $0.song.id.hasPrefix("radio-") })
        #expect(Set(pending.dropFirst(149).map(\.id)) == Set(source.dropFirst().map(\.id)))
        #expect(pending.count == 149 + 599)
        #expect(queue.items.count == 850)
        #expect(queue.peekNext(automatic: true)?.song.id == "radio-851")
    }

    @Test func manualEditsPersistWithoutResurrectingRemovedSourceSongs() throws {
        var queue = PlayQueue()
        queue.replace(with: songs(600))
        queue.retainCurrentCollection()
        let removed = queue.items[300]
        let didRemove = queue.remove(removed.id)
        #expect(didRemove)
        queue.playNext(songs(2, prefix: "manual"))
        queue.moveUpcoming(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        let manual = Array(queue.upcoming.prefix(2))
        var restored = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
        #expect(Array(restored.upcoming.prefix(2)) == manual)
        #expect(!restored.items.contains { $0.id == removed.id })
        restored.clearUpcoming()
        restored.append(songs(300, prefix: "radio"), protectingOrder: false)
        let radioCurrent = restored.items[250].id
        restored.jump(to: radioCurrent)
        restored.trimHistory(keeping: 100)
        #expect(restored.items.filter { $0.song.id.hasPrefix("collection-") }.count == 1)
        #expect(!restored.items.contains { $0.id == removed.id })
        #expect(restored.history.filter { $0.song.id.hasPrefix("radio-") }.count == 100)
        #expect(restored.current?.id == radioCurrent)
    }

    @Test func aLegacySnapshotRetainsOnlyItsKnownPoolAndBoundsFutureRadioHistory() throws {
        var queue = PlayQueue()
        queue.replace(with: songs(600), startAt: 450)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(queue)) as? [String: Any])
        json.removeValue(forKey: "retainedCollectionOccurrenceIDs")
        var restored = try JSONDecoder().decode(PlayQueue.self, from: JSONSerialization.data(withJSONObject: json))
        let current = restored.current
        let upcoming = Array(restored.upcoming)
        restored.trimHistory(keeping: 100)
        #expect(restored.current == current)
        #expect(Array(restored.upcoming) == upcoming)
        #expect(restored.items == queue.items)
        #expect(restored.history.count == 450)
        restored.append(songs(1_000, prefix: "new-radio"), protectingOrder: false)
        let radioCurrent = restored.items[1_450].id
        restored.jump(to: radioCurrent)
        restored.trimHistory(keeping: 100)
        #expect(Array(restored.items.prefix(600)) == queue.items)
        #expect(restored.history.filter { $0.song.id.hasPrefix("new-radio-") }.count == 100)
        #expect(restored.items.count == 850)
    }

    @Test func anExplicitEmptyRetentionSetDoesNotMigrateAsALegacyCollection() throws {
        var queue = PlayQueue()
        queue.replace(with: songs(600, prefix: "radio"), startAt: 450)
        let data = try JSONEncoder().encode(queue)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["retainedCollectionOccurrenceIDs"] as? [String])?.isEmpty == true)
        var restored = try JSONDecoder().decode(PlayQueue.self, from: data)
        let current = restored.current
        let upcoming = Array(restored.upcoming)
        restored.trimHistory(keeping: 100)
        #expect(restored.current == current)
        #expect(Array(restored.upcoming) == upcoming)
        #expect(restored.history.count == 100)
        #expect(restored.items.count == 250)
    }

    @Test func aLegacyPlayerFileRestoresAllSixHundredKnownSongsWithoutFetchingMetadata() throws {
        let suite = "chaimusic.legacy-queue-restoration." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        var queue = PlayQueue()
        queue.replace(with: songs(600), startAt: 450)
        var queueJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(queue)) as? [String: Any])
        queueJSON.removeValue(forKey: "retainedCollectionOccurrenceIDs")
        let data = try JSONSerialization.data(withJSONObject: ["queue": queueJSON, "position": 42])
        try data.write(to: directory.appending(path: "queue.json"))
        let restored = Player(music: YouTubeMusic(defaultsSuite: suite), storageDirectory: directory, defaults: defaults)
        defer { restored.stop() }
        #expect(restored.queue.items == queue.items)
        #expect(restored.queue.currentIndex == 450)
        #expect(restored.position() == 42)
        #expect(restored.loadedItemCount == 0)
        #expect(!restored.wantsToPlay)
    }

    @Test func anOversizedLegacySnapshotDoesNotCreateUnboundedRetention() throws {
        var queue = PlayQueue()
        queue.replace(with: songs(PlayQueue.maximumRetainedCollectionCount + 1), startAt: 450)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(queue)) as? [String: Any])
        json.removeValue(forKey: "retainedCollectionOccurrenceIDs")
        var restored = try JSONDecoder().decode(PlayQueue.self, from: JSONSerialization.data(withJSONObject: json))
        restored.trimHistory(keeping: 100)
        #expect(restored.history.count == 100)
        #expect(restored.current?.song.id == "collection-450")
    }

    @Test func retentionIsBoundedAndResetWhenAnotherCollectionReplacesIt() {
        var queue = PlayQueue()
        queue.replace(with: songs(600), startAt: 450)
        queue.retainCurrentCollection()
        queue.replace(with: songs(300, prefix: "radio"), startAt: 250)
        queue.trimHistory(keeping: 100)
        #expect(queue.items.count == 150)
        #expect(queue.current?.song.id == "radio-250")
        queue.replace(with: songs(PlayQueue.maximumRetainedCollectionCount + 1), startAt: 250)
        queue.retainCurrentCollection()
        queue.trimHistory(keeping: 100)
        #expect(queue.history.count == 100)
        #expect(queue.items.count == PlayQueue.maximumRetainedCollectionCount + 1 - 150)
    }
}
