import Foundation

/// Causal, additive refinement of the existing enhancement signal. All storage
/// is fixed-size and prepared before playback. The dry signal is not filtered
/// through a crossover bank, so there is no recombination/latency change.
/// Band decisions and gains are linked across stereo, preserving the image.
struct AdaptiveBandRefinement {
    private struct Channel {
        var mud: Biquad
        var box: Biquad
        var presence: Biquad
        var edge: Biquad
        var sub: Biquad
        var virtual: Biquad

        init(rate: Double) {
            mud = Self.band(260, q: 1.1, rate: rate)
            box = Self.band(560, q: 1.2, rate: rate)
            presence = Self.band(2_800, q: 1.15, rate: rate)
            edge = Self.band(6_300, q: 1.35, rate: rate)
            sub = Self.band(54, q: 1.0, rate: rate)
            virtual = Self.band(165, q: 1.15, rate: rate)
        }

        private static func band(_ hz: Double, q: Double, rate: Double) -> Biquad {
            let w = 2 * Double.pi * min(hz, rate * 0.42) / rate
            let alpha = sin(w) / (2 * q)
            let a0 = 1 + alpha
            return Biquad(coefficients: .init(b0: Float(alpha / a0), b1: 0,
                b2: Float(-alpha / a0), a1: Float(-2 * cos(w) / a0),
                a2: Float((1 - alpha) / a0)))
        }

        mutating func bands(_ sample: Float) -> SIMD4<Float> {
            SIMD4(mud.run(sample), box.run(sample), presence.run(sample), edge.run(sample))
        }

        mutating func bassResidual(_ seed: Float, scale: Float) -> Float {
            // Odd, bounded synthesis: an opposite-phase input produces an
            // opposite-phase residual. No subharmonics or stereo-to-mono fold.
            let normalized = max(-1, min(1, seed * scale))
            return virtual.run(seed * normalized * normalized)
        }

        mutating func reset() {
            mud.reset(); box.reset(); presence.reset(); edge.reset()
            sub.reset(); virtual.reset()
        }
    }

    private var left: Channel
    private var right: Channel
    private let stereo: Bool
    private let interval: Int
    private let attack: Float
    private let release: Float
    private let gainStep: Float
    private var frame = 0
    private var power = SIMD4<Float>(repeating: 0)
    private var total: Float = 0
    private var subPower: Float = 0
    private var fast = SIMD4<Float>(repeating: 0)
    private var slow = SIMD4<Float>(repeating: 0)
    private var broadband: Float = 0
    private var bassEnvelope: Float = 0
    private var target = SIMD4<Float>(repeating: 0)
    private var gains = SIMD4<Float>(repeating: 0)
    private var bassTarget: Float = 0
    private var bassGain: Float = 0
    private var bassScale: Float = 1
    private let thresholds = SIMD4<Float>(0.28, 0.24, 0.28, 0.16)
    private let cuts = SIMD4<Float>(0.16, 0.13, 0.10, 0.14)

    init(rate: Double, stereo: Bool) {
        self.stereo = stereo
        left = Channel(rate: rate); right = Channel(rate: rate)
        interval = max(1, Int(rate * 0.005))
        let dt = Double(interval) / rate
        attack = Float(1 - exp(-dt / 0.018))
        release = Float(1 - exp(-dt / 0.20))
        gainStep = Float(1 - exp(-1 / (rate * 0.045)))
    }

    mutating func reset() {
        left.reset(); right.reset()
        frame = 0; power = .zero; total = 0; subPower = 0
        fast = .zero; slow = .zero; broadband = 0; bassEnvelope = 0
        target = .zero; gains = .zero; bassTarget = 0; bassGain = 0; bassScale = 1
    }

    /// Returns only the small correction, not a replacement audio signal.
    /// bassRoom is the unused portion of the existing bass gain budget.
    mutating func run(_ a: Float, _ b: Float, dynamics: Float,
                      transient: Float, bassRoom: Float) -> SIMD2<Float> {
        let l = left.bands(a)
        let r = stereo ? right.bands(b) : l
        let subL = left.sub.run(a)
        let subR = stereo ? right.sub.run(b) : subL
        let energy = (a * a + b * b) * 0.5
        power += (l * l + r * r) * 0.5
        total += energy
        subPower += (subL * subL + subR * subR) * 0.5
        frame += 1

        if frame >= interval {
            let n = Float(frame)
            let mean = power / n
            let wide = total / n
            let low = subPower / n
            broadband += (wide - broadband) * (wide > broadband ? attack : release)
            bassEnvelope += (low - bassEnvelope) * (low > bassEnvelope ? attack : release)
            for i in 0..<4 {
                fast[i] += (mean[i] - fast[i]) * (mean[i] > fast[i] ? attack : release)
                slow[i] += (mean[i] - slow[i]) * release
                let share = fast[i] / max(0.000_001, broadband)
                // Reduce a dominant, potentially masking band rather than
                // indiscriminately boost its neighbors.
                let cut = min(cuts[i], max(0, share - thresholds[i]) * 0.24)
                target[i] = -cut * dynamics
                if i == 2 && share < thresholds[i] && slow[i] > 0.000_01 {
                    let onset = max(0, min(1, (fast[i] / slow[i] - 1.7) * 0.5))
                    target[i] += onset * min(0.045, (thresholds[i] - share) * 0.2) * transient
                }
            }
            if broadband < 0.000_025 { target = .zero }
            let subShare = bassEnvelope / max(broadband, 0.000_001)
            let evidence = max(0, min(1, (subShare - 0.12) / 0.35))
            // A small audible harmonic in the 100–250 Hz region can help
            // bass perception on small speakers. Do not generate bass in
            // recordings without meaningful existing sub-bass energy.
            bassTarget = bassEnvelope > 0.000_1
                ? min(0.18, max(0, bassRoom) * 0.24) * evidence : 0
            bassScale = 1 / max(0.10, sqrt(max(0, bassEnvelope)) * 1.7)
            frame = 0; power = .zero; total = 0; subPower = 0
        }
        gains += (target - gains) * gainStep
        bassGain += (bassTarget - bassGain) * gainStep
        let dl = l * gains
        let dr = r * gains
        let vL = left.bassResidual(subL, scale: bassScale)
        let vR = stereo ? right.bassResidual(subR, scale: bassScale) : vL
        let headroom = max(0, 1 - max(abs(a), abs(b)))
        let residualL = dl[0] + dl[1] + dl[2] + dl[3] + vL * bassGain * headroom
        let residualR = dr[0] + dr[1] + dr[2] + dr[3] + vR * bassGain * headroom
        return SIMD2(residualL, residualR)
    }
}
