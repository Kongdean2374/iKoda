import Foundation

/// Statistics of observed 4 Hz samples, not per-PCM-frame or integrated loudness.
/// Welford accumulation is stable, and missing/nonfinite data never becomes zero.
struct DiagnosticMetricSummary: Codable, Sendable {
    private(set) var count = 0
    private(set) var minimum: Double?
    private(set) var maximum: Double?
    private(set) var mean: Double?
    private var m2: Double = 0
    private(set) var standardDeviation: Double?
    mutating func append(_ value: Double?) {
        guard let value, value.isFinite else { return }
        count += 1
        minimum = min(minimum ?? value, value)
        maximum = max(maximum ?? value, value)
        let old = mean ?? value
        let delta = value - old
        let next = old + delta / Double(count)
        mean = next
        m2 += delta * (value - next)
        standardDeviation = count > 1 ? sqrt(max(0, m2 / Double(count - 1))) : nil
    }
}

struct DiagnosticCaptureSummary: Codable, Sendable {
    var metric: [String: DiagnosticMetricSummary] = [:]
    var modeCounts: [String: Int] = [:]
    var limitCounts: [String: Int] = [:]
    var observedPlayingSamples = 0
    var observedBufferingSamples = 0
    var maximumMeasuredBlocks: UInt64 = 0
    var maximumOverloadCounter: UInt64 = 0
    mutating func append(values: [String: Double], mode: String, limit: String?, playing: Bool, buffering: Bool, blocks: UInt64, overloads: UInt64) {
        if playing { for (key, value) in values { metric[key, default: .init()].append(value) } }
        modeCounts[mode, default: 0] += 1
        if let limit { limitCounts[limit, default: 0] += 1 }
        if playing { observedPlayingSamples += 1 }
        if buffering { observedBufferingSamples += 1 }
        maximumMeasuredBlocks = max(maximumMeasuredBlocks, blocks)
        maximumOverloadCounter = max(maximumOverloadCounter, overloads)
    }
}
