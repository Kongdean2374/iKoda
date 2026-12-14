import Foundation

/// The speaker contour follows the existing level and band measurements. Its
/// extra energy sits in the audible upper-bass range and stays in the center.
struct SpeakerBassContour {
    private var upper, lower: Float
    private var upperState: Float = 0
    private var lowerState: Float = 0
    private var gain: Float = 0
    private let slew: Float

    var appliedGain: Float { gain }

    init(rate: Double) {
        upper = Self.coefficient(250, rate: rate)
        lower = Self.coefficient(88, rate: rate)
        slew = Float(1 - exp(-1 / (rate * 0.035)))
    }

    static func target(volume: Float, rms: Float, bassShare: Float, presenceShare: Float,
                       strength: Float, sharedBudget: Float) -> Float {
        guard rms > 0.004, sharedBudget > 0 else { return 0 }
        let quiet = min(1, max(0, (0.72 - volume) / 0.54))
        let space = 1 - min(1, max(0, (bassShare - 0.12) * 2.5))
        let presence = 1 - min(0.65, max(0, (presenceShare - 0.24) * 1.3))
        let headroom = 1 - min(1, rms * 1.8)
        return min(sharedBudget, (0.12 + 0.34 * quiet) * space * presence * headroom * strength)
    }

    mutating func reset() {
        upperState = 0
        lowerState = 0
        gain = 0
    }

    mutating func run(_ center: Float, target: Float, headroom: Float) -> Float {
        gain += (target - gain) * slew
        upperState += (center - upperState) * upper
        lowerState += (center - lowerState) * lower
        return min(headroom, max(-headroom, (upperState - lowerState) * gain))
    }

    fileprivate static func coefficient(_ hz: Double, rate: Double) -> Float {
        Float(1 - exp(-2 * .pi * hz / rate))
    }
}

/// A small, bandwidth-limited stereo side residual. Equal and opposite
/// adjustments retain the center exactly, including on mono fold-down.
struct SpeakerSpaceStage {
    private let upper, lower, slew: Float
    private var upperState: Float = 0
    private var lowerState: Float = 0
    private var wet: Float = 0
    private(set) var renderedFrames: UInt64 = 0
    var isRendering: Bool { wet > 0 }

    init(rate: Double) {
        upper = SpeakerBassContour.coefficient(5_600, rate: rate)
        lower = SpeakerBassContour.coefficient(650, rate: rate)
        slew = Float(1 - exp(-1 / (rate * 0.025)))
    }

    mutating func reset() {
        upperState = 0
        lowerState = 0
        wet = 0
        renderedFrames = 0
    }

    mutating func run(_ left: Float, _ right: Float, enabled: Bool) -> SIMD2<Float> {
        wet += ((enabled ? 0.27 : 0) - wet) * slew
        if !enabled && wet < 0.00001 {
            wet = 0
            upperState = 0
            lowerState = 0
            return SIMD2(left, right)
        }
        let mid = (left + right) * 0.5
        let side = (left - right) * 0.5
        upperState += (side - upperState) * upper
        lowerState += (side - lowerState) * lower
        // Keep the widening small in very wide or phase-opposed material,
        // and reserve the existing final limiter for true signal peaks.
        let phaseRoom = min(1, (abs(mid) + 0.015) / (abs(side) + 0.015))
        let peakRoom = max(0, 0.90 - max(abs(left), abs(right)))
        let residual = min(peakRoom, max(-peakRoom, (upperState - lowerState) * wet * phaseRoom))
        if enabled && abs(residual) > 0.000001 { renderedFrames &+= 1 }
        return SIMD2(left + residual, right - residual)
    }
}
