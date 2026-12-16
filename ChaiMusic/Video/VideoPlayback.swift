import AVFoundation
import AVKit
import ChaiMusicCore
import SwiftUI

/// The one video player: what's on, its HLS stream on an AVPlayer, the state its controls draw
/// (time, playing, buffering), its settings (quality, speed, captions), picture in picture and
/// full screen, and keeping it out of the music's way: starting a video pauses the songs, and a
/// song starting pauses the video (AppModel). It outlives the watch page: leaving the page keeps
/// the video going in the mini player (the iPhone's tab bar accessory, the Mac's video bar),
/// remembers where each video got to, and at the end moves on to Up Next.
@MainActor
@Observable
final class VideoPlayback {
    private(set) var current: Video?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var time: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// The picture's shape once known: a portrait video goes full screen upright.
    private(set) var presentationSize: CGSize = .zero
    /// The video is floating in picture in picture: leaving its page doesn't pause it.
    private(set) var isInPictureInPicture = false
    var isFullScreen = false {
        didSet { if isFullScreen != oldValue { choosePictureInPictureSurface() } }
    }
    /// The heights this video comes in, tallest first.
    private(set) var qualities: [Int] = []
    /// The tallest picture allowed for this video, in lines; 0 follows the connection. Each
    /// video starts at the default quality (Settings); the player's menu changes only this one.
    private(set) var quality = 0
    /// Kept between videos, as YouTube keeps it.
    private(set) var speed: Float = 1
    /// The rate while a finger holds the video down; nil when nothing holds it.
    private(set) var boost: Float?
    /// The video's caption languages, from its stream; empty when it has none.
    private(set) var captions: [AVMediaSelectionOption] = []
    private(set) var caption: AVMediaSelectionOption?
    /// Where this video picked up from where it was left, for the "Resumed" note over it.
    private(set) var resumedFrom: TimeInterval?
    /// The video played to its end.
    private(set) var hasEnded = false
    /// What plays when this one ends: Up Next's first choice.
    private(set) var upNext: Video?
    /// Seconds until `upNext` starts, counting down after the end; nil when nothing is counting.
    private(set) var autoplayCountdown: Int?
    /// The last move to the next video that the player made by itself, so the page showing the
    /// one before follows it.
    private(set) var autoplayed: (from: String, to: Video)?
    /// The id of the watch page on screen, if any: with the playing video's page showing, the
    /// mini player steps away.
    private(set) var pageOnScreen: String?

    let player = AVPlayer()
    /// Audio-session arbitration uses actual video intent and native presentation state,
    /// including a buffered load or a PiP handoff that has not reported "playing" yet.
    var ownsAudioSession: Bool {
        intent.wantsToPlay || isLoading || isPlaying || isBuffering || hasExternalPresentation
            || player.rate > 0 || player.timeControlStatus != .paused
    }
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    /// The rates a hold can reach by sliding sideways.
    static let boostRange: ClosedRange<Float> = 1.25...3

    private let music: YouTubeMusic
    @ObservationIgnored private var intent = VideoPlaybackIntent()
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var countdown: Task<Void, Never>?
    @ObservationIgnored private var legible: AVMediaSelectionGroup?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var rateObserver: NSKeyValueObservation?
    @ObservationIgnored private var externalPlaybackObserver: NSKeyValueObservation?
    @ObservationIgnored private var pictureInPicture: AVPictureInPictureController?
    @ObservationIgnored private var pictureInPictureDelegate: PictureInPictureDelegate?
    @ObservationIgnored private var pictureInPictureStarting = false
    /// The layer picture in picture was last set up for. Kept here rather than read back from
    /// the controller, whose `playerLayer` on the Mac isn't the layer it was made with: comparing
    /// against that made a new controller (a slow call into the system) on every redraw.
    @ObservationIgnored private weak var pictureInPictureLayer: AVPlayerLayer?
    /// Each place the picture is drawn, by role; the one in front is picture in picture's.
    @ObservationIgnored private var surfaces: [SurfaceRole: WeakLayer] = [:]
    /// Where the current watched span began (seeks end one), for the account's history.
    @ObservationIgnored private var spanStart: TimeInterval = 0
    /// Seconds really played of this video, so a glance never counts as a watch.
    @ObservationIgnored private var playedSeconds: TimeInterval = 0
    @ObservationIgnored private var lastSpanReport = Date.distantPast
    @ObservationIgnored private var lastProgressSave: TimeInterval = -1
    /// Told when a video starts, for the profile's watched list.
    @ObservationIgnored var onWatch: ((Video) -> Void)?
    @ObservationIgnored var pauseMusic: (() -> Void)?
    /// The quality each video starts at (AppSettings.videoQuality).
    @ObservationIgnored var defaultQuality: () -> Int = { 0 }
    /// Where a video was left, to start it there again (the Library's progress).
    @ObservationIgnored var resumePosition: ((String) -> TimeInterval?)?
    /// How far a video has got: id, position, duration.
    @ObservationIgnored var onProgress: ((String, TimeInterval, TimeInterval) -> Void)?
    /// A span of the video watched, for the account's YouTube history: id, from, to, and whether
    /// the watch has stopped (paused, ended, left).
    @ObservationIgnored var onWatchSpan: ((String, TimeInterval, TimeInterval, Bool) -> Void)?
    /// Whether to move on at the end (AppSettings.autoplaysVideos).
    @ObservationIgnored var autoplays: () -> Bool = { true }

    /// A watch counts for the account's history once this much has really played (Android's 10 s).
    private static let qualifyingSeconds: TimeInterval = 10

    init(music: YouTubeMusic) {
        self.music = music
        player.allowsExternalPlayback = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main,
                                                      using: Self.ticker(for: self))
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main,
                                                             using: Self.endWatcher(for: self))
        rateObserver = player.observe(\.rate, options: [.old, .new], changeHandler: Self.rateWatcher(for: self))
        externalPlaybackObserver = player.observe(\.isExternalPlaybackActive, options: [.new],
                                                  changeHandler: Self.externalPlaybackWatcher(for: self))
    }

    /// Built outside the main actor's methods: AVFoundation calls it on the main queue, and it
    /// says so before touching the model.
    nonisolated private static func ticker(for playback: VideoPlayback) -> @Sendable (CMTime) -> Void {
        { [weak playback] _ in
            MainActor.assumeIsolated { playback?.tick(countPlaybackTime: true) }
        }
    }

    nonisolated private static func endWatcher(for playback: VideoPlayback) -> @Sendable (Notification) -> Void {
        { [weak playback] note in
            let item = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated { playback?.itemEnded(item) }
        }
    }

    nonisolated private static func rateWatcher(for playback: VideoPlayback) -> @Sendable (AVPlayer, NSKeyValueObservedChange<Float>) -> Void {
        { [weak playback] player, change in
            let stopped = (change.oldValue ?? 0) > 0 && change.newValue == 0
            let stoppedItem = stopped ? player.currentItem.map(ObjectIdentifier.init) : nil
            Task { @MainActor [weak playback] in playback?.tick(stoppedItem: stoppedItem) }
        }
    }

    nonisolated private static func externalPlaybackWatcher(for playback: VideoPlayback) -> @Sendable (AVPlayer, NSKeyValueObservedChange<Bool>) -> Void {
        { [weak playback] _, _ in
            Task { @MainActor [weak playback] in playback?.externalPresentationChanged() }
        }
    }

    private func tick(countPlaybackTime: Bool = false, stoppedItem: ObjectIdentifier? = nil) {
        let status = player.timeControlStatus
        var playing = status == .playing && player.rate > 0
        if player.rate > 0 {
            switch intent.observedPlaying(hasExternalPresentation: hasNativeExternalControls,
                                          isStartingPictureInPicture: pictureInPictureStarting) {
            case .continuePlayback: break
            case .resumeExternalPlayback: pauseMusic?()
            case .pause:
                // AV/PiP restoration can publish a rate without a new listener request.
                // Reject it before it can acquire video intent or pause the music.
                pausePlatformPlayback(updateState: false)
                playing = false
            }
        }
        let wasPlaying = isPlaying
        let receivedRateStop = stoppedItem != nil && player.rate == 0
            && player.currentItem.map(ObjectIdentifier.init) == stoppedItem
        if !playing, status == .paused,
           intent.observedNativePause(position: player.currentItem?.currentTime().seconds ?? .nan,
                duration: player.currentItem?.duration.seconds ?? .nan, isLoading: isLoading,
                hasEnded: hasEnded, hasExternalPresentation: hasNativeExternalControls,
                wasPlaying: wasPlaying, receivedRateStop: receivedRateStop) {
            // Native PiP/AirPlay pause must also cancel a pending seek/countdown. Keep
            // only this external presentation's permission for its native Play control.
            loading?.cancel()
            loading = nil
            cancelAutoplay()
            boost = nil
            player.cancelPendingPrerolls()
            player.currentItem?.cancelPendingSeeks()
        }
        if isPlaying != playing { isPlaying = playing }
        let buffering = intent.wantsToPlay && status == .waitingToPlayAtSpecifiedRate
        if isBuffering != buffering { isBuffering = buffering }
        updateAutomaticPictureInPicturePermission()
        let now = player.currentTime().seconds
        if now.isFinite, abs(now - time) > 0.2 { time = now }
        if let item = player.currentItem {
            let length = item.duration.seconds
            if length.isFinite, length != duration { duration = length }
            if item.presentationSize != presentationSize { presentationSize = item.presentationSize }
        }
        guard let id = current?.id, player.currentItem != nil else { return }
        if playing, countPlaybackTime { playedSeconds += 0.25 }
        // Where it got to: every few seconds while it plays, and as it stops.
        if !isLive, duration > 0, abs(time - lastProgressSave) >= 5 || (wasPlaying && !playing) {
            lastProgressSave = time
            onProgress?(id, time, duration)
        }
        if wasPlaying, !playing {
            reportSpan(final: true)
        } else if playing, Date().timeIntervalSince(lastSpanReport) >= 60 {
            // The first report files the video in history as soon as the watch counts; after
            // that, once a minute says how far it has got (and every pause, seek and end), which
            // keeps YouTube's red bar right without pinging it more than needed.
            reportSpan(final: false)
        }
    }

    /// The span since the last report, once the watch has played long enough to count.
    private func reportSpan(final: Bool) {
        guard let id = current?.id, playedSeconds >= Self.qualifyingSeconds else { return }
        let position = time
        // Nothing new since the last report (a pause right after a seek, say).
        guard abs(position - spanStart) >= 0.5 else { return }
        onWatchSpan?(id, spanStart, position, final)
        spanStart = position
        lastSpanReport = Date()
    }

    // MARK: Playing

    /// Presenting or restoring a watch page is not an explicit resume command.
    func prepareWatchPage(_ video: Video) {
        guard intent.canStartFromWatchPage(videoID: video.id) else {
            update(video)
            return
        }
        play(video)
    }

    /// Start `video`, unless it's already the one on.
    func play(_ video: Video) {
        guard intent.canStartPlayback(hasExternalPresentation: hasExternalPresentation) else { return }
        if current?.id == video.id, player.currentItem != nil || (isLoading && error == nil) {
            // Back on the same video's page, or the page catching up with an autoplay already
            // loading it: keep the details fresher, don't restart it.
            current = video.merged(over: current)
            return
        }
        finishCurrent()
        loading?.cancel()
        cancelAutoplay()
        player.pause()
        player.cancelPendingPrerolls()
        player.replaceCurrentItem(with: nil)
        current = video
        error = nil
        isLoading = true
        hasEnded = false
        resumedFrom = nil
        upNext = nil
        boost = nil
        time = 0
        duration = video.duration ?? 0
        presentationSize = .zero
        qualities = []
        captions = []
        caption = nil
        legible = nil
        quality = defaultQuality()
        let ticket = intent.begin(videoID: video.id)
        if hasExternalPresentation { intent.authorizeExternalControls() }
        spanStart = 0
        playedSeconds = 0
        lastSpanReport = .distantPast
        lastProgressSave = -1
        pauseMusic?()
        loading = Task {
            defer {
                if intent.accepts(ticket) { isLoading = false; loading = nil }
            }
            do {
                let stream = try await music.videoStream(video.id)
                guard !Task.isCancelled, intent.accepts(ticket), current?.id == video.id else { return }
                let item = AVPlayerItem(url: stream.url)
                item.externalMetadata = Self.metadata(for: video)
                item.preferredMaximumResolution = Self.limit(for: quality)
                qualities = stream.qualities
                player.replaceCurrentItem(with: item)
                player.defaultRate = speed
                // Back where it was left, as YouTube does; a live stream is always now.
                if !stream.isLive, let position = resumePosition?(video.id) {
                    await player.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                    guard !Task.isCancelled, intent.accepts(ticket), player.currentItem === item else { return }
                    time = position
                    spanStart = position
                    lastProgressSave = position
                    resumedFrom = position
                }
                guard !Task.isCancelled, intent.accepts(ticket), player.currentItem === item else { return }
                Self.activateVideoSession()
                isLoading = false
                player.play()
                onWatch?(video)
                await loadCaptions(of: item, ticket: ticket)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, intent.accepts(ticket), current?.id == video.id else { return }
                self.error = (error as? MusicError).map(Self.message) ?? String(localized: "This video couldn't be played.")
            }
        }
    }

    /// Details from the watch page fill in what the list row didn't have.
    func update(_ video: Video) {
        guard current?.id == video.id else { return }
        current = video.merged(over: current)
        player.currentItem?.externalMetadata = Self.metadata(for: video)
    }

    func togglePlay() {
        if intent.wantsToPlay && (isLoading || player.timeControlStatus != .paused) {
            pause(preservingExternalControls: hasNativeExternalControls)
            return
        }
        guard intent.canStartPlayback(hasExternalPresentation: hasExternalPresentation) else { return }
        guard let video = current else { return }
        // A load canceled by switching to music has no prepared item. Resume is a fresh,
        // explicit request rather than permission for the old network task to finish.
        guard let item = player.currentItem, item.status != .failed, error == nil else {
            retry()
            return
        }
        loading?.cancel()
        loading = nil
        isLoading = false
        let ticket = intent.begin(videoID: video.id)
        if hasExternalPresentation { intent.authorizeExternalControls() }
        pauseMusic?()
        cancelAutoplay()
        if hasEnded || (duration > 0 && time >= duration - 0.5) { seek(to: 0) }
        Self.activateVideoSession()
        player.playImmediately(atRate: boost ?? speed)
        if legible == nil {
            Task { await loadCaptions(of: item, ticket: ticket) }
        }
        tick()
    }

    /// Music selection and mode changes call the same cancellation path as an explicit
    /// video pause. The item/position stay available for a later explicit resume.
    func pause(preservingExternalControls: Bool = false) {
        intent.pause(preservingExternalControls: preservingExternalControls)
        pausePlatformPlayback()
    }

    private func pausePlatformPlayback(updateState: Bool = true) {
        loading?.cancel()
        loading = nil
        cancelAutoplay()
        isLoading = false
        isBuffering = false
        boost = nil
        player.pause()
        player.cancelPendingPrerolls()
        player.currentItem?.cancelPendingSeeks()
        if updateState { tick() }
    }

    /// Background inline playback is stopped, including unresolved loads and Up Next.
    /// Existing PiP/AirPlay stays authorized; coming back never calls Play.
    func applicationDidEnterBackground() {
        let external = hasExternalPresentation
        if external { intent.authorizeExternalControls() }
        let shouldPause = intent.enterBackground(hasExternalPresentation: external,
            mayContinueIntoPictureInPicture: pictureInPicture != nil && player.currentItem != nil
                && player.timeControlStatus == .playing && player.rate > 0,
            at: ProcessInfo.processInfo.systemUptime)
        if shouldPause { pausePlatformPlayback() }
    }

    func applicationDidBecomeActive() {
        intent.enterForeground()
        if !hasExternalPresentation { intent.revokeExternalControls() }
        tick()
    }

    func seek(to seconds: TimeInterval) {
        let target = max(0, duration > 0 ? min(seconds, duration) : seconds)
        // A jump ends the span watched so far; what was skipped is never claimed as seen.
        reportSpan(final: false)
        spanStart = target
        time = target
        hasEnded = false
        resumedFrom = nil
        cancelAutoplay()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(by seconds: TimeInterval) {
        seek(to: time + seconds)
    }

    func retry() {
        guard intent.canStartPlayback(hasExternalPresentation: hasExternalPresentation) else { return }
        guard let video = current else { return }
        current = nil
        play(video)
    }

    /// Done with the video: the mini player's close button. Where it got to is kept.
    func stop() {
        finishCurrent()
        intent.stop()
        loading?.cancel()
        loading = nil
        cancelAutoplay()
        player.pause()
        player.cancelPendingPrerolls()
        player.replaceCurrentItem(with: nil)
        current = nil
        isPlaying = false
        isLoading = false
        error = nil
        upNext = nil
        isFullScreen = false
    }

    /// The last of the old video's progress and history before another replaces it.
    private func finishCurrent() {
        guard let id = current?.id, player.currentItem != nil else { return }
        if !isLive, duration > 0 { onProgress?(id, time, duration) }
        if isPlaying { reportSpan(final: true) }
    }

    var isMuted: Bool {
        get { player.isMuted }
        set { player.isMuted = newValue }
    }

    // MARK: Hold to speed up

    /// A finger came down and stayed: faster until it lifts, from `rate`.
    func startBoost(_ rate: Float) {
        guard player.timeControlStatus != .paused, !isLive else { return }
        setBoost(rate)
    }

    func setBoost(_ rate: Float) {
        guard intent.wantsToPlay, player.currentItem != nil else { return }
        // Past 2× HLS needs the item to say it can.
        let ceiling: Float = player.currentItem?.canPlayFastForward == true ? Self.boostRange.upperBound : 2
        let rate = min(max(rate, Self.boostRange.lowerBound), ceiling)
        boost = rate
        player.rate = rate
    }

    func endBoost() {
        guard boost != nil else { return }
        boost = nil
        if player.rate != 0 { player.rate = speed }
    }

    // MARK: Up Next

    /// The watch page knows what YouTube would play next.
    func setUpNext(_ video: Video?, after id: String) {
        guard current?.id == id, video?.id != id else { return }
        upNext = video
    }

    /// The watch page showing `id` is on screen, or went away.
    func pageAppeared(_ id: String) {
        pageOnScreen = id
        choosePictureInPictureSurface()
    }

    func pageDisappeared(_ id: String) {
        if pageOnScreen == id { pageOnScreen = nil }
        choosePictureInPictureSurface()
    }

    /// The playing video's own page is showing: no mini player.
    var isOnItsPage: Bool { current != nil && pageOnScreen == current?.id }

    private func itemEnded(_ item: ObjectIdentifier?) {
        guard let item, let current = player.currentItem, ObjectIdentifier(current) == item else { return }
        hasEnded = true
        time = duration
        endBoost()
        tick()
        if let id = self.current?.id, !isLive, duration > 0 { onProgress?(id, duration, duration) }
        reportSpan(final: true)
        guard autoplays(), !isLive, let id = self.current?.id,
              let ticket = intent.beginAutoplay() else { return }
        countdown?.cancel()
        countdown = Task {
            defer {
                if intent.accepts(ticket) { autoplayCountdown = nil; countdown = nil }
            }
            if upNext == nil {
                // The page was never opened (or hadn't loaded): ask YouTube what's next.
                let page = try? await music.watchPage(id)
                guard !Task.isCancelled, intent.accepts(ticket), self.current?.id == id else { return }
                upNext = page?.next
            }
            guard !Task.isCancelled, intent.accepts(ticket), upNext != nil else { return }
            for remaining in stride(from: 5, through: 1, by: -1) {
                autoplayCountdown = remaining
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, intent.accepts(ticket), autoplays() else { return }
            }
            guard intent.accepts(ticket) else { return }
            playNext()
        }
    }

    /// Up Next now, skipping what's left of the countdown.
    func playNext() {
        guard intent.canStartPlayback(hasExternalPresentation: hasExternalPresentation) else { return }
        guard let next = upNext, let from = current?.id else { return }
        cancelAutoplay()
        play(next)
        autoplayed = (from, next)
    }

    func cancelAutoplay() {
        intent.cancelAutoplay()
        countdown?.cancel()
        countdown = nil
        autoplayCountdown = nil
    }

    /// A live stream has no end to scrub to.
    var isLive: Bool { current?.isLive == true }

    // MARK: Settings

    /// This video's quality, from the player's menu.
    func setQuality(_ lines: Int) {
        quality = lines
        player.currentItem?.preferredMaximumResolution = Self.limit(for: lines)
    }

    func setSpeed(_ rate: Float) {
        speed = rate
        player.defaultRate = rate
        if player.rate != 0 { player.rate = rate }
    }

    /// Captions in `option`'s language, or none.
    func setCaption(_ option: AVMediaSelectionOption?) {
        guard let item = player.currentItem, let legible else { return }
        item.select(option, in: legible)
        caption = option
    }

    private func loadCaptions(of item: AVPlayerItem, ticket: VideoPlaybackIntent.Ticket) async {
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible),
              !Task.isCancelled, intent.accepts(ticket), player.currentItem === item else { return }
        legible = group
        captions = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        caption = item.currentMediaSelection.selectedMediaOption(in: group)
    }

    // MARK: Picture in picture

    /// Where the picture can be drawn: the watch page, full screen, or the mini player.
    enum SurfaceRole {
        case page, fullScreen, mini
    }

    private struct WeakLayer {
        weak var layer: AVPlayerLayer?
    }

    /// A surface says where it draws. Cheap when nothing changed: it's called on every redraw.
    func register(_ layer: AVPlayerLayer, as role: SurfaceRole) {
        guard surfaces[role]?.layer !== layer else { return }
        surfaces[role] = WeakLayer(layer: layer)
        choosePictureInPictureSurface()
    }

    /// Picture in picture floats the surface in front: full screen, else the page, else the mini
    /// player. One rule here rather than each surface claiming it: two surfaces both claiming it
    /// took it from each other on every redraw, each time building a new controller.
    private func choosePictureInPictureSurface() {
        let front: SurfaceRole = isFullScreen ? .fullScreen : isOnItsPage ? .page : .mini
        guard let layer = surfaces[front]?.layer ?? surfaces[.page]?.layer else { return }
        // Never pull the source from under a floating video.
        guard !pictureInPictureStarting, pictureInPicture?.isPictureInPictureActive != true else { return }
        attach(layer)
    }

    /// The front picture's layer floats into picture in picture, by the button or on leaving the app.
    private func attach(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(), pictureInPictureLayer !== layer else { return }
        pictureInPictureLayer = layer
        let controller = AVPictureInPictureController(playerLayer: layer)
        let delegate = PictureInPictureDelegate { [weak self] controller, event in
            self?.pictureInPictureChanged(controller, event: event)
        }
        controller?.delegate = delegate
        pictureInPicture = controller
        pictureInPictureDelegate = delegate
        updateAutomaticPictureInPicturePermission()
    }

    /// Starting PiP protects a real transition while the actual controller is becoming
    /// active. A rate change alone is never evidence that a presentation exists.
    private var hasExternalPresentation: Bool {
        pictureInPictureStarting || hasNativeExternalControls
    }

    private var hasNativeExternalControls: Bool {
        pictureInPicture?.isPictureInPictureActive == true || player.isExternalPlaybackActive
    }

    private func updateAutomaticPictureInPicturePermission() {
        let allowed = player.currentItem != nil && !hasEnded &&
            ((intent.wantsToPlay && player.rate > 0)
             || intent.hasPictureInPictureContinuation(at: ProcessInfo.processInfo.systemUptime))
        if pictureInPicture?.canStartPictureInPictureAutomaticallyFromInline != allowed {
            pictureInPicture?.canStartPictureInPictureAutomaticallyFromInline = allowed
        }
    }

    private func externalPresentationChanged() {
        if hasExternalPresentation {
            intent.authorizeExternalControls()
        } else {
            intent.revokeExternalControls()
            if intent.isBackgrounded { pause() }
        }
        tick()
    }

    private func pictureInPictureChanged(_ controller: AVPictureInPictureController,
                                        event: PictureInPictureDelegate.Event) {
        guard pictureInPicture === controller else { return }
        switch event {
        case .willStart, .didStart:
            let continuation = intent.continueIntoPictureInPicture(at: ProcessInfo.processInfo.systemUptime)
            guard player.currentItem != nil,
                  intent.wantsToPlay || intent.hasExternalControlAuthorization else {
                pictureInPictureStarting = false
                isInPictureInPicture = false
                controller.stopPictureInPicture()
                updateAutomaticPictureInPicturePermission()
                return
            }
            pictureInPictureStarting = event == .willStart
            isInPictureInPicture = true
            intent.authorizeExternalControls()
            if continuation, player.currentItem?.status == .readyToPlay {
                // The handoff was authorized before backgrounding and no later music,
                // pause, selection or foreground event has superseded that generation.
                Self.activateVideoSession()
                player.playImmediately(atRate: speed)
            }
        case .stopped, .failed:
            pictureInPictureStarting = false
            isInPictureInPicture = false
            intent.cancelPictureInPictureContinuation()
            if !player.isExternalPlaybackActive {
                intent.revokeExternalControls()
                if intent.isBackgrounded { pause() }
            }
        }
        updateAutomaticPictureInPicturePermission()
    }

    var canPictureInPicture: Bool { pictureInPicture != nil }

    func togglePictureInPicture() {
        guard let pictureInPicture else { return }
        if pictureInPictureStarting || pictureInPicture.isPictureInPictureActive {
            pictureInPicture.stopPictureInPicture()
        } else {
            guard pictureInPicture.isPictureInPicturePossible else { return }
            intent.authorizeExternalControls(explicitPresentation: true)
            pictureInPictureStarting = true
            pictureInPicture.startPictureInPicture()
        }
    }

    // MARK: Helpers

    /// The songs' session is long-form audio, which iOS won't put a picture in picture over; a
    /// video plays as a movie. The songs' player sets its own policy back each time it starts.
    private static func activateVideoSession() {
        let session = AVAudioSession.sharedInstance()
        guard session.routeSharingPolicy != .default || session.mode != .moviePlayback else { return }
        try? session.setCategory(.playback, mode: .moviePlayback, policy: .default)
        try? session.setActive(true)
    }

    private static func message(_ error: MusicError) -> String {
        switch error {
        case .unplayable(let reason): reason ?? String(localized: "This video isn't available.")
        case .network: String(localized: "Couldn't connect. Check your connection and try again.")
        case .botCheck: String(localized: "YouTube is asking ChaiMusic to wait a moment. Try again shortly.")
        default: String(localized: "This video couldn't be played.")
        }
    }

    /// The largest frame a quality allows. Square, so it caps a portrait video's width the way it
    /// caps a landscape one's height: 720 allows 1280×720 and 720×1280, not 1920×1080.
    private static func limit(for lines: Int) -> CGSize {
        guard lines > 0 else { return .zero }
        let side = (CGFloat(lines) * 16 / 9).rounded(.up)
        return CGSize(width: side, height: side)
    }

    /// The title and channel the system shows for the video: picture in picture, AirPlay, the Lock Screen.
    private static func metadata(for video: Video) -> [AVMetadataItem] {
        func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value as NSString
            item.extendedLanguageTag = "und"
            return item.copy() as! AVMetadataItem
        }
        var items = [item(.commonIdentifierTitle, video.title)]
        if let channel = video.channel?.name { items.append(item(.commonIdentifierArtist, channel)) }
        return items
    }
}

/// Tells the model when picture in picture starts and stops.
private final class PictureInPictureDelegate: NSObject, AVPictureInPictureControllerDelegate {
    enum Event: Equatable { case willStart, didStart, stopped, failed }
    let changed: @MainActor (AVPictureInPictureController, Event) -> Void

    init(changed: @escaping @MainActor (AVPictureInPictureController, Event) -> Void) {
        self.changed = changed
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        changed(controller, .willStart)
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        changed(controller, .didStart)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        changed(controller, .stopped)
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        changed(controller, .failed)
    }
}

extension Video {
    /// This video's details, keeping what `other` (the same video) knew that this doesn't.
    func merged(over other: Video?) -> Video {
        guard let other, other.id == id else { return self }
        var video = self
        if video.channel?.avatar == nil, let avatar = other.channel?.avatar { video.channel?.avatar = avatar }
        if video.channel == nil { video.channel = other.channel }
        video.thumbnail = video.thumbnail ?? other.thumbnail
        video.duration = video.duration ?? other.duration
        video.views = video.views ?? other.views
        video.published = video.published ?? other.published
        return video
    }
}
