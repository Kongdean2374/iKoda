import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct PlaybackIntegrityTests {
    @Test(arguments: [529, 600, 1_000])
    func threeRoundsKeepEveryOccurrenceAndUseThePreparedBoundary(_ count: Int) throws {
        var random = SeededGenerator(state: 83)
        var queue = PlayQueue()
        queue.replace(with: songs(count), startAt: count - 1, shuffled: true, using: &random)
        queue.retainCurrentCollection()
        queue.repeatMode = .all
        let source = Set(queue.items.map(\.id))
        var previousOrder: [UUID] = []
        for round in 1...3 {
            #expect(queue.session?.cycleNumber == round)
            let order = queue.items.map(\.id)
            #expect(order != previousOrder)
            #expect(Set(order) == source)
            previousOrder = order
            var visited = Set<UUID>()
            for index in 0..<count {
                let current = try #require(queue.current)
                let inserted = visited.insert(current.id).inserted
                #expect(inserted)
                if index + 1 < count {
                    let advanced = queue.advance(automatic: true)
                    #expect(advanced?.id == order[index + 1])
                    if index == 100 || index == 200 || index == 300 || index == 450 {
                        let reloaded = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
                        #expect(reloaded == queue)
                        queue = reloaded
                    }
                    queue.trimHistory(keeping: 100)
                }
            }
            #expect(visited == source)
            let prepared = queue.prepareNextCycle(using: &random)
            #expect(prepared)
            let target = try #require(queue.nextTarget(automatic: true))
            let priorLastVideo = queue.current?.song.id
            #expect(queue.peekNext(automatic: true)?.song.id != priorLastVideo)
            let reloaded = try JSONDecoder().decode(PlayQueue.self, from: JSONEncoder().encode(queue))
            #expect(reloaded.nextTarget(automatic: true) == target)
            queue = reloaded
            let firstItem = queue.advance(automatic: true)
            #expect(firstItem?.id == target.occurrenceID)
            #expect(queue.session?.cycleID == target.cycleID)
            #expect(queue.session?.outcomes.isEmpty == true)
        }
    }

    @Test(arguments: [1, 2, 10, 100])
    func deterministicSmallRoundsPreserveDuplicatesAndRepeatOne(_ count: Int) throws {
        var queue = PlayQueue()
        var random = SeededGenerator(state: 997)
        let repeated = Song(id: "same", title: "Name", artistLine: "Artist")
        queue.replace(with: Array(repeating: repeated, count: count), startAt: 0, shuffled: true, using: &random)
        queue.retainCurrentCollection()
        queue.repeatMode = .one
        let current = queue.current
        let repeatedItem = queue.advance(automatic: true)
        #expect(repeatedItem == current)
        #expect(queue.session?.cycleNumber == 1)
        #expect(queue.session?.outcomes.isEmpty == true)
        queue.repeatMode = .all
        let before = Set(queue.items.map(\.id))
        for _ in 0..<count {
            queue.prepareNextCycle(using: &random)
            let advanced = queue.advance(automatic: true)
            #expect(advanced != nil)
        }
        #expect(queue.session?.cycleNumber == 2)
        #expect(Set(queue.items.map(\.id)) == before)
        #expect(queue.items.count == count)
    }

    @Test func explicitReplayAndStrategyChangesKeepAllOtherPendingOccurrences() throws {
        var queue = PlayQueue()
        var random = SeededGenerator(state: 1)
        queue.replace(with: songs(10), startAt: 0, shuffled: true, using: &random)
        queue.retainCurrentCollection()
        let first = try #require(queue.current?.id)
        let jump = queue.items[7].id
        let moved = queue.jump(to: jump)
        #expect(moved)
        queue.markCurrentFailed()
        let skipped = queue.advance(automatic: false)
        #expect(skipped != nil)
        #expect(queue.session?.outcomes[jump] == .failed)
        let replayed = queue.jump(to: first)
        #expect(replayed)
        #expect(queue.session?.manualReplays == 1)
        let pending = Set(queue.upcoming.map(\.id))
        queue.setSmartShuffle(true, settings: .init(), context: .init(), using: &random)
        queue.setShuffle(true, using: &random)
        queue.reshuffleRemaining(settings: .init(), context: .init())
        #expect(Set(queue.upcoming.map(\.id)) == pending)
        var heard = Set<UUID>()
        while let next = queue.advance(automatic: true) {
            let inserted = heard.insert(next.id).inserted
            #expect(inserted)
        }
        #expect(heard == pending)
        #expect(queue.session?.outcomes[first] == .skipped)
    }

    @Test func lateRadioRowsDoNotEnterFiniteRepeatPool() throws {
        var queue = PlayQueue()
        queue.replace(with: songs(3))
        queue.retainCurrentCollection()
        let source = queue.items.map(\.id)
        queue.append([.init(id: "radio", title: "Radio", artistLine: "")], protectingOrder: false)
        for _ in 0..<3 { queue.advance(automatic: true) }
        #expect(queue.current?.song.id == "radio")
        queue.repeatMode = .all
        let prepared = queue.prepareNextCycle()
        #expect(prepared)
        #expect(queue.session?.nextCycle?.order == source)
        queue.advance(automatic: true)
        #expect(queue.items.map(\.id) == source)
        #expect(queue.session?.cycleNumber == 2)
    }

    @Test func positionCheckpointMustMatchRevisionCycleAndOccurrence() throws {
        var queue = PlayQueue()
        queue.replace(with: songs(2))
        queue.retainCurrentCollection()
        let savedAt = Date()
        let revision = UUID()
        let saved = PlaybackQueueSnapshot(queue: queue, position: 5, smartHistory: .init(),
                                          wasPlaying: false, revision: revision, savedAt: savedAt)
        let current = try #require(queue.current)
        let position = PlaybackPositionCheckpoint(revision: revision, sessionID: queue.session?.id,
            cycleID: queue.session?.cycleID, occurrenceID: current.id, seconds: 42, wasPlaying: true, savedAt: savedAt)
        #expect(position.matches(saved))
        queue.advance(automatic: true)
        let other = PlaybackQueueSnapshot(queue: queue, position: 0, smartHistory: .init(),
                                          wasPlaying: false, revision: revision, savedAt: savedAt)
        #expect(!position.matches(other))
    }

    @Test func corruptPrimaryCannotOverwriteLastGoodBackup() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = root.appending(path: "queue.json")
        let backup = root.appending(path: "queue.backup.json")
        let writer = QueueSnapshotWriter()
        func persist(_ queue: PlayQueue) throws -> Data {
            let saved = PlaybackQueueSnapshot(queue: queue, position: 5, smartHistory: .init(),
                                              wasPlaying: false, revision: UUID(), savedAt: Date())
            let data = try JSONEncoder().encode(saved)
            #expect(try writer.write(data, version: writer.reserve(), to: primary, backup: backup,
                                     validate: PlaybackQueueSnapshot.validate))
            return data
        }
        var queue = PlayQueue()
        queue.replace(with: songs(529))
        queue.retainCurrentCollection()
        let original = try persist(queue)
        queue.advance(automatic: false)
        _ = try persist(queue)
        #expect(try Data(contentsOf: backup) == original)
        try Data("corrupt".utf8).write(to: primary)
        _ = try persist(queue)
        #expect(try Data(contentsOf: backup) == original)
        #expect(try PlaybackQueueSnapshot.decode(Data(contentsOf: primary)).queue == queue)
    }

    @Test func playlistCursorRequiresADecodedTrackPageAndConsistentCounts() async throws {
        let root = JSON(["continuationContents": ["musicPlaylistShelfContinuation": [
            "contents": [], "continuations": [["nextContinuationData": ["continuation": "tail"]]]
        ]]])
        let middle = try CloudPlaylistPages.playback(root)
        #expect(middle.continuation == "tail")
        #expect(middle.songs.isEmpty)
        #expect(throws: PlaylistQueueLoader.LoadingError.unrecognizedPage) {
            try CloudPlaylistPages.playback(JSON(["continuationContents": ["untyped": ["contents": []]]]))
        }
        let rows = songs(3)
        let complete = try await PlaylistQueueLoader.load(fetchFirst: { .init(songs: [rows[0]], continuation: "middle",
                expectedCount: 4) }, fetchMore: { key in
            if key == "middle" { return middle }
            return .init(songs: [rows[1], rows[2]], continuation: nil,
                         unavailable: [.init(videoID: nil, title: "Removed", sourceOccurrenceID: "gone", sourceIndex: 2)])
        })
        #expect(complete.songs == rows)
        #expect(complete.unavailable.first?.sourceIndex == 3)
        #expect(complete.isComplete)
        #expect(complete.pagesLoaded == 3)
        await #expect(throws: PlaylistQueueLoader.LoadingError.sourceCountMismatch(expected: 529, loaded: 3)) {
            try await PlaylistQueueLoader.load(fetchFirst: { .init(songs: rows, continuation: nil, expectedCount: 529) },
                                               fetchMore: { _ in throw CancellationError() })
        }
    }

    @Test func duplicateVideoIDsKeepDistinctServerOccurrencesAcrossPages() async throws {
        func row(_ sourceID: String, available: Bool = true) -> [String: Any] {
            ["musicResponsiveListItemRenderer": [
                "playlistItemData": ["videoId": "samevideo", "playlistSetVideoId": sourceID],
                "flexColumns": [["musicResponsiveListItemFlexColumnRenderer": ["text": ["runs": [["text": "Track"]]]]]],
                "isAvailable": available
            ]]
        }
        let first = try CloudPlaylistPages.playback(JSON(["musicPlaylistShelfRenderer": [
            "contents": [row("a")], "continuations": [["nextContinuationData": ["continuation": "b"]]]
        ]]))
        let later = try CloudPlaylistPages.playback(JSON(["appendContinuationItemsAction": [
            "continuationItems": [row("b"), row("c", available: false)]
        ]]))
        let data = try await PlaylistQueueLoader.load(fetchFirst: { first }, fetchMore: { _ in later })
        var rng = SeededGenerator(state: 83)
        var queue = PlayQueue()
        queue.replace(with: data.songs, startAt: 1, shuffled: true, using: &rng)
        queue.retainCurrentCollection(source: data.source(playlistID: "fixture"))
        let original = try #require(queue.session?.sourceOrder)
        #expect(queue.session?.serverOccurrenceIDs?[original[0]] == "a")
        #expect(queue.session?.serverOccurrenceIDs?[original[1]] == "b")
        #expect(queue.session?.source.unavailable.first?.sourceOccurrenceID == "c")
        #expect(queue.items.count == 2)
        #expect(queue.items[0].song.id == queue.items[1].song.id)
        await #expect(throws: PlaylistQueueLoader.LoadingError.duplicateSourceOccurrence) {
            let duplicate = PlaylistQueueLoader.Page(songs: first.songs, continuation: nil, sourceOccurrenceIDs: ["a"])
            return try await PlaylistQueueLoader.load(fetchFirst: { first }, fetchMore: { _ in duplicate })
        }
    }

}
