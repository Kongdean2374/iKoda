#if DEBUG
import ChaiMusicCore
import SwiftUI

/// Only the UI-test launch argument selects this host. It mounts the production views
/// against an in-memory library, without playing audio or requesting translation models.
/// Release builds do not contain this host or the launch-argument branch.
struct ChaiMusicUITestFixture: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var prepared = false
    @State private var firstPlaylist: PlaylistSummary?
    @State private var songs: [Song] = []
    @State private var sheet: FixtureSheet?
    @State private var showsPlayer = false
    @State private var showsPlaybackIntegrity = false
    @State private var demoAudio: URL?
    @State private var backgroundAudio: URL?
    @State private var accountSync: UITestAccountSyncBoundary?
    // Keep the same track playing past a ten-minute measurement even when
    // Simulator takes a minute to activate Settings before the timer begins.
    nonisolated private static let backgroundAudioDuration = 900

    private enum FixtureSheet: String, Identifiable {
        case selection, merge, cloudCreate, catcher, flow, settings
        var id: Self { self }
    }

    private var dark: Bool { ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestDark") }
    private var largeText: Bool { ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestLargeText") }

    var body: some View {
        NavigationStack {
            List {
                Text(verbatim: colorScheme == .dark ? "dark" : "light")
                    .accessibilityIdentifier("fixture.appearance")
                Text(verbatim: "\(app.cloudPlaylists.catalogRequestCount)")
                    .accessibilityIdentifier("fixture.cloud.requestCount")
                Text(verbatim: "\(app.cloudPlaylists.snapshotRequestCounts["PLui-alpha", default: 0])")
                    .accessibilityIdentifier("fixture.snapshot.requestCount")
                NavigationLink {
                    translation
                } label: {
                    Text(verbatim: "Translation control")
                }
                .accessibilityIdentifier("fixture.translation")
                if testsQueueRestoration {
                    NavigationLink { queueRestorationFixture } label: { Text(verbatim: "Queue restoration") }
                        .accessibilityIdentifier("fixture.session.open")
                }
                if testsBackgroundPlayback, let backgroundAudio {
                    NavigationLink { backgroundPlaybackFixture(audio: backgroundAudio) } label: {
                        Text(verbatim: "Background playback")
                    }
                    .accessibilityIdentifier("fixture.background.open")
                }
                if let demoAudio, let song = songs.first {
                    Button {
                        app.player.useUITestAudio(at: demoAudio, duration: 180)
                        app.player.autoplay = false
                        app.player.play([song])
                        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestImmersiveMatrix") {
                            app.player.setRepeat(.one)
                        }
                        showsPlayer = true
                    } label: {
                        Text(verbatim: "Play bilingual lyric fixture")
                    }
                    .accessibilityIdentifier("fixture.lyrics.player")
                }
                if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestAdvancedLyrics") {
                    NavigationLink { LyricsVersionsView() } label: { Text(verbatim: "Advanced lyrics demo") }
                        .accessibilityIdentifier("fixture.lyrics.versions")
                    NavigationLink { LyricsTranslationSettingsView() } label: { Text(verbatim: "Translation modes demo") }
                        .accessibilityIdentifier("fixture.lyrics.modes")
                }
                NavigationLink {
                    AudioCenterView()
                } label: {
                    Text(verbatim: "Sound center")
                }
                .accessibilityIdentifier("fixture.sound")
                NavigationLink {
                    SleepTimerSettingsView()
                } label: {
                    Text(verbatim: "Sleep timer")
                }
                .accessibilityIdentifier("fixture.sleep")
                NavigationLink { HomeView() } label: { Text(verbatim: "Cloud home") }
                    .accessibilityIdentifier("fixture.home")
                if testsCatalogDiagnostics || ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestAppearance") {
                    Button { sheet = .settings } label: { Text(verbatim: "Open Settings") }
                        .accessibilityIdentifier("fixture.settings")
                }
                NavigationLink { LibraryView() } label: { Text(verbatim: "Cloud library") }
                    .accessibilityIdentifier("fixture.library")
                if let accountSync {
                    Section {
                        Text(verbatim: "\(accountSync.readCount)")
                            .accessibilityIdentifier("fixture.account.readCount")
                        Text(verbatim: "\(accountSync.joinedWaiters)")
                            .accessibilityIdentifier("fixture.account.joined")
                        Text(verbatim: "\(accountSync.completedWaiters)")
                            .accessibilityIdentifier("fixture.account.completed")
                        Text(verbatim: app.isSyncingAccount ? "waiting" : "idle")
                            .accessibilityIdentifier("fixture.account.state")
                        Text(verbatim: app.library.liked.map(\.id).sorted().joined(separator: ","))
                            .accessibilityIdentifier("fixture.account.liked")
                        Text(verbatim: app.player.queue.items.map(\.id) == accountSync.queueIDs ? "unchanged" : "changed")
                            .accessibilityIdentifier("fixture.account.queue")
                        Button { accountSync.joinRefresh(in: app) } label: { Text(verbatim: "Join account refresh twice") }
                            .accessibilityIdentifier("fixture.account.join")
                        Button { accountSync.isHeld = false } label: { Text(verbatim: "Finish account response") }
                            .accessibilityIdentifier("fixture.account.release")
                        Text(verbatim: accountSync.mutationState)
                            .accessibilityIdentifier("fixture.account.mutationState")
                        Button { accountSync.startCloudRename(in: app) } label: { Text(verbatim: "Start held cloud rename") }
                            .accessibilityIdentifier("fixture.account.mutationStart")
                        Button { accountSync.holdsMutation = false } label: { Text(verbatim: "Finish cloud rename") }
                            .accessibilityIdentifier("fixture.account.mutationRelease")
                        Text(verbatim: accountSync.profileCycleState)
                            .accessibilityIdentifier("fixture.account.profileCycle")
                        Text(verbatim: app.roster.active.isSignedIn && !app.roster.active.isExpired ? "valid" : "invalid")
                            .accessibilityIdentifier("fixture.account.profileValid")
                        Text(verbatim: "\(accountSync.catalogReads)")
                            .accessibilityIdentifier("fixture.account.catalogReads")
                        Text(verbatim: "\(accountSync.switchedSnapshotRows)")
                            .accessibilityIdentifier("fixture.account.switchedSnapshotRows")
                        Button { accountSync.switchAwayAndBack(in: app) } label: { Text(verbatim: "Switch profiles away and back") }
                            .accessibilityIdentifier("fixture.account.profileSwitch")
                    }
                }
                NavigationLink {
                    if let firstPlaylist { PlaylistView(summary: firstPlaylist) }
                } label: { Text(verbatim: "Cached cloud playlist") }
                    .accessibilityIdentifier("fixture.playlist.cached")
                Button { sheet = .flow } label: { Text(verbatim: "Chai Flow preview") }
                    .accessibilityIdentifier("fixture.flow")
                Button { sheet = .selection } label: {
                    Text(verbatim: "Select cloud songs")
                }
                .accessibilityIdentifier("fixture.selection")
                Button { sheet = .merge } label: {
                    Text(verbatim: "Merge cloud playlists")
                }
                .accessibilityIdentifier("fixture.merge")
                Button { sheet = .cloudCreate } label: { Text(verbatim: "Create cloud playlist") }
                    .accessibilityIdentifier("fixture.cloud.create")
                Button { sheet = .catcher } label: { Text(verbatim: "Music recognition") }
                    .accessibilityIdentifier("fixture.catcher")
                Text(verbatim: "\(app.library.userPlaylists.count)")
                    .accessibilityIdentifier("fixture.localPlaylistCount")
                ForEach(app.cloudPlaylists.catalog) { playlist in
                    Text(verbatim: "\(playlist.title): \(app.cloudPlaylists.snapshots[playlist.id]?.songs.count ?? 0)")
                        .accessibilityIdentifier("fixture.playlist.\(playlist.title)")
                }
                #if !targetEnvironment(macCatalyst)
                #endif
                Text(verbatim: reduceMotion ? "enabled" : "disabled")
                    .accessibilityIdentifier("fixture.accessibility.reduceMotion")
                Text(verbatim: reduceTransparency ? "enabled" : "disabled")
                    .accessibilityIdentifier("fixture.accessibility.reduceTransparency")
            }
            .accessibilityIdentifier("fixture.root")
            .navigationTitle(Text(verbatim: "ChaiMusic UI validation"))
            .disabled(!prepared)
        }
        .dynamicTypeSize(largeText ? .accessibility3 : .large)
        .preferredColorScheme(dark ? .dark : .light)
        .sheet(item: $sheet) { value in
            Group {
                switch value {
                case .selection:
                    if let firstPlaylist {
                        PlaylistToolboxView(request: PlaylistToolboxRequest(source: .online(firstPlaylist, .init())))
                    }
                case .flow:
                    if let firstPlaylist { ChaiFlowView(playlist: firstPlaylist) }
                case .merge:
                    PlaylistMergeView()
                case .cloudCreate:
                    CloudPlaylistCreateView(songs: Array(songs.prefix(1)))
                case .settings:
                    SettingsView()
                case .catcher:
                    if let song = songs.first {
                        MusicCatcherView(provider: recognizer(for: song), search: { _ in songs }) { _ in }
                    }
                }
            }
            .appEnvironment(app)
            .dynamicTypeSize(largeText ? .accessibility3 : .large)
            .preferredColorScheme(dark ? .dark : .light)
        }
        .fullScreenCover(isPresented: $showsPlayer, onDismiss: { app.player.stop() }) {
            NowPlayingView()
                .appEnvironment(app)
                .dynamicTypeSize(largeText ? .accessibility3 : .large)
        }
        .task { await prepare() }
    }

    private var translation: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(verbatim: "原文歌詞 Original lyrics\n繁體中文譯文")
                .font(.title2)
            Spacer()
            LyricsTranslationControl(lines: [], importedCount: 0)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(20)
        .navigationTitle(Text(verbatim: "Translation control"))
    }

    private func prepare() async {
        guard !prepared else { return }
        // Keep real session/sync ordering but replace identity and credentials at
        // the DEBUG fixture boundary, including cleanup of a previous test run.
        app.testingAccountVisitorRenewal = {}
        app.testingAccountSessionActivation = { [weak app] profile in
            guard let app else { return }
            if profile.isSignedIn {
                await app.music.accounts.activate(AccountSession(profileID: profile.id,
                    cookies: YouTubeCookies(header: "SID=ui-fixture; SAPISID=ui-fixture")))
                app.roster.update(profile.id) { $0.isExpired = false }
            } else {
                await app.music.accounts.deactivate()
            }
        }
        // A prior sync test used a fake account in this same Simulator install.
        // Clear only that fixture identity through the normal sign-out boundary.
        if app.roster.active.datasyncId == "chaimusic-ui-sync" {
            app.signOut(app.roster.activeID)
            await app.accountWork?.value
        }
        if !testsQueueRestoration, !app.player.queue.isEmpty { app.player.stop() }
        app.onboarding = nil
        // ChaiMusicApp applies this setting at the window, above the fixture. Set the
        // real preference so dark-mode screenshots cannot silently remain light.
        app.settings.theme = dark ? .dark : .light
        app.settings.automaticLyricsTranslation = false
        app.settings.importedLyricsEnabled = true
        app.settings.showsLyricsTranslation = false
        app.player.deviceSoundSettings.enabled = false
        app.sleepTimer.cancel()
        app.sleepTimer.action = .finishPlaybackSession
        // No queued/current song exists in the fresh Simulator install. The coordinator
        // consequently has no source to translate even while the display toggle is tested.
        app.library.open(directory: nil)
        let first = Song(id: "ui-smoke-a", title: "星光與海洋 — 測試歌曲", artistLine: "Fixture Artist", duration: 180)
        let second = Song(id: "ui-smoke-b", title: "Second Song", artistLine: "Fixture Artist", duration: 210)
        let third = Song(id: "ui-smoke-c", title: "Third Song (Live)", artistLine: "Fixture Artist", duration: 240)
        songs = [first, second, third]
        if testsBackgroundPlayback {
            backgroundAudio = try? await Task.detached(priority: .utility) {
                try Self.makeUITestWave(tone: true, seconds: Self.backgroundAudioDuration, sampleRate: 48_000)
            }.value
        }
        if testsQueueRestoration {
            app.player.resumePlaybackOnLaunch = false
            if let file = try? await Task.detached(priority: .utility, operation: { try Self.makeUITestWave() }).value {
                app.player.useUITestAudio(at: file, duration: 180)
            }
        }
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestCompactLyrics") {
            app.settings.compactBilingualPlayer = true
            app.lyricsTranslation.versions.installUITestVersions(for: first, playable: true)
            demoAudio = try? await Task.detached(priority: .utility) { try Self.makeUITestWave() }.value
        }
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestImmersiveMatrix") {
            app.settings.immersive = .init()
            // Install the same processing tap before opening the test asset. This
            // avoids making screenshot delivery depend on an AVFoundation output
            // reconfiguration in the middle of an already-playing item.
            app.player.setAudioVisualization(true, listener: UUID())
            demoAudio = try? await Task.detached(priority: .utility) { try Self.makeUITestWave(tone: true) }.value
            for (index, layout) in ImmersiveLayout.allCases.enumerated() {
                app.settings.immersive[layout].autoHide = 0
                app.settings.immersive[layout].spectrum = ImmersiveSpectrum.allCases[index]
                app.settings.immersive[layout].spectrumEnabled = true
                app.settings.immersive[layout].artwork = true
                app.settings.immersive[layout].artworkSize = 360
                app.settings.immersive[layout].originalSize = 80
            }
            app.lyricsTranslation.versions.installUITestVersions(for: first, playable: true, longLine: true)
        }
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestVisualizationGallery") {
            app.settings.immersive.last = .spectrum
            app.settings.immersive.performance = .detailed
            app.settings.immersive[.spectrum].bands = 0
            demoAudio = try? await Task.detached(priority: .utility) { try Self.makeUITestWave(tone: true, wideband: true) }.value
        }
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestTimedScroll") {
            app.settings.lyricsMotion = true
            app.settings.immersive.last = .theater
            app.settings.immersive[.theater].manualScroll = true
            app.settings.immersive[.theater].spectrumEnabled = false
            app.settings.immersive[.theater].translation = true
            app.lyricsTranslation.versions.installUITestVersions(for: first, playable: true, longLine: true, duet: true)
        }
        let plainReadingArgument = "-ChaiMusicUITestPlainReading="
        if let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(plainReadingArgument) }),
           let lineCount = Int(argument.dropFirst(plainReadingArgument.count)), (1...100).contains(lineCount) {
            app.settings.immersive.last = .spectrum
            app.settings.immersive[.spectrum].autoHide = 0
            app.settings.immersive[.spectrum].originalSize = 24
            app.settings.immersive[.spectrum].manualScroll = false
            app.settings.immersive[.spectrum].lyricsInteraction = .singleTap
            app.settings.immersive[.spectrum].artwork = false
            app.lyricsTranslation.versions.installUITestVersions(for: first, playable: true, plainLines: lineCount)
        }
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestImmersiveLock") {
            // Exercise the lock's five-second timer independently of the
            // optional timer for hiding unlocked transport controls.
            app.settings.immersive.last = .theater
            app.settings.immersive[.theater].showsSong = true
            app.settings.immersive[.theater].autoHide = 0
        }
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestAdvancedLyrics") {
            app.lyricsTranslation.versions.installUITestVersions(for: first)
        }
        for song in songs.reversed() { app.library.recordPlay(song) }
        func snapshot(_ id: String, _ title: String, _ songs: [Song], editable: Bool = true) -> CloudPlaylistSnapshot {
            .init(playlist: .init(id: id, title: title), rows: songs.enumerated().map {
                let row = "\(id)-\($0.offset)"
                return .init(id: row, song: $0.element, setVideoID: row)
            }, capabilities: .init(canAdd: editable, canRemove: editable, canRename: editable))
        }
        let largePlaylist = ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestLargePlaylist")
        let sourceSongs = largePlaylist ? (0..<600).map {
            Song(id: "ui-large-\($0)", title: "Cloud Song \($0)", artistLine: "Fixture Artist", duration: 30)
        } : [first, second]
        let snapshots = [snapshot("PLui-alpha", "Fixture Alpha", sourceSongs),
                         snapshot("PLui-beta", "Fixture Beta", [second, third]),
                         snapshot("PLui-read-only", "Fixture Read Only", [first], editable: false)]
        firstPlaylist = snapshots[0].playlist
        if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestAccountSync") {
            await app.accountWork?.value
            let id = app.roster.activeID
            app.library.mergeAccount(liked: songs, albums: [], playlists: snapshots.map(\.playlist), artists: [])
            var mirror = AccountMirror()
            mirror.liked = [first.id, second.id]
            mirror.playlists = Set(snapshots.map(\.id))
            app.mirrors[id] = mirror
            // Existing queue APIs seed a stopped queue without opening any stream.
            app.player.stop()
            app.player.restoreClearedUpcoming(songs)
            let boundary = UITestAccountSyncBoundary(
                profileID: id,
                response: AccountLibrary(liked: [first], playlists: snapshots.map(\.playlist)),
                queueIDs: app.player.queue.items.map(\.id),
                fails: ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestAccountSyncFailure"))
            accountSync = boundary
            app.testingAccountLibraryRead = { try await boundary.read() }
            app.testingAccountCatalogRead = { boundary.readCatalog(for: $0) }
            app.lastAccountSync[id] = Date()
            app.roster.addAccount(name: "UI account", handle: nil, photo: nil, datasyncId: "chaimusic-ui-sync", into: id)
            await app.music.accounts.activate(AccountSession(profileID: id,
                cookies: YouTubeCookies(header: "SID=ui-fixture; SAPISID=ui-fixture")))
        }
        let catalogFailure = ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestCatalogFailure")
        let catalogReader = UITestCatalogDiagnosticsReader(playlists: snapshots.map(\.playlist))
        let detailedReader: (@Sendable () async throws -> CloudPlaylistCatalogResult)?
        if testsCatalogDiagnostics { detailedReader = { try await catalogReader.read() } }
        else { detailedReader = nil }
        let unavailableCatalog: @Sendable () async throws -> [PlaylistSummary] = {
            throw URLError(.notConnectedToInternet)
        }
        let beforeRename: (@Sendable () async throws -> Void)?
        if let accountSync { beforeRename = { try await accountSync.holdCloudRename() } }
        else { beforeRename = nil }
        let transport = UITestCloudTransport(snapshots: snapshots, songs: songs + (largePlaylist ? sourceSongs : []),
            failFirstReadAfterAdd: ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestCloudReadbackFailure"),
            beforeRename: beforeRename)
        if let accountSync {
            let profileID = accountSync.profileID
            let emptyTransport = UITestCloudTransport(snapshots: [], songs: [])
            // System entity queries may resolve an older identifier after switching.
            // Keep every cloud operation on the account's test service as well.
            app.testingAccountPlaylistTransport = { $0 == profileID ? transport : emptyTransport }
        }
        app.cloudPlaylists.installUITestData(catalog: snapshots.map(\.playlist), snapshots: snapshots,
            transport: transport, like: { $0 },
            catalogReader: catalogFailure ? unavailableCatalog : nil, catalogResultReader: detailedReader)
        if catalogFailure || testsCatalogDiagnostics { await app.cloudPlaylists.refresh(force: true) }
        prepared = true
    }

    private var testsQueueRestoration: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-ChaiMusicUITestQueueSession=") }
    }

    private var testsCatalogDiagnostics: Bool {
        ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestCatalogDiagnostics")
    }

    private var queueRestorationFixture: some View {
        let player = app.player
        let queue = player.queue
        let ready = player.playbackStorage.structureSavedAt != nil
        return List {
            Text(verbatim: "\(queue.items.count)").accessibilityIdentifier("fixture.session.count")
            Text(verbatim: queue.orderFingerprint).accessibilityIdentifier("fixture.session.order")
            Text(verbatim: player.smartShuffleSettings.enabled ? "enabled" : "disabled")
                .accessibilityIdentifier("fixture.session.smartShuffle")
            Text(verbatim: queue.current?.id.uuidString ?? "none").accessibilityIdentifier("fixture.session.current")
            Text(verbatim: "\(queue.currentIndex ?? -1)").accessibilityIdentifier("fixture.session.index")
            Text(verbatim: "\(queue.session?.cycleNumber ?? 0)").accessibilityIdentifier("fixture.session.cycle")
            Text(verbatim: queue.session?.nextCycle == nil ? "no" : "yes")
                .accessibilityIdentifier("fixture.session.next")
            Text(verbatim: player.playbackStorage.pending ? "pending" : ready ? "saved" : "empty")
                .accessibilityIdentifier("fixture.session.disk")
            Text(verbatim: "\(Int(player.position()))").accessibilityIdentifier("fixture.session.position")
            Button("Start 529 Tracks") {
                let tracks = (0..<529).map { Song(id: "session-\($0)", title: "Session \($0)", artistLine: "Fixture", duration: 180) }
                player.autoplay = false
                let checkpoint = PlaylistQueueLoader.Checkpoint(firstPage: .init(songs: tracks, continuation: nil,
                    expectedCount: 529, title: "529 Track Fixture"))
                player.setSmartShuffle(true)
                player.playPlaylist(tracks, continuation: nil, shuffled: true, sourceID: "test-fixture", checkpoint: checkpoint)
                player.setRepeat(.all)
                player.pause()
            }
            .accessibilityIdentifier("fixture.session.start")
            Button("Select Track 450") {
                if player.queue.items.indices.contains(450) {
                    player.jump(to: player.queue.items[450].id)
                    player.pause()
                    player.seek(to: 42)
                }
            }
            .accessibilityIdentifier("fixture.session.jump")
            Button("Playback Integrity") { showsPlaybackIntegrity = true }
                .accessibilityIdentifier("fixture.session.report")
        }
        .navigationTitle("Queue restoration")
        .sheet(isPresented: $showsPlaybackIntegrity) { PlaybackIntegritySheet().environment(player) }
    }

    private var testsBackgroundPlayback: Bool {
        ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestBackgroundPlayback")
    }

    private func backgroundPlaybackFixture(audio: URL) -> some View {
        let player = app.player
        return List {
            Button("Start Background Audio") {
                let duration = Double(Self.backgroundAudioDuration)
                let songs = (0..<526).map {
                    Song(id: "background-\($0)", title: "Background \($0)", artistLine: "Fixture Artist", duration: duration)
                }
                player.useUITestAudio(at: audio, duration: duration)
                player.soundSettings.enhancement.setEnabled(true)
                player.autoplay = false
                player.setRepeat(.off)
                player.setSmartShuffle(true)
                player.playPlaylist(songs, continuation: nil, shuffled: true, sourceID: "background-fixture")
                player.advanceUITestQueue(by: 521)
                player.setRepeat(.all)
            }
            .accessibilityIdentifier("fixture.background.start")
            if ProcessInfo.processInfo.arguments.contains("-ChaiMusicUITestCaptureAudio") {
                NavigationLink { AudioEngineProView() } label: { Text(verbatim: "Open recording controls") }
                    .accessibilityIdentifier("fixture.background.recording")
                Button { player.next() } label: { Text(verbatim: "Advance offline audio") }
                    .accessibilityIdentifier("fixture.background.advance")
            }
            Text(verbatim: String(ProcessInfo.processInfo.processIdentifier))
                .accessibilityIdentifier("fixture.background.process")
            Text(verbatim: player.audioInformation.state.rawValue)
                .accessibilityIdentifier("fixture.background.playing")
            Text(verbatim: player.current?.id ?? "none")
                .accessibilityIdentifier("fixture.background.song")
            Text(verbatim: String(player.upcoming.count))
                .accessibilityIdentifier("fixture.background.upcoming")
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Text(verbatim: String(player.uiTestAudioPosition))
                    .accessibilityIdentifier("fixture.background.position")
                Text(verbatim: String(app.lyricsPreparation.observedInputPasses))
                    .accessibilityIdentifier("fixture.background.inputPasses")
                let audio = player.audioEnhancementTelemetry
                Text(verbatim: String(audio.measuredBlocks))
                    .accessibilityIdentifier("fixture.background.enhancementBlocks")
                Text(verbatim: audio.active ? audio.mode.rawValue : "inactive")
                    .accessibilityIdentifier("fixture.background.enhancementMode")
                Text(verbatim: String(audio.maximumModeFrames))
                    .accessibilityIdentifier("fixture.background.maximumFrames")
                Text(verbatim: audio.limit?.rawValue ?? "unrestricted")
                    .accessibilityIdentifier("fixture.background.enhancementLimit")
            }
        }
        .navigationTitle("Background Playback")
    }

    private nonisolated static func makeUITestWave(tone: Bool = false, wideband: Bool = false,
                                                  seconds: Int = 180, sampleRate: Int? = nil) throws -> URL {
        let sampleRate = sampleRate ?? (tone ? 44_100 : 8_000)
        let bytes = seconds * sampleRate * 2
        let waveform = wideband ? "wideband" : tone ? "tone" : "silence"
        let fm = FileManager.default
        let url = fm.temporaryDirectory.appendingPathComponent("chaimusic-ui-v2-\(waveform)-\(sampleRate)-\(seconds).wav")
        // The offline wave is deterministic. Reuse a complete file across
        // simulator relaunches and never publish a partially written fixture.
        if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == bytes + 44 { return url }
        let staged = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? fm.removeItem(at: staged) }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(bytes + 36))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(bytes))
        if tone {
            var seed: UInt64 = 731
            let pattern = (0..<sampleRate).map { index -> Int16 in
                let t = Double(index) / Double(sampleRate)
                let envelope = 0.52 + cos(2 * .pi * 3 * t) * 0.37
                var sample = sin(2 * .pi * 93 * t) * 0.32 + sin(2 * .pi * 740 * t) * 0.22
                    + sin(2 * .pi * 2840 * t) * 0.14
                if wideband {
                    seed = 2_862_933_555_777_941_757 &* seed &+ 3_037_000_493
                    sample += (Double(seed >> 48) / 65_535 - 0.5) * 0.21
                    sample += sin(2 * .pi * 40 * t) * 0.06
                }
                return Int16(32767 * envelope * sample).littleEndian
            }
            let chunk = pattern.withUnsafeBytes { Data($0) }
            try data.write(to: staged)
            let output = try FileHandle(forWritingTo: staged)
            defer { try? output.close() }
            try output.seekToEnd()
            for _ in 0..<seconds { try output.write(contentsOf: chunk) }
            try output.close()
        } else {
            data.append(Data(count: bytes))
            try data.write(to: staged)
        }
        if fm.fileExists(atPath: url.path) {
            if (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == bytes + 44 { return url }
            _ = try fm.replaceItemAt(url, withItemAt: staged)
        } else {
            try fm.moveItem(at: staged, to: url)
        }
        return url
    }

    private func recognizer(for song: Song) -> UITestMusicRecognizer {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-ChaiMusicUITestRecognitionDenied") { return UITestMusicRecognizer(.denied) }
        if arguments.contains("-ChaiMusicUITestRecognitionWaiting") { return UITestMusicRecognizer(.waiting) }
        if arguments.contains("-ChaiMusicUITestRecognitionNoMatch") { return UITestMusicRecognizer(.noMatch) }
        return UITestMusicRecognizer(.match(.init(title: song.title, artist: song.artistLine, duration: song.duration)))
    }
}

private actor UITestCatalogDiagnosticsReader {
    let playlists: [PlaylistSummary]
    private var reads = 0

    init(playlists: [PlaylistSummary]) { self.playlists = playlists }

    func read() async throws -> CloudPlaylistCatalogResult {
        reads += 1
        if reads == 1 { throw URLError(.notConnectedToInternet) }
        let attempt = reads
        try await Task.sleep(for: .seconds(attempt == 2 ? 4 : 8))
        if attempt == 2 {
            var diagnostics = CloudPlaylistCatalogDiagnostics(successfulPages: 1)
            diagnostics.recordFailure(MusicError.badResponse(503), page: 2)
            return .init(playlists: Array(playlists.prefix(1)), issues: [.pageRequestFailed], diagnostics: diagnostics)
        }
        return .init(playlists: playlists, diagnostics: .init(successfulPages: 2))
    }
}
#endif
