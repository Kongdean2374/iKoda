import Foundation
import os

/// AutoMix's diary: what each song measured, which transition was planned and why, and how
/// the handover actually went, and every time the sound stops (a pause, an audio
/// interruption, a route change, the player stopping or running out of audio while it
/// should play), since a silence heard after a transition may have nothing to do with it.
/// Always on, unlike `trace`, because tuning transitions means reading what happened after
/// hearing it. Lines go to the unified log (subsystem ChaiMusic,
/// category AutoMix), to standard output, and to `automix.log` beside the queue file.
public enum AutoMixLog {
    private static let logger = Logger(subsystem: "ChaiMusic", category: "AutoMix")
    private static let queue = DispatchQueue(label: "chaimusic.automix.log", qos: .utility)
    nonisolated(unsafe) private static var file: URL?
    private static let started = Date()
    private static let maximumBytes: UInt64 = 2_000_000

    /// Where the log file is, once the player has a folder.
    public static var fileURL: URL? { queue.sync { file } }

    static func configure(directory: URL?) {
        guard let directory else { return }
        let url = directory.appending(path: "automix.log")
        queue.async { file = url }
    }

    static func note(_ message: @autoclosure () -> String) {
        let line = message()
        logger.notice("\(line, privacy: .public)")
        let stamp = Self.stamp()
        print("[AutoMix \(stamp)] \(line)")
        queue.async {
            guard let file else { return }
            let data = Data("\(Date().formatted(.iso8601)) \(line)\n".utf8)
            // Diagnostics stay best-effort when the file is protected, removed, or storage is full.
            try? append(data, to: file)
        }
    }

    private static func append(_ data: Data, to file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else {
            try data.write(to: file, options: .atomic)
            return
        }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let end = try handle.seekToEnd()
        guard end + UInt64(data.count) > maximumBytes else {
            try handle.write(contentsOf: data)
            return
        }
        // Keep complete recent lines using bounded I/O, even after a long background session.
        try handle.seek(toOffset: end - min(end, maximumBytes / 2))
        var recent = try handle.read(upToCount: Int(maximumBytes / 2)) ?? Data()
        if let firstLineEnd = recent.firstIndex(of: 10) { recent.removeSubrange(recent.startIndex...firstLineEnd) }
        recent.append(data)
        try recent.write(to: file, options: .atomic)
    }

    private static func stamp() -> String {
        String(format: "%.3f", Date().timeIntervalSince(started))
    }
}

extension Double {
    /// Seconds or decibels as short log text.
    var s2: String { String(format: "%.2f", self) }
    var s1: String { String(format: "%.1f", self) }
}
