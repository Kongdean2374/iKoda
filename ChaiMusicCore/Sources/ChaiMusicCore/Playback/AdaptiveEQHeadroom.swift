import Foundation

/// Recovers only the headroom unnecessarily reserved by the EQ's worst-case
/// response. The fixed EQ gain remains the safe fallback for unsupported taps.
/// One linked gain for both channels, no new user controls, allocations or delay.
/// Measures the already enhanced input, so it cannot undo upstream enhancement
/// loudness matching, downstream volume limits or transition fades.
struct AdaptiveEQHeadroom {
    private var dryMeter: MomentaryKWeighting
    private var eqMeter: MomentaryKWeighting
    private let interval: Int
    private let holdFrames: Int
    private let peakRelease: Float
    private let gainAttack: Float
    private let gainRelease: Float
    private var position = 0
    private var hold = 0
    private var peakEnvelope: Float = 0
    private var loudnessTarget: Float = 1
    private var ceiling: Float = 1
    private var reference: Float = 1
    private(set) var gain: Float = 1
    private(set) var appliedGain: Float = 1

    init(rate: Double, stereo: Bool) {
        dryMeter = MomentaryKWeighting(rate: rate, stereo: stereo)
        eqMeter = MomentaryKWeighting(rate: rate, stereo: stereo)
        interval = max(1, Int(rate * 0.1))
        holdFrames = max(1, Int(rate * 0.12))
        peakRelease = Float(exp(-1 / (rate * 0.75)))
        gainAttack = Float(1 - exp(-1 / (rate * 0.055)))
        gainRelease = Float(1 - exp(-1 / (rate * 0.55)))
    }

    mutating func configure(_ design: Equalizer.Design) {
        ceiling = min(64, design.recoveryLimit)
        reference = design.requestedPreamp
        // Do not reuse a previous EQ curve's loudness estimate.
        dryMeter.reset(); eqMeter.reset(); position = 0
        loudnessTarget = min(gain, ceiling)
    }

    mutating func reset() {
        dryMeter.reset(); eqMeter.reset(); position = 0; hold = 0
        peakEnvelope = 0; loudnessTarget = 1; gain = 1; appliedGain = 1
    }

    mutating func run(dryL: Float, dryR: Float, eqL: Float, eqR: Float) -> SIMD2<Float> {
        let peak = max(abs(eqL), abs(eqR))
        // Do not conceal corrupted/excessive PCM from the independent emergency guard.
        guard dryL.isFinite, dryR.isFinite, eqL.isFinite, eqR.isFinite, peak < 1.8 else {
            appliedGain = 1
            return SIMD2(eqL, eqR)
        }
        if ceiling <= 1, abs(gain - 1) < 0.000_01 {
            gain = 1
            appliedGain = 1
            return SIMD2(eqL, eqR)
        }
        dryMeter.run(dryL, dryR); eqMeter.run(eqL, eqR)
        if peak >= peakEnvelope {
            peakEnvelope = peak; hold = holdFrames
        } else if hold > 0 {
            hold -= 1
        } else {
            peakEnvelope = max(peak, peakEnvelope * peakRelease)
        }
        position += 1
        if position >= interval {
            position = 0
            // Gate quiet passages. Do not turn a falling noise floor into a
            // louder signal or keep re-normalizing an intentionally quiet verse.
            if let dry = dryMeter.energy, let equalized = eqMeter.energy,
               dry > 0.000_01, equalized > 0.000_000_1 {
                let match = Float(sqrt(dry / equalized)) * reference
                // Slight allowance for the desired EQ coloration, not a
                // separate target-volume normalizer. Never exceed explicit preamp.
                loudnessTarget = min(ceiling, max(1, match * 1.06))
            }
        }
        // Long peak memory and slower upward gain avoid following every kick.
        // Isolated transients are handled by the existing final lookahead limiter.
        let available = 0.90 / max(0.000_001, peakEnvelope)
        let target = min(ceiling, loudnessTarget, max(1, available))
        gain += (target - gain) * (target < gain ? gainAttack : gainRelease)
        // Reserve temporary peak room for the final linear limiter. Do not
        // soft clip before it, or apply this headroom gain after a fade.
        let safeGain = min(gain, 1.35 / max(0.000_001, peak))
        appliedGain = safeGain
        return SIMD2(eqL * safeGain, eqR * safeGain)
    }
}
