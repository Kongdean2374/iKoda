import Foundation

public enum AudioDiagnosticStatus: String, Equatable, Sendable {
    case idle, armed, recording, finished, failed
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
}

struct AudioDiagnosticCapture: Codable, Sendable {
    var schemaVersion = 1
    var captureID = UUID()
    var appVersion: String
    var buildNumber: String
    var startedAt: Date
    var songTitle: String
    var requestedIntervalSeconds = 0.25
    var startedMidSong: Bool
    var completionReason: String
    var samples: [AudioDiagnosticSample]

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
        let encoder = Self.encoder()
        func flatten(_ value: Any, prefix: String, into result: inout [String: String]) {
            if let dictionary = value as? [String: Any] {
                for (key, item) in dictionary {
                    flatten(item, prefix: prefix.isEmpty ? key : prefix + "." + key, into: &result)
                }
            } else if let number = value as? NSNumber {
                result[prefix] = number.stringValue
            } else if let string = value as? String {
                // Neutralize spreadsheet formula injection only for text cells.
                let first = string.trimmingCharacters(in: .whitespacesAndNewlines).first
                result[prefix] = first.map { "=+-@".contains($0) } == true ? "'" + string : string
            }
        }
        let rows = try samples.map { sample -> [String: String] in
            let object = try JSONSerialization.jsonObject(with: encoder.encode(sample))
            var fields: [String: String] = [:]
            flatten(object, prefix: "", into: &fields)
            return fields
        }
        let first = ["elapsedSeconds", "positionSeconds", "durationSeconds", "playing", "buffering"]
        let keys = first + Set(rows.flatMap { $0.keys }).subtracting(first).sorted()
        func quote(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return ([keys.map(quote).joined(separator: ",")] + rows.map { row in
            keys.map { quote(row[$0] ?? "") }.joined(separator: ",")
        }).joined(separator: "\r\n") + "\r\n"
    }

    func export() throws -> (json: URL, csv: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ChaiMusic-Audio-Diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = directory.appendingPathComponent("ChaiMusic-" + captureID.uuidString)
        let json = base.appendingPathExtension("json")
        let csv = base.appendingPathExtension("csv")
        do {
            try Self.encoder().encode(self).write(to: json, options: .atomic)
            try Data(self.csv().utf8).write(to: csv, options: .atomic)
            return (json, csv)
        } catch {
            try? FileManager.default.removeItem(at: json)
            try? FileManager.default.removeItem(at: csv)
            throw error
        }
    }
}
