import Foundation

public enum AudioDiagnosticStatus: String, Equatable, Sendable {
    case idle, armed, recording, exporting, finished, failed
}

/// Linear gain factors applied by Player before the system route volume.
/// The tap's EQ, transition automation, and peak protection are measured separately.
public struct PlaybackOutputGains: Codable, Sendable {
    public let appGainBeforeNormalization: Float
    public let routeOutputCeiling: Float?
    public let normalizesVolume: Bool
    public let sourceLoudnessAboveTargetDB: Double?
    public let normalizationGain: Float
    public let basePlayerGain: Float
    public let crossfadeGain: Float
    public let outputReleaseGain: Float
    public let sharedMixBudgetGain: Float?
    public let finalPlayerGain: Float
}

/// A sampled observation, not a render-thread trace. Tap meters are independently
/// published snapshots; finalTapStartSeconds identifies the final PCM block.
struct AudioDiagnosticSample: Codable, Sendable {
    var elapsedSeconds: Double
    var positionSeconds: Double
    var durationSeconds: Double
    var playing: Bool
    var buffering: Bool
    var muted: Bool
    var appVolume: Float
    var style: String
    var requestedMode: String
    var comparisonDry: Bool
    var thermalState: Int
    var sourceCodec: String?
    var sourceBitrate: Int?
    var sourceSampleRate: Double?
    var sourceChannels: Int?
    var outputSampleRate: Double?
    var outputChannels: Int?
    var outputRoute: String?
    var localSource: Bool
    var telemetry: AudioEnhancementTelemetry
    var tapInterval: DiagnosticTapInterval? = nil
    var previousTapInterval: DiagnosticTapInterval? = nil
    var equalizerPreset: String? = nil
    var equalizerEnabled: Bool? = nil
    var customEQEnabled: Bool? = nil
    var equalizerGainsDB: [Float]? = nil
    var bassBoostDB: Float? = nil
    var requestedPreampDB: Float? = nil
    var appOutputLimit: Float? = nil
    var systemVolume: Float? = nil
    var effectivePlayerVolume: Float? = nil
    var playbackOutputGains: PlaybackOutputGains? = nil
    var playbackRate: Float? = nil
    var tapReadUptimeNanoseconds: UInt64? = nil
    var lastPlaybackFailureCode: String? = nil
    var decodedTrackSampleRate: Double? = nil
    var decodedTrackChannels: Int? = nil
    var sourceMimeType: String? = nil
    var sourceBitrateEstimated: Bool? = nil
    var sourceMetadataRecovered: Bool? = nil
    var spatialMode: String? = nil
    var spatialRouteConfirmed: Bool? = nil
    var spatialTrackingRequested: Bool? = nil
    var builtInSpeakerSpaceRequested: Bool? = nil
}

struct AudioDiagnosticSnapshot: Codable, Sendable {
    var schemaVersion = 2
    var capturedAt: Date
    var appVersion: String
    var buildNumber: String
    var songTitle: String?
    var sample: AudioDiagnosticSample
}

struct AudioDiagnosticCapture: Codable, Sendable {
    var schemaVersion = 2
    var coverage = DiagnosticCoverage()
    var summary: DiagnosticCaptureSummary?
    var approximatelyComplete: Bool?
    var captureID = UUID()
    var appVersion: String
    var buildNumber: String
    var startedAt: Date
    var endedAt: Date? = nil
    var songTitle: String
    var requestedIntervalSeconds = 0.25
    var startedMidSong: Bool
    var completionReason: String
    var samples: [AudioDiagnosticSample]
    var finalUnpolledTapInterval: DiagnosticTapInterval? = nil
    var finalTapPublicationMayBeIncomplete: Bool? = nil
    var wholeCaptureTapInterval: DiagnosticTapInterval? = nil

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return encoder
    }

    /// Long-form CSV: one row per observed snapshot; all telemetry fields
    /// are flattened into named columns, in raw units. Absent values stay empty.
    /// Cumulative histograms remain cumulative, not interval percentiles.
    func csv() throws -> String {
        var document = ""
        try writeCSV { document += $0 }
        return document
    }

    private func writeCSV(emit: (String) throws -> Void) throws {
        let encoder = Self.encoder()
        let iso = ISO8601DateFormatter()
        func flatten(_ value: Any, prefix: String, into result: inout [String: String]) {
            if let dictionary = value as? [String: Any] {
                for (key, item) in dictionary {
                    flatten(item, prefix: prefix.isEmpty ? key : prefix + "." + key, into: &result)
                }
            } else if let array = value as? [Any] {
                for (index, item) in array.enumerated() {
                    flatten(item, prefix: prefix + "." + String(index), into: &result)
                }
            } else if let number = value as? NSNumber {
                result[prefix] = number.stringValue
            } else if let string = value as? String {
                // Neutralize spreadsheet formula injection only for text cells.
                let first = string.trimmingCharacters(in: .whitespacesAndNewlines).first
                result[prefix] = first.map { "=+-@".contains($0) } == true ? "'" + string : string
            }
        }
        func row(_ sample: AudioDiagnosticSample, index: Int) throws -> [String: String] {
            let object = try JSONSerialization.jsonObject(with: encoder.encode(sample))
            var fields: [String: String] = [:]
            flatten(object, prefix: "", into: &fields)
            if index == samples.count - 1, let finalUnpolledTapInterval {
                let tail = try JSONSerialization.jsonObject(with: encoder.encode(finalUnpolledTapInterval))
                flatten(tail, prefix: "finalUnpolledTapInterval", into: &fields)
            }
            if index == samples.count - 1, let wholeCaptureTapInterval {
                let whole = try JSONSerialization.jsonObject(with: encoder.encode(wholeCaptureTapInterval))
                flatten(whole, prefix: "wholeCaptureTapInterval", into: &fields)
            }
            fields["captureID"] = captureID.uuidString
            fields["schemaVersion"] = String(schemaVersion)
            fields["startedAt"] = iso.string(from: startedAt)
            fields["endedAt"] = endedAt.map { iso.string(from: $0) }
            fields["requestedIntervalSeconds"] = String(requestedIntervalSeconds)
            fields["finalTapPublicationMayBeIncomplete"] = finalTapPublicationMayBeIncomplete.map(String.init)
            fields["startedMidSong"] = String(startedMidSong)
            fields["appVersion"] = appVersion
            fields["buildNumber"] = buildNumber
            fields["completionReason"] = completionReason
            fields["recordedSamples"] = String(coverage.observedSamples)
            fields["missingIntervals"] = String(coverage.missingIntervals)
            fields["discontinuities"] = String(coverage.discontinuities)
            fields["observedPlaybackSeconds"] = String(coverage.observedPlaybackSeconds)
            fields["maximumGapSeconds"] = String(coverage.maximumGapSeconds)
            fields["counterResets"] = String(coverage.counterResets)
            fields["approximatelyComplete"] = approximatelyComplete.map { String($0) } ?? "unknown"
            return fields
        }
        let first = ["elapsedSeconds", "positionSeconds", "durationSeconds", "playing", "buffering"]
        var columns = Set<String>()
        for (index, sample) in samples.enumerated() {
            try columns.formUnion(row(sample, index: index).keys)
        }
        let keys = first + columns.subtracting(first).sorted()
        func quote(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        try emit(keys.map(quote).joined(separator: ",") + "\r\n")
        for (index, sample) in samples.enumerated() {
            let fields = try row(sample, index: index)
            try emit(keys.map { quote(fields[$0] ?? "") }.joined(separator: ",") + "\r\n")
        }
    }

    func export(in storage: URL? = nil) throws -> (json: URL, csv: URL) {
        var finished = self
        var aggregate = DiagnosticCaptureSummary()
        for sample in samples {
            let t = sample.telemetry
            var values: [String: Double] = [:]
            func add(_ key: String, _ value: Double?) { if let value, value.isFinite { values[key] = value } }
            add("sourceRMS", t.sourceRMS.map(Double.init))
            add("enhancementRMS", t.outputRMS.map(Double.init))
            add("finalTapRMS", t.finalTapRMS.map(Double.init))
            add("finalTapSamplePeak", t.finalTapSamplePeak.map(Double.init))
            add("estimatedTruePeak", t.estimatedTruePeak.map(Double.init))
            add("eqRecoverySmoothedGain", t.eqRecoverySmoothedGain.map(Double.init))
            add("normalizationGain", sample.playbackOutputGains.map { Double($0.normalizationGain) })
            add("finalPlayerGain", sample.playbackOutputGains.map { Double($0.finalPlayerGain) })
            add("finalTapLimiterGain", t.finalTapLimiterGain.map(Double.init))
            add("waveformRepairStrength", t.waveformRepairStrength.map(Double.init))
            add("sourceMomentaryLUFS", t.sourceMomentaryLUFS.map(Double.init))
            add("outputMomentaryLUFS", t.outputMomentaryLUFS.map(Double.init))
            add("neuralMaxCorrectionDB", t.neuralEstimatedMaxCorrectionDB.map(Double.init))
            add("callbackAverageMicrosecondsCumulative", t.averageMicroseconds)
            add("callbackP99MicrosecondsCumulative", t.p99Microseconds)
            add("callbackMaxMicrosecondsCumulative", t.maxMicroseconds)
            aggregate.append(values: values, mode: t.mode.rawValue, limit: t.limit?.rawValue,
                             playing: sample.playing, buffering: sample.buffering,
                             blocks: t.measuredBlocks, overloads: t.overloads)
        }
        finished.summary = aggregate
        var wholeTap = DiagnosticTapInterval()
        for sample in samples {
            if let previous = sample.previousTapInterval { wholeTap.merge(previous) }
            if let interval = sample.tapInterval { wholeTap.merge(interval) }
        }
        if let finalUnpolledTapInterval { wholeTap.merge(finalUnpolledTapInterval) }
        finished.wholeCaptureTapInterval = wholeTap.blocks > 0 ? wholeTap : nil
        finished.approximatelyComplete = coverage.approximatelyComplete(duration: samples.last?.durationSeconds ?? 0, startsMidSong: startedMidSong)
        let directory = try Self.exportDirectory(in: storage)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        Self.excludeFromBackup(directory)
        let base = directory.appendingPathComponent("ChaiMusic-" + captureID.uuidString)
        let json = base.appendingPathExtension("json")
        let csv = base.appendingPathExtension("csv")
        let stagingCSV = directory.appendingPathComponent(".csv-" + captureID.uuidString)
        do {
            try? FileManager.default.removeItem(at: stagingCSV)
            guard FileManager.default.createFile(atPath: stagingCSV.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let file = try FileHandle(forWritingTo: stagingCSV)
            do {
                try finished.writeCSV { try file.write(contentsOf: Data($0.utf8)) }
                try file.close()
            } catch {
                try? file.close()
                throw error
            }
            try Self.encoder().encode(finished).write(to: json, options: .atomic)
            try FileManager.default.moveItem(at: stagingCSV, to: csv)
            Self.pruneExports(in: directory, retaining: json)
            return (json, csv)
        } catch {
            try? FileManager.default.removeItem(at: stagingCSV)
            try? FileManager.default.removeItem(at: json)
            try? FileManager.default.removeItem(at: csv)
            throw error
        }
    }

    private static func exportDirectory(in storage: URL?) throws -> URL {
        let support = try storage ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        return support.appendingPathComponent("ChaiMusic-Audio-Diagnostics", isDirectory: true)
    }

    private static func excludeFromBackup(_ directory: URL) {
        var mutableDirectory = directory
        var resource = URLResourceValues()
        resource.isExcludedFromBackup = true
        try? mutableDirectory.setResourceValues(resource)
    }

    private static func completedExports(in directory: URL) -> [URL] {
        let key = URLResourceKey.contentModificationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [key], options: [.skipsHiddenFiles])) ?? []
        return files.filter {
            $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix("ChaiMusic-")
                && FileManager.default.fileExists(atPath: $0.deletingPathExtension().appendingPathExtension("csv").path)
        }.sorted {
            let lhs = (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast
            return lhs > rhs
        }
    }

    static func mostRecentExport(in storage: URL? = nil) -> (json: URL, csv: URL)? {
        guard let directory = try? exportDirectory(in: storage),
              let latest = completedExports(in: directory).first else { return nil }
        return (latest, latest.deletingPathExtension().appendingPathExtension("csv"))
    }

    private static func pruneExports(in directory: URL, retaining current: URL) {
        for item in completedExports(in: directory).filter({ $0 != current }).dropFirst(2) {
            try? FileManager.default.removeItem(at: item)
            try? FileManager.default.removeItem(at: item.deletingPathExtension().appendingPathExtension("csv"))
        }
    }
}
