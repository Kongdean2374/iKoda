import Foundation
import os
import Testing
@testable import ChaiMusicCore

@Suite struct AdvancedLyricsTests {
    let song = Song(id: "yt-one", title: "Far Shore", artistLine: "Example Singer", duration: 180)

    private func candidate(_ source: String = "one", version: String = "a", title: String? = "Far Shore",
                           performer: String? = "Example Singer", duration: Double? = 180,
                           timing: Double = 2, word: Bool = false) -> LyricsCandidate {
        let words: [LyricWord] = word ? [.init(text: "Test", start: timing, end: timing + 1)] : []
        return LyricsCandidate(song: song, source: source, sourceName: source, version: version,
            metadata: .init(title: title, artist: performer, duration: duration),
            lyrics: .synced([.init(id: 0, time: timing, text: "Test", words: words)]))
    }

    @Test func correctLineTimedVersionOutranksConflictingWordTimedVersion() {
        let incorrect = candidate("words", performer: "Unrelated Performer", word: true)
        let correct = candidate("lines")
        #expect(incorrect.match.confidence == .conflict)
        #expect(LyricsVersionSelection.recommended([incorrect, correct], allowLowConfidence: true)?.id == correct.id)
    }

    @Test(arguments: ["Live", "Cover", "Remix", "Sped Up", "Slowed", "Nightcore", "Acoustic", "Instrumental", "Extended Mix", "Radio Edit"])
    func differentRecordingsCannotWinAutomatically(_ tag: String) {
        #expect(candidate(title: "Far Shore (\(tag))", word: true).match.confidence == .conflict)
    }

    @Test func missingMetadataDoesNotEarnEvidence() {
        let result = candidate(title: nil, performer: nil, duration: nil, word: true)
        #expect(result.match.identityScore == 0)
        #expect(result.match.evidenceWeight == 0)
        #expect(result.match.confidence == .low)
        #expect(LyricsVersionSelection.recommended([result], allowLowConfidence: false) == nil)
        #expect(candidate(duration: 205).match.confidence == .conflict)
    }

    @Test func timeAndSourceArePartOfTheVersionAndTranslationKey() {
        let first = candidate()
        let timed = candidate(timing: 3)
        let later = candidate("two")
        #expect(first.id.fingerprint != timed.id.fingerprint)
        #expect(first.id.fingerprint == later.id.fingerprint)
        #expect(first.id != later.id)
        let ids = [first, timed, later].flatMap { item in
            LyricsTranslationMode.allCases.map { mode in
                AutomaticLyricTranslationPipeline.cacheKey(.init(songID: item.songID, rows: [.init(id: 0, text: "Test")],
                    namespace: item.id.cacheNamespace, mode: mode))
            }
        }
        #expect(ids.count == 6)
        #expect(Set(ids).count == ids.count)
    }

    @Test func mirrorDuplicatesCollapseButDifferentTimelinesRemain() {
        let first = candidate()
        let later = candidate(version: "b", timing: 3)
        let result = LyricsSourceResult(source: "one", name: "One", state: .found, candidates: [first, first, later])
        #expect(result.candidates.map(\.id) == [first.id, later.id])
    }

    @Test func firstTrustedVersionIsNotReplacedByLaterResults() {
        let first = candidate()
        var selection = LyricsVersionSelection()
        selection.offer([candidate(performer: "Wrong")], finished: false)
        #expect(selection.current == nil)
        selection.offer([first], finished: false)
        #expect(selection.current?.id == first.id)
        selection.beginReading()
        selection.offer([candidate("better", word: true)], finished: true)
        #expect(selection.current?.id == first.id)
    }

    @Test func profilePreferenceAndEditsSurviveReopenAndCacheClearing() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = root.appending(path: "cache")
        let first = root.appending(path: "one")
        let second = root.appending(path: "two")
        let store = LyricsVersionStore(cache: cache)
        let selected = candidate()
        try await store.select(selected, profile: first, songID: song.id)
        try await store.setOffset(27.8, for: selected.id, profile: first, songID: song.id)
        try await store.saveEdits([0: "手動譯文"], for: selected, profile: first)
        let original = LyricTranslationDocument(lines: [.init(time: 2, text: "匯入譯文")])
        _ = try await store.importTranslation(original, for: selected, profile: first)
        try await store.clearCache()
        let reopened = LyricsVersionStore(cache: cache)
        let saved = await reopened.preference(profile: first, songID: song.id)
        #expect(saved.selected == selected)
        #expect(saved.offset(for: selected.id) == 27.8)
        #expect(saved.offset(for: candidate(timing: 3).id) == 0)
        #expect(saved.edits(for: selected.id) == [0: "手動譯文"])
        #expect(saved.imports?[selected.id.cacheNamespace] == original)
        #expect(saved.imports?[candidate(timing: 3).id.cacheNamespace] == nil)
        #expect(await reopened.preference(profile: second, songID: song.id).selected == nil)
        try await reopened.resetSelections(profile: first)
        let reset = await reopened.preference(profile: first, songID: song.id)
        #expect(reset.selected == nil)
        #expect(reset.edits(for: selected.id)[0] == "手動譯文")
    }

    @Test func cacheClearRejectsAnOldWriteAndFailuresDoNotReplaceGoodResults() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LyricsVersionStore(cache: root)
        let good = LyricsSourceResult(source: "one", name: "One", state: .found, candidates: [candidate()])
        let failed = LyricsSourceResult(source: "one", name: "One", state: .timedOut)
        let ticket = await store.ticket()
        await store.cache(.init(results: [good]), key: "song", ticket: ticket)
        await store.cache(.init(results: [failed]), key: "song", ticket: ticket)
        #expect(await store.catalogue(key: "song")?.results == [good])
        try await store.clearCache()
        await store.cache(.init(results: [good]), key: "song", ticket: ticket)
        #expect(await store.catalogue(key: "song") == nil)
    }

    @Test func staleRefreshCannotReplaceNewCatalogueAndLocalImportsKeepTheirOwnCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = root.appending(path: "profile")
        let store = LyricsVersionStore(cache: root.appending(path: "cache"))
        let newest = LyricsSourceResult(source: "one", name: "One", state: .found, candidates: [candidate(timing: 4)])
        let older = LyricsSourceResult(source: "one", name: "One", state: .found, candidates: [candidate()])
        await store.cache(.init(results: [newest], fetchedAt: Date(timeIntervalSince1970: 20)), key: "song")
        await store.cache(.init(results: [older], fetchedAt: Date(timeIntervalSince1970: 10)), key: "song")
        #expect(await store.catalogue(key: "song")?.results == [newest])
        let local = try #require(LyricsCandidate.imported(song: song, sourceName: "Local", text: "[00:04]Far shore"))
        try await store.select(local, profile: profile, songID: song.id)
        try await store.select(nil, profile: profile, songID: song.id)
        await store.setCapacity(0)
        let saved = await store.preference(profile: profile, songID: song.id)
        #expect(saved.selected == nil)
        #expect(saved.localVersions == [local])
        #expect(await store.usage() == 0)
    }

    @Test func sourceOffsetUpdatesWordsAndTimestampsButKeepsRepeatedOccurrences() {
        let text = "\u{FEFF}[offset:+500]\r\n[00:02.00][00:15.00]<00:02.50>First<00:03.50> second\n[00:02.00]Harmony\n[00:73.00]Invalid\n"
        let lines = Lyrics.parseLRC(text)
        #expect(lines.map(\.time) == [1.5, 1.5, 14.5])
        #expect(lines[0].words.map(\.start) == [2, 3])
        #expect(lines.last?.end == 19.5)
        #expect(Lyrics.parseLRC("[offset:-1000]\n[00:02]Later").first?.time == 3)
    }

    @Test func invalidAndNonFiniteProviderTimingIsNotAdmitted() {
        #expect(!LyricsCandidate.areUsable(.synced([.init(id: 2, time: .infinity, text: "Invalid")])))
        #expect(!LyricsCandidate.areUsable(.synced([
            .init(id: 2, time: 1, text: "Invalid", words: [.init(text: "Invalid", start: 1, end: .nan)])
        ])))
        #expect(!LyricsCandidate.areUsable(.synced([.init(id: 2, time: 4, text: "Invalid", end: 2)])))
        #expect(LyricsCandidate.areUsable(.synced(Lyrics.parseLRC("[00:01]First\n[00:01]Together"))))
    }


    @Test func japaneseContextPreventsConversionOfShortKanjiAsMandarin() {
        let rows = [ChineseLyricTranslationPlan.Row(id: 0, text: "明日"), .init(id: 1, text: "また会いましょう")]
        let plan = ChineseLyricTranslationPlan(rows: rows) { $0.contains("ま") ? "ja" : "zh-Hans" }
        #expect(plan.fragments.first?.language == "ja")
    }
}

@Suite struct LyricsCandidateTransportTests {
    @Test func providerPagesYieldIndependentlyAndKeepEveryDistinctRecording() async {
        let track = Song(id: "fixture", title: "By the Sea", artistLine: "Fixture Artist", duration: 200)
        let client = LyricsClient(transport: { request in
            let url = try #require(request.url)
            if url.host == "api.lyrics.ovh" {
                try await Task.sleep(for: .milliseconds(200))
                let response = try #require(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil))
                return (Data(), response)
            }
            let body = #"""
            [{"id":12,"trackName":"By the Sea","artistName":"Fixture Artist","duration":200,"syncedLyrics":"[00:01]Close"},
             {"id":13,"trackName":"By the Sea (Live)","artistName":"Fixture Artist","duration":208,"syncedLyrics":"[00:03]Far"},
             {"id":12,"trackName":"By the Sea","artistName":"Fixture Artist","duration":200,"syncedLyrics":"[00:01]Close"}]
            """#
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        })
        var results: [LyricsSourceResult] = []
        for await result in client.candidateResults(for: track, sources: [.lyricsOVH, .lrclib], customSources: []) {
            results.append(result)
        }
        let firstAnswer = results.first(where: { !$0.candidates.isEmpty })
        #expect(firstAnswer?.source == LyricsSource.lrclib.rawValue)
        #expect(firstAnswer?.candidates.count == 2)
        #expect(results.last?.state == .rateLimited)
    }

    @Test func deadlineDistinguishesTimeoutFromNotFound() async {
        let track = Song(id: "fixture", title: "By the Sea", artistLine: "Fixture Artist")
        let start = ContinuousClock.now
        let cutoff = start + .seconds(1)
        let time = OSAllocatedUnfairLock(initialState: start)
        let (events, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let deadlineReached = Task { for await _ in events { return } }
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            time.withLock { $0 = cutoff }
            signal.yield(())
        }
        defer { watchdog.cancel(); signal.finish() }
        let clock = LyricsClient.CandidateClock(now: { time.withLock { $0 } }, sleep: { _ in
            await deadlineReached.value
            try Task.checkCancellation()
        })
        let client = LyricsClient(transport: { _ in
            time.withLock { $0 = cutoff }
            signal.yield(())
            // Only cancellation completes this fake transport; runner
            // scheduling must not create a second real-clock deadline.
            try await Task.sleep(for: .seconds(3600))
            throw URLError(.cancelled)
        }, deadline: .seconds(1), candidateClock: clock)
        var results: [LyricsSourceResult] = []
        for await result in client.candidateResults(for: track, sources: [.lyricsOVH], customSources: []) {
            results.append(result)
        }
        #expect(results.first?.state == .queued)
        #expect(results.last?.state == .budgetExhausted)
        #expect(results.last?.diagnostics?.attempts == 1)
        #expect(results.last?.diagnostics?.startedAt != nil)
        #expect(!results.contains { $0.state == .empty || $0.state == .timedOut })
    }

    @Test func responseFailureTypesRemainDistinctFromAConfirmedEmptyResult() async {
        let song = Song(id: "fixture", title: "Paper Lantern", artistLine: "Fixture Artist")
        let responses: [(Int, String, LyricsSourceResult.State)] = [
            (200, #"{"lyrics":""}"#, .empty),
            (200, #"{"unexpected":true}"#, .invalid),
            (404, "", .empty),
            (403, "", .httpClient),
            (503, "", .httpServer)
        ]
        for (status, body, expected) in responses {
            let client = LyricsClient(transport: { request in
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
            var terminal: LyricsSourceResult?
            for await event in client.candidateResults(for: song, sources: [.lyricsOVH], customSources: []) { terminal = event }
            #expect(terminal?.state == expected)
            #expect(terminal?.diagnostics?.attempts == 1)
            #expect(terminal?.diagnostics?.startedAt != nil)
        }
    }

    @Test func candidateSurvivesALaterEndpointFailure() async {
        let song = Song(id: "fixture", title: "Paper Lantern", artistLine: "Fixture Artist")
        let client = LyricsClient(transport: { request in
            let url = try #require(request.url)
            let status = url.path == "/getLyrics" ? 200 : 503
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(#"{"lyrics":"[00:04]A paper lantern"}"#.utf8), response)
        })
        var terminal: LyricsSourceResult?
        for await event in client.candidateResults(for: song, sources: [.betterLyrics], customSources: []) { terminal = event }
        #expect(terminal?.state == .partial)
        #expect(terminal?.candidates.count == 1)
        #expect(terminal?.diagnostics?.lastFailure == .httpServer)
        #expect(terminal?.diagnostics?.lastHTTPStatus == 503)
        #expect(terminal?.retryAt != nil)
    }

    @Test func aProviderThatNeverStartsIsNotReportedAsANetworkTimeout() async {
        let song = Song(id: "fixture", title: "Paper Lantern", artistLine: "Fixture Artist")
        let start = ContinuousClock.now
        let cutoff = start + .seconds(1)
        let clockState = OSAllocatedUnfairLock(initialState: (now: start, requests: 0))
        let (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let deadlineReached = Task {
            for await _ in signals { break }
        }
        // An admission regression must fail the request-count assertion, not hang this test.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            clockState.withLock { $0.now = cutoff }
            signal.yield(())
        }
        defer { watchdog.cancel(); signal.finish() }
        let clock = LyricsClient.CandidateClock(now: { clockState.withLock { $0.now } }, sleep: { _ in
            await deadlineReached.value
            try Task.checkCancellation()
        })
        let client = LyricsClient(transport: { _ in
            let full = clockState.withLock { state in
                state.requests += 1
                if state.requests != 4 { return false }
                state.now = cutoff
                return true
            }
            if full { signal.yield(()) }
            // Only cancellation completes this fake transport; runner
            // scheduling must not create a second real-clock deadline.
            try await Task.sleep(for: .seconds(3600))
            throw URLError(.cancelled)
        }, deadline: .seconds(1), candidateClock: clock)
        var terminal: [String: LyricsSourceResult] = [:]
        for await event in client.candidateResults(for: song, sources: LyricsSource.allCases, customSources: []) {
            terminal[event.source] = event
        }
        let queued = terminal[LyricsSource.lyricsOVH.rawValue]
        #expect(queued?.state == .queueExpired)
        #expect(queued?.diagnostics?.startedAt == nil)
        #expect(clockState.withLock { $0.requests } == 4)
        for source in LyricsSource.allCases.prefix(4) {
            #expect(terminal[source.rawValue]?.state == .budgetExhausted)
            #expect(terminal[source.rawValue]?.diagnostics?.startedAt != nil)
        }
        #expect(terminal.values.allSatisfy { $0.state != .timedOut && $0.state != .empty })
    }
}
