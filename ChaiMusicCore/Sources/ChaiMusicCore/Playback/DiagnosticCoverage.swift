import Foundation

/// Track coverage of the observed playhead, independent of the UI sampling clock.
/// Never interprets elapsed wall time while paused as recorded musical duration.
struct DiagnosticCoverage: Codable, Sendable {
    private(set) var observedPlaybackSeconds: Double = 0
    private(set) var maximumGapSeconds: Double = 0
    private(set) var missingIntervals = 0
    private(set) var discontinuities = 0
    private(set) var counterResets = 0
    private(set) var observedSamples = 0
    private(set) var firstPosition: Double?
    private(set) var lastPosition: Double?
    private var priorWall: Double?
    private var priorPlaying = false
    private var priorBlocks: UInt64?
    mutating func append(wall: Double, position: Double, playing: Bool, blocks: UInt64) {
        guard wall.isFinite, position.isFinite, wall >= 0, position >= 0 else { return }
        if firstPosition == nil { firstPosition = position }
        if let before = priorWall, let lastPosition {
            let dt = max(0, wall-before), dp = position-lastPosition
            maximumGapSeconds = max(maximumGapSeconds, dt)
            if dt > 0.65 { missingIntervals += 1 }
            if dp < -0.3 || dp > dt*2+0.5 { discontinuities += 1 }
            else if playing && priorPlaying && dt <= 0.65 { observedPlaybackSeconds += max(0, dp) }
        }
        if let priorBlocks, blocks < priorBlocks { counterResets += 1 }
        priorWall=wall; lastPosition=position; priorPlaying=playing; priorBlocks=blocks
        observedSamples+=1
    }
    func approximatelyComplete(duration: Double, startsMidSong: Bool) -> Bool {
        guard duration.isFinite, duration > 0, !startsMidSong, discontinuities == 0,
              missingIntervals == 0, counterResets == 0, let firstPosition, let lastPosition else { return false }
        return firstPosition <= 0.5 && lastPosition >= duration-0.75 && observedPlaybackSeconds >= max(0,duration-1.5)
    }
}
