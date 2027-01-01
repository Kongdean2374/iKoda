import Foundation

public struct ResolvedStream: Sendable, Equatable {
    public var videoId: String
    public var url: URL
    /// The User-Agent of the client that resolved the URL; googlevideo binds a URL to its client.
    public var userAgent: String
    public var itag: Int
    public var contentLength: Int64?
    public var duration: TimeInterval?
    /// How far the track sits above YouTube's -14 LUFS target, when the format says.
    public var loudnessDb: Double?
    /// When googlevideo stops honouring the URL (its `expire` parameter).
    public var expiresAt: Date?
    /// The lighter format Data Saver picked: never kept as the song's file, which should be the best one.
    public var isDataSaver = false
    /// Declarations from the actual selected format; absent on legacy/local-only streams.
    public var metadata: AudioStreamMetadata? = nil
    /// In-memory identity of AudioStore's exact local bytes, never persisted or sent online.
    public var localFileVersion: UUID? = nil

    func isFresh(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) > 10 * 60
    }
}

/// How much audio to stream: YouTube's 128 kbps AAC, or its 48 kbps HE-AAC for metered networks.
public enum StreamQuality: String, CaseIterable, Sendable {
    case high, dataSaver
}

/// Turns a video id into a playable AAC URL.
///
/// One visionOS `/player` call under ChaiMusic's visitorData. Two refusals look
/// alike from here and need the same answer, one replacement of the token:
/// `/player` saying LOGIN_REQUIRED, and googlevideo serving the opening of the
/// file then 403 past it, which a single last-byte request catches before the
/// player is handed a URL that would stall a minute in. A replacement that is
/// refused too gets one attempt as Android VR, because a refusal can be tied
/// to the client identity; only a refusal there as well means the verdict is
/// on the network, so it is not repeated.
actor StreamResolver {
    private let session: URLSession
    private let identity: VisitorIdentity
    /// Both formats come from one `/player` answer, so both are kept and either is served.
    private struct Choices: Sendable {
        var best: ResolvedStream
        var light: ResolvedStream

        func pick(_ quality: StreamQuality) -> ResolvedStream { quality == .high ? best : light }
    }

    private var cache: [String: Choices] = [:]
    private struct AudioRequest {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Choices, Error>]
    }
    typealias AudioFetch = @Sendable (String) async throws -> (ResolvedStream, ResolvedStream)
    private let audioFetchOverride: AudioFetch?
    private var inFlight: [String: AudioRequest] = [:]
    var audioRequestCount: Int { inFlight.count }
    var audioSubscriberCount: Int { inFlight.values.reduce(0) { $0 + $1.waiters.count } }
    /// Test synchronization includes stale request completions rejected by the ID guard.
    private(set) var audioCompletionCount = 0
    private var videoCache: [String: VideoStream] = [:]

    init(session: URLSession, identity: VisitorIdentity, audioFetch: AudioFetch? = nil) {
        self.session = session
        self.identity = identity
        self.audioFetchOverride = audioFetch
    }

    func resolve(_ videoId: String, quality: StreamQuality = .high) async throws -> ResolvedStream {
        try Task.checkCancellation()
        if let cached = cache[videoId], cached.best.isFresh() { return cached.pick(quality) }
        let subscriber = UUID()
        let choices: Choices = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                if var request = inFlight[videoId] {
                    request.waiters[subscriber] = continuation
                    inFlight[videoId] = request
                    return
                }
                let requestID = UUID()
                let fetch = audioFetchOverride
                let task = Task.detached(priority: .userInitiated) { [weak self] in
                    guard let self else { return }
                    let result: Result<Choices, Error>
                    do {
                        try Task.checkCancellation()
                        let choices: Choices
                        if let fetch {
                            let (best, light) = try await fetch(videoId)
                            choices = Choices(best: best, light: light)
                        } else { choices = try await self.fetch(videoId) }
                        try Task.checkCancellation()
                        result = .success(choices)
                    } catch { result = .failure(error) }
                    await self.finishAudioRequest(videoId, requestID: requestID, result: result)
                }
                inFlight[videoId] = AudioRequest(id: requestID, task: task, waiters: [subscriber: continuation])
            }
        } onCancel: {
            Task { await self.cancelAudioSubscriber(subscriber, videoID: videoId) }
        }
        try Task.checkCancellation()
        return choices.pick(quality)
    }

    /// Cancels this caller immediately. A download sharing the same metadata/probe keeps
    /// its subscription; only the final caller leaving cancels the underlying task.
    private func cancelAudioSubscriber(_ subscriber: UUID, videoID: String) {
        guard var request = inFlight[videoID], let continuation = request.waiters.removeValue(forKey: subscriber) else { return }
        if request.waiters.isEmpty { inFlight[videoID] = nil; request.task.cancel() }
        else { inFlight[videoID] = request }
        continuation.resume(throwing: CancellationError())
    }

    private func finishAudioRequest(_ id: String, requestID: UUID, result: Result<Choices, Error>) {
        audioCompletionCount &+= 1
        guard let request = inFlight[id], request.id == requestID else { return }
        inFlight[id] = nil
        if case .success(let choices) = result {
            cache[id] = choices
            if cache.count > 200 { cache = cache.filter { $0.value.best.isFresh() } }
        }
        for continuation in request.waiters.values { continuation.resume(with: result) }
    }

    // MARK: Video

    /// A video's HLS manifest, from the same `/player` call: under the same bot check, so the same
    /// one replacement of a refused token. Cached until shortly before googlevideo stops honouring it.
    func resolveVideo(_ videoId: String) async throws -> VideoStream {
        if let cached = videoCache[videoId], cached.isFresh() { return cached }
        guard let token = await identity.current() else { throw MusicError.network }
        var stream = try await videoAttempt(videoId, token: token)
        if stream == nil {
            guard let fresh = await identity.replace(token), fresh != token else { throw MusicError.botCheck }
            stream = try await videoAttempt(videoId, token: fresh)
        }
        guard var stream else { throw MusicError.botCheck }
        // The manifest is a few KB; reading it names the qualities on offer.
        if let (data, response) = try? await session.data(from: stream.url), (response as? HTTPURLResponse)?.statusCode == 200 {
            stream.qualities = VideoStream.qualities(inMaster: String(decoding: data, as: UTF8.self))
        }
        videoCache[videoId] = stream
        if videoCache.count > 100 { videoCache = videoCache.filter { $0.value.isFresh() } }
        return stream
    }

    /// Nil for the bot check's two signatures: LOGIN_REQUIRED, and OK with nothing to stream.
    private func videoAttempt(_ videoId: String, token: String) async throws -> VideoStream? {
        let root = try await player(videoId, token: token)
        let status = root["playabilityStatus"]["status"].string ?? ""
        if status == "LOGIN_REQUIRED" { return nil }
        if !status.isEmpty, status != "OK" {
            throw MusicError.unplayable(root["playabilityStatus"]["reason"].nonEmpty)
        }
        guard let url = root["streamingData"]["hlsManifestUrl"].string.flatMap(URL.init(string:)) else { return nil }
        let expires = root["streamingData"]["expiresInSeconds"].double.map { Date().addingTimeInterval($0) }
        return VideoStream(videoId: videoId, url: url, isLive: root["videoDetails"]["isLive"].bool ?? false, expiresAt: expires)
    }

    func invalidate(_ videoId: String, refusedIdentity: Bool) async {
        cache[videoId] = nil
        if refusedIdentity, let token = await identity.cached {
            _ = await identity.replace(token)
        }
    }

    private func fetch(_ videoId: String) async throws -> Choices {
        try Task.checkCancellation()
        guard let token = await identity.current() else { throw MusicError.network }
        try Task.checkCancellation()
        switch try await attempt(videoId, token: token) {
        case .stream(let stream):
            return stream
        case .refused:
            try Task.checkCancellation()
            guard let fresh = await identity.replace(token), fresh != token else { throw MusicError.botCheck }
            try Task.checkCancellation()
            switch try await attempt(videoId, token: fresh) {
            case .stream(let stream): return stream
            case .refused:
                // The refusal can be tied to the visionOS identity itself, so the
                // last attempt speaks as Android VR before the network is blamed.
                switch try await attempt(videoId, token: fresh, client: .androidVR) {
                case .stream(let stream): return stream
                case .refused: throw MusicError.botCheck
                }
            }
        }
    }

    private enum Attempt {
        case stream(Choices)
        case refused
    }

    private func attempt(_ videoId: String, token: String, client: Client = .visionOS) async throws -> Attempt {
        try Task.checkCancellation()
        let root = try await player(videoId, token: token, client: client)
        try Task.checkCancellation()
        let status = root["playabilityStatus"]["status"].string ?? ""
        if status == "LOGIN_REQUIRED" { return .refused }
        if !status.isEmpty, status != "OK" {
            throw MusicError.unplayable(root["playabilityStatus"]["reason"].nonEmpty)
        }
        // OK without streamingData is the bot check's other signature.
        guard root["streamingData"].exists else { return .refused }
        guard let stream = Self.pickAudio(root, videoId: videoId, userAgent: client.userAgent) else {
            throw MusicError.unplayable(NSLocalizedString("No playable audio", bundle: ChaiMusicLocalization.bundle, comment: ""))
        }
        let choices = Choices(best: stream, light: Self.pickAudio(root, videoId: videoId, quality: .dataSaver, userAgent: client.userAgent) ?? stream)
        if await identity.isVetted(token) { return .stream(choices) }
        let probe = await servesLastByte(stream)
        try Task.checkCancellation()
        switch probe {
        case .some(false): return .refused
        case .some(true): await identity.markVetted(token)
        case .none: break
        }
        return .stream(choices)
    }

    /// The identities `player` speaks with: visionOS first, Android VR as the
    /// fallback. The resolved stream carries the speaking client's User-Agent,
    /// because googlevideo binds a URL to the client that asked for it.
    private enum Client {
        case visionOS, androidVR

        var name: String { self == .visionOS ? Clients.VisionOS.name : Clients.AndroidVR.name }
        var version: String { self == .visionOS ? Clients.VisionOS.version : Clients.AndroidVR.version }
        var id: String { self == .visionOS ? Clients.VisionOS.id : Clients.AndroidVR.id }
        var userAgent: String { self == .visionOS ? Clients.VisionOS.userAgent : Clients.AndroidVR.userAgent }

        func addFields(to client: inout [String: Any]) {
            switch self {
            case .visionOS:
                for (k, v) in Clients.VisionOS.fields { client[k] = v }
            case .androidVR:
                for (k, v) in Clients.AndroidVR.fields { client[k] = v }
                client["androidSdkVersion"] = Clients.AndroidVR.sdkVersion
            }
        }
    }

    private func player(_ videoId: String, token: String, client identity: Client = .visionOS) async throws -> JSON {
        var client: [String: Any] = [
            "clientName": identity.name, "clientVersion": identity.version,
            "hl": "en", "gl": "US", "utcOffsetMinutes": 0, "visitorData": token,
        ]
        identity.addFields(to: &client)
        let body: [String: Any] = [
            "videoId": videoId,
            "context": ["client": client],
            "contentPlaybackNonce": Self.nonce(16),
            "t": Self.nonce(12),
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        var request = URLRequest(url: URL(string: "https://youtubei.googleapis.com/youtubei/v1/player?key=\(Clients.apiKey)&prettyPrint=false")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(identity.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("2", forHTTPHeaderField: "X-Goog-Api-Format-Version")
        request.setValue(identity.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(identity.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(token, forHTTPHeaderField: "X-Goog-Visitor-Id")
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw MusicError.network
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let json = try? JSON(data: data) else { throw MusicError.badResponse(code) }
        return json
    }

    /// The last byte is refused under a walled token and served under a good
    /// one. Nil when the answer would prove nothing: no length, or a clip short
    /// enough to fit inside the window googlevideo serves either way.
    private func servesLastByte(_ stream: ResolvedStream) async -> Bool? {
        guard let length = stream.contentLength, length > 0, (stream.duration ?? 0) >= 120 else { return nil }
        var request = URLRequest(url: stream.url)
        request.timeoutInterval = 6
        request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=\(length - 1)-\(length - 1)", forHTTPHeaderField: "Range")
        guard let (_, response) = try? await session.data(for: request) else { return nil }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 206: return true
        case 403: return false
        default: return nil
        }
    }

    /// The best AAC/M4A audio-only format of the original soundtrack, or with Data Saver the
    /// lightest. AVPlayer cannot play the Opus/WebM formats, so they are never candidates.
    static func pickAudio(_ root: JSON, videoId: String, quality: StreamQuality = .high, userAgent: String = Clients.VisionOS.userAgent) -> ResolvedStream? {
        let formats = root["streamingData"]["adaptiveFormats"].array.filter {
            let mime = $0["mimeType"].string ?? ""
            return mime.hasPrefix("audio/mp4") && $0["url"].nonEmpty != nil
        }
        // A dubbed video carries several audio tracks; keep the default one.
        let originals = formats.filter { $0["audioTrack"]["audioIsDefault"].bool == true }
        let candidates = originals.isEmpty ? formats.filter { !$0["audioTrack"].exists } : originals
        let pool = candidates.isEmpty ? formats : candidates
        let byBitrate: (JSON, JSON) -> Bool = { ($0["bitrate"].int ?? 0) < ($1["bitrate"].int ?? 0) }
        guard let best = quality == .high ? pool.max(by: byBitrate) : pool.min(by: byBitrate),
              let url = best["url"].string.flatMap(URL.init(string:)) else { return nil }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let expire = query.first { $0.name == "expire" }?.value.flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
        let durationMs = best["approxDurationMs"].double
        return ResolvedStream(
            videoId: videoId,
            url: url,
            userAgent: userAgent,
            itag: best["itag"].int ?? 0,
            contentLength: best["contentLength"].string.flatMap { Int64($0) },
            duration: durationMs.map { $0 / 1000 } ?? root["videoDetails"]["lengthSeconds"].double,
            loudnessDb: best["loudnessDb"].double,
            expiresAt: expire,
            isDataSaver: quality == .dataSaver,
            metadata: AudioStreamMetadata(mimeType: best["mimeType"].nonEmpty,
                                          bitrate: best["bitrate"].int,
                                          sampleRate: best["audioSampleRate"].double,
                                          channels: best["audioChannels"].int))
    }

    private static func nonce(_ length: Int) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        return String((0..<length).map { _ in alphabet.randomElement()! })
    }
}
