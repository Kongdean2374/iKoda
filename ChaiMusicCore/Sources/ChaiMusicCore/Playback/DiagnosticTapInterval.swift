import Foundation

/// Fixed-size accumulator for final PCM blocks; no arrays, allocations or locks.
/// Merged by the tap's existing non-blocking mailbox and drained only by the
/// diagnostic recorder. This is digital PCM before the OS mix, not acoustic SPL.
struct DiagnosticTapInterval: Codable, Equatable, Sendable {
    private(set) var blocks: UInt64 = 0
    private(set) var frames: UInt64 = 0
    private(set) var scalarSamples: UInt64 = 0
    private(set) var firstItemSeconds: Double?
    private(set) var lastItemSeconds: Double?
    private(set) var samplePeak: Float?
    private(set) var estimatedTruePeak: Float?
    private(set) var minEQRecoveryGain: Float?
    private(set) var maxEQRecoveryGain: Float?
    private(set) var minimumLimiterGain: Float?
    private(set) var maximumCallbackMicroseconds: Double?
    private(set) var overDeadlineBlocks: UInt64 = 0
    private(set) var clockDiscontinuities: UInt64 = 0
    private(set) var sampleSquareSum: Double = 0
    private(set) var callbackMicrosecondsSum: Double = 0
    private(set) var timedBlocks: UInt64 = 0
    private(set) var itemRMS: Double?
    private(set) var averageCallbackMicroseconds: Double?

    mutating func append(start: Double, end: Double, frames: Int, samples: Int,
                         squareSum: Double, peak: Float, truePeak: Float?, eqGain: Float?, maxEQGain: Float? = nil,
                         callbackMicroseconds: Double, deadlineMicroseconds: Double, minimumLimiterGain: Float? = nil) {
        guard start.isFinite, end.isFinite, end >= start, frames > 0, samples > 0,
              squareSum.isFinite, squareSum >= 0, peak.isFinite, peak >= 0 else { return }
        var block = Self()
        block.blocks = 1; block.frames = UInt64(frames); block.scalarSamples = UInt64(samples)
        block.firstItemSeconds = start; block.lastItemSeconds = end
        block.sampleSquareSum = squareSum; block.samplePeak = peak
        if let truePeak, truePeak.isFinite, truePeak >= 0 { block.estimatedTruePeak = truePeak }
        if let eqGain, eqGain.isFinite, eqGain >= 0 {
            block.minEQRecoveryGain = eqGain
            block.maxEQRecoveryGain = maxEQGain.flatMap { $0.isFinite && $0 >= eqGain ? $0 : nil } ?? eqGain
        }
        if let minimumLimiterGain, (0...1).contains(minimumLimiterGain) {
            block.minimumLimiterGain = minimumLimiterGain
        }
        if callbackMicroseconds.isFinite, callbackMicroseconds >= 0 {
            block.timedBlocks = 1; block.callbackMicrosecondsSum = callbackMicroseconds
            block.maximumCallbackMicroseconds = callbackMicroseconds
            if deadlineMicroseconds.isFinite, deadlineMicroseconds > 0, callbackMicroseconds > deadlineMicroseconds {
                block.overDeadlineBlocks = 1
            }
        }
        merge(block)
    }

    mutating func merge(_ newer: Self) {
        guard newer.blocks > 0 else { return }
        if let last = lastItemSeconds, let first = newer.firstItemSeconds, abs(first - last) > 0.005 {
            clockDiscontinuities &+= 1
        }
        if firstItemSeconds == nil { firstItemSeconds = newer.firstItemSeconds }
        lastItemSeconds = newer.lastItemSeconds
        blocks &+= newer.blocks; frames &+= newer.frames; scalarSamples &+= newer.scalarSamples
        timedBlocks &+= newer.timedBlocks; overDeadlineBlocks &+= newer.overDeadlineBlocks
        clockDiscontinuities &+= newer.clockDiscontinuities
        sampleSquareSum += newer.sampleSquareSum; callbackMicrosecondsSum += newer.callbackMicrosecondsSum
        if let v = newer.samplePeak { samplePeak = max(samplePeak ?? v, v) }
        if let v = newer.estimatedTruePeak { estimatedTruePeak = max(estimatedTruePeak ?? v, v) }
        if let v = newer.minEQRecoveryGain { minEQRecoveryGain = min(minEQRecoveryGain ?? v, v) }
        if let v = newer.maxEQRecoveryGain { maxEQRecoveryGain = max(maxEQRecoveryGain ?? v, v) }
        if let v = newer.minimumLimiterGain { minimumLimiterGain = min(minimumLimiterGain ?? v, v) }
        if let v = newer.maximumCallbackMicroseconds { maximumCallbackMicroseconds = max(maximumCallbackMicroseconds ?? v, v) }
        itemRMS = scalarSamples > 0 ? sqrt(sampleSquareSum / Double(scalarSamples)) : nil
        averageCallbackMicroseconds = timedBlocks > 0 ? callbackMicrosecondsSum / Double(timedBlocks) : nil
    }
}
