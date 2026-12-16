import Foundation

/// Perceptual residual processor for the next engine. Works on the already
/// computed crossover bands, so the real-time path does not allocate or FFT
/// a second copy. All corrections are stereo linked and bounded. No claims
/// of source separation, measured HRTF, or recovery of missing source data.
struct PerceptualAudioStage {
    private let stereo: Bool
    private let fastCoefficient: Float
    private let slowCoefficient: Float
    private let gainCoefficient: Float
    private let phaseCoefficient: Float
    private var fast = SIMD4<Float>.zero
    private var slow = SIMD4<Float>.zero
    private var target = SIMD4<Float>.zero
    private var gain = SIMD4<Float>.zero
    private var centerEnergy: Float = 0
    private var focusTarget: Float = 0
    private var focus: Float = 0
    private var counter = 0
    private var phaseInput: Float = 0
    private var phaseOutput: Float = 0

    init(rate: Double, stereo: Bool) {
        self.stereo = stereo
        fastCoefficient = Float(1 - exp(-1 / (rate * 0.003)))
        slowCoefficient = Float(1 - exp(-1 / (rate * 0.080)))
        gainCoefficient = Float(1 - exp(-1 / (rate * 0.012)))
        phaseCoefficient = Float((tan(Double.pi * 650 / rate) - 1) /
                                 (tan(Double.pi * 650 / rate) + 1))
    }

    mutating func reset() {
        fast = .zero; slow = .zero; target = .zero; gain = .zero
        centerEnergy = 0; focusTarget = 0; focus = 0
        counter = 0; phaseInput = 0; phaseOutput = 0
    }

    /// Bands are the existing bass, body, presence and high-cut residuals.
    /// The result is an additive correction, not a replacement signal.
    @inline(__always) mutating func run(left: SIMD4<Float>, right: SIMD4<Float>,
                                        dynamics: Float, transient: Float,
                                        width: Float, correlation: Float,
                                        lowRateAAC: Bool = false) -> SIMD2<Float> {
        let energy = (left * left + right * right) * 0.5
        fast += (energy - fast) * fastCoefficient
        slow += (energy - slow) * slowCoefficient
        let center = (left[2] + right[2]) * 0.5
        centerEnergy += (center * center - centerEnergy) * slowCoefficient
        counter += 1
        if counter >= 64 {
            counter = 0
            let bass = slow[0], body = slow[1], presence = slow[2], high = slow[3]
            let total = bass + body + presence + high
            target = .zero
            focusTarget = 0
            if total > 0.000_004 {
                // Reduce excess masking energy, without boosting a presumed vocal
                // stem. Require actual presence-band energy before ducking body.
                let bodyShare = body / total
                let presenceShare = presence / total
                let masking = max(0, min(1, (bodyShare - 0.32) * 2.5))
                    * min(1, presenceShare * 8)
                // Lift only shared presence when body energy masks it. Reject
                // decorrelated ambience, opposite polarity and one-sided panning.
                let coherence = max(0, min(1, 2 * centerEnergy / max(presence, 0.000_001) - 1))
                if stereo {
                    focusTarget = 0.12 * dynamics * masking * coherence
                }
                target[1] -= 0.10 * dynamics * masking
                // Suppress unusually dominant sustained upper residuals; do not
                // infer a narrow resonant frequency from broad crossover energy.
                let highShare = high / total
                let harshness = max(0, min(1, (highShare - 0.30) * 2))
                target[3] -= 0.065 * dynamics * harshness
                // Low-rate AAC: back off sustained brightness and leave the
                // leading edge of cymbals intact. No fixed treble cut.
                let sustained = max(0, min(1, 2 - fast[3] / max(high, 0.000_001)))
                let glare = lowRateAAC ? sustained * min(1, max(0, (highShare - 0.09) * 5)) : 0
                target[3] -= 0.12 * dynamics * glare
                // Independently shape three attack envelopes; do not add a new
                // bass gain budget. Bass punch stays in the original engine.
                for index in 1..<4 {
                    let baseline = max(slow[index], 0.000_01)
                    let attack = max(0, min(1, (fast[index] / baseline - 1.8) * 0.5))
                    target[index] += 0.045 * transient * attack
                }
            }
        }
        gain += (target - gain) * gainCoefficient
        let l = left * gain
        let r = right * gain
        var a = l[0] + l[1] + l[2] + l[3]
        var b = r[0] + r[1] + r[2] + r[3]
        if stereo {
            focus += (focusTarget - focus) * gainCoefficient
            a += center * focus
            b += center * focus
            // An all-pass on existing upper-mid side content. Opposite
            // residuals cancel exactly on mono fold-down; no fake stereo is
            // synthesized from a centered mono signal or widened anti-phase.
            let side = (left[2] - right[2]) * 0.5
            let phased = phaseCoefficient * side + phaseInput - phaseCoefficient * phaseOutput
            phaseInput = side
            phaseOutput = phased
            let safeWidth = max(0, min(0.2, width)) * max(0, min(1, correlation))
            let correction = (phased - side) * safeWidth * 0.20
            a += correction; b -= correction
        }
        return SIMD2(a, stereo ? b : a)
    }
}

/// Reserve a fraction of the existing shelf budget for short kick attacks.
/// Never boost a sustained note or spend headroom already taken by EQ.
enum BassAttackBudget {
    @inline(__always) static func sustained(_ requested: Float, transient: Float) -> Float {
        min(requested, 1 - 0.18 * transient)
    }

    @inline(__always) static func punch(attack: Float, available: Float) -> Float {
        min(0.34, attack * 0.22, max(0, available))
    }
}
