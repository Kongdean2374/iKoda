import ChaiMusicCore
import Observation
import SwiftUI
import UIKit

/// Observes playback/settings independently of a SwiftUI page. Covering or dismissing
/// Now Playing cannot cancel the song's translation or discard its shared snapshot.
@MainActor
@Observable
final class LyricsPreparationLifecycle {
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let coordinator: LyricsTranslationCoordinator
    @ObservationIgnored private var started = false
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var backgroundGeneration = UUID()
    @ObservationIgnored private var finishedSession = false
    @ObservationIgnored private var finishingCache = false
    @ObservationIgnored private var finishGeneration = UUID()
    @ObservationIgnored private var finishTask: Task<Void, Never>?
    private var foreground = false
    private var network = NetworkPath.shared.snapshot
    private var resourceRevision = 0
    private var memoryPressure = false
    @ObservationIgnored private var resourceObservers: [Task<Void, Never>] = []
    @ObservationIgnored private var lastInput: Input?
    private var background = false
    #if DEBUG
    @ObservationIgnored private(set) var observedInputPasses = 0
    #endif

    init(player: Player, library: Library, settings: AppSettings, coordinator: LyricsTranslationCoordinator) {
        self.player = player
        self.library = library
        self.settings = settings
        self.coordinator = coordinator
    }

    func start() {
        guard !started else { return }
        started = true
        resourceObservers.append(Task { [weak self] in
            for await network in NetworkPath.shared.updates() {
                guard let self else { return }
                self.network = network
            }
        })
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification,
                     UIApplication.didReceiveMemoryWarningNotification] {
            resourceObservers.append(Task { [weak self] in
                for await _ in NotificationCenter.default.notifications(named: name) {
                    guard let self else { return }
                    if name == UIApplication.didReceiveMemoryWarningNotification { self.memoryPressure = true }
                    self.resourceRevision &+= 1
                }
            })
        }
        observeInputs()
        observeCurrentWork()
    }

    deinit {
        for observer in resourceObservers { observer.cancel() }
    }

    func setScenePhase(_ phase: ScenePhase) {
        if phase == .active { memoryPressure = false }
        foreground = phase == .active
        background = phase == .background
    }

    /// Called synchronously before music releases its audio session. Stop admission now;
    /// use only the already granted finite assertion to finish the saved text checkpoint.
    func finishPlaybackSession() {
        guard !finishedSession else { return }
        finishedSession = true
        finishingCache = true
        let generation = UUID()
        finishGeneration = generation
        coordinator.setPlaybackSessionFinished(true)
        finishTask = Task { [weak self, coordinator] in
            await coordinator.flush()
            guard let self, self.finishGeneration == generation, self.finishedSession else { return }
            self.finishingCache = false
            self.finishTask = nil
            self.endBackgroundTask()
        }
    }

    /// A manual Player command is the only event that reopens this gate. Reconciliation
    /// on the next actor turn sees that command's final song/queue rather than the old one.
    func resumePlaybackSession() {
        guard finishedSession else { return }
        finishedSession = false
        finishGeneration = UUID()
        finishingCache = false
        finishTask = nil // An already queued durable write may finish; it cannot end a new assertion.
        coordinator.setPlaybackSessionFinished(false)
    }

    private func observeInputs() {
        #if DEBUG
        observedInputPasses += 1
        #endif
        // The request's inputs and the coordinator's output have separate observers.
        // Publishing a translation or changing its work state must not resubmit it.
        let input = withObservationTracking {
            let current = player.current
            _ = resourceRevision
            let constrained = network.isConstrained || network.isExpensive
            var limited = memoryPressure
            if ProcessInfo.processInfo.isLowPowerModeEnabled { limited = true }
            if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue { limited = true }
            return Input(current: current, instrumentals: Set(library.instrumentalSongs.keys),
                upcoming: player.upcomingLyricsSongs, sources: settings.lyricsSources,
                customSources: settings.customLyricsSources, automaticEnabled: settings.automaticLyricsTranslation,
                showsTranslation: settings.showsLyricsTranslation || settings.immersiveTranslationsVisible, foreground: foreground,
                background: background, lyricsRevision: coordinator.lyricsRevision, editRevision: coordinator.versions.editRevision,
                sessionFinished: player.isPlaybackSessionFinished, prefetchTranslation: settings.prefetchTranslations,
                prefetchLimit: settings.lyricsPrefetchLimit, cacheMegabytes: settings.lyricsCacheMegabytes, online: network.status != .offline,
                headroom: !limited, constrained: constrained, buffering: player.isBuffering)
        } onChange: { [weak self] in
            // Observation fires before the property mutation. Read the committed values
            // on the next main-actor turn and rearm the one-shot observation once.
            Task { @MainActor [weak self] in self?.observeInputs() }
        }
        guard input != lastInput else { return }
        lastInput = input
        if input.sessionFinished { finishPlaybackSession() } else { resumePlaybackSession() }
        coordinator.versions.setInstrumentals(input.instrumentals)
        coordinator.update(current: input.current, upcoming: input.upcoming, sources: input.sources,
            customSources: input.customSources, automaticEnabled: input.automaticEnabled,
            showsTranslation: input.showsTranslation, isForeground: input.foreground, prefetchTranslation: input.prefetchTranslation,
            prefetchLimit: input.prefetchLimit, allowed: input.foreground && input.online,
            hasHeadroom: input.headroom, constrained: input.constrained, buffering: input.buffering)
        coordinator.setCacheCapacity(megabytes: input.cacheMegabytes)
        updateBackgroundTask(isBackground: input.background, hasWork: coordinator.hasCurrentWork)
    }

    private func observeCurrentWork() {
        let hasWork = withObservationTracking { coordinator.hasCurrentWork } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.observeCurrentWork() }
        }
        updateBackgroundTask(isBackground: background, hasWork: hasWork)
    }

    /// Acquire time while current-song work is active, before suspension can begin.
    /// No speculative job gets an assertion; the OS still decides the time available.
    private func updateBackgroundTask(isBackground: Bool, hasWork: Bool) {
        #if !targetEnvironment(macCatalyst)
        if finishedSession {
            if !finishingCache { endBackgroundTask() }
            return
        }
        if !hasWork {
            endBackgroundTask()
            return
        }
        guard backgroundTask == .invalid else { return }
        let generation = UUID()
        backgroundGeneration = generation
        let granted = UIApplication.shared.beginBackgroundTask(withName: "Finish current lyrics translation") { [weak self] in
            // UIKit calls this synchronously on the main actor. End the assertion here,
            // rather than enqueueing cleanup after the expiration window has closed.
            guard let self, self.backgroundGeneration == generation else { return }
            self.coordinator.suspendForBackgroundExpiration()
            self.endBackgroundTask()
        }
        // A synchronous expiration cannot leave the just-returned identifier installed
        // after its owner has already ended. A late old expiration cannot touch a new one.
        guard backgroundGeneration == generation else {
            if granted != .invalid { UIApplication.shared.endBackgroundTask(granted) }
            return
        }
        backgroundTask = granted
        if backgroundTask != .invalid {
            coordinator.setBackgroundExecutionAllowed(true)
        } else {
            coordinator.setBackgroundExecutionAllowed(false)
            if isBackground { coordinator.suspendForBackgroundExpiration() }
        }
        #endif
    }

    private func endBackgroundTask() {
        backgroundGeneration = UUID()
        coordinator.setBackgroundExecutionAllowed(false)
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }

    private struct Input: Equatable {
        let current: Song?
        let instrumentals: Set<String>
        let upcoming: [Song]
        let sources: [LyricsSource]
        let customSources: [CustomLyricsSource]
        let automaticEnabled: Bool
        let showsTranslation: Bool
        let foreground: Bool
        let background: Bool
        let lyricsRevision: Int
        let editRevision: Int
        let sessionFinished: Bool
        let prefetchTranslation: Bool
        let prefetchLimit: Int
        let cacheMegabytes: Int
        let online: Bool
        let headroom: Bool
        let constrained: Bool
        let buffering: Bool
    }
}
