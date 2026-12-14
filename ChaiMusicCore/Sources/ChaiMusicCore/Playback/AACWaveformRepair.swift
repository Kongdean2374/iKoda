import Foundation

enum AACRepairDetailPolicy {
    static func strength(configured: Float, highBandShare: Float?, tonalConcentration: Float?) -> Float {
        guard configured.isFinite, configured > 0 else { return 0 }
        let strength = min(1, configured)
        guard let highBandShare, highBandShare.isFinite, let tonalConcentration, tonalConcentration.isFinite else {
            return strength * 0.70
        }
        // Broadband high-frequency material already has energy in the
        // target band. Use less synthesized detail there and keep the full
        // correction for spectrally sparse passages.
        let treble = min(1, max(0, (highBandShare - 0.008) / 0.052))
        let diffuse = 1 - min(1, max(0, (tonalConcentration - 0.055) / 0.24))
        return strength * (1 - treble * (0.25 + 0.40 * diffuse))
    }
}

/// The output of a trained causal temporal network is a bounded residual. It
/// has no lookahead and runs on decoded PCM without creating per-frame storage.
struct AACWaveformRepair {
    struct Network {
        let linear, kernel0, kernel1, kernel2, kernel3: SIMD8<Float>
        let readout: SIMD4<Float>

        @inline(__always) func predict(_ input: SIMD8<Float>) -> Float {
            let hidden = SIMD4(
                (input * kernel0).sum(), (input * kernel1).sum(),
                (input * kernel2).sum(), (input * kernel3).sum()
            )
            let magnitude = hidden.replacing(with: -hidden, where: hidden .< .zero)
            let activated = hidden / (SIMD4(repeating: 1) + magnitude)
            return (input * linear).sum() + (activated * readout).sum()
        }
    }

    private struct Lane {
        var history = SIMD8<Float>.zero
        var filled = 0

        mutating func run(_ x: Float, network: Network) -> Float {
            let input = SIMD8<Float>(repeating: x) - history
            history = SIMD8(x, history[0], history[1], history[2], history[3], history[4], history[5], history[6])
            guard filled >= 8 else { filled += 1; return 0 }
            return min(0.025, max(-0.025, network.predict(input)))
        }
    }

    private var left = Lane()
    private var right = Lane()
    private let network: Network?
    private let stereo: Bool
    private let slew: Float
    private var wet: Float = 0
    private(set) var frames: UInt64 = 0
    private(set) var peak: Float = 0
    var supported: Bool { network != nil }

    init(rate: Double, stereo: Bool) {
        self.stereo = stereo
        network = switch rate {
        case 44_100: AACWaveformWeights.rate44100
        case 48_000: AACWaveformWeights.rate48000
        case 96_000: AACWaveformWeights.rate96000
        default: nil
        }
        slew = rate.isFinite && rate > 0 ? Float(1 - exp(-1 / (rate * 0.015))) : 1
    }

    mutating func reset() {
        left = Lane()
        right = Lane()
        wet = 0
        frames = 0
        peak = 0
    }

    mutating func run(_ a: Float, _ b: Float, enabled: Bool, strength: Float) -> SIMD2<Float> {
        guard let network, enabled || wet > 0 else { return .zero }
        guard abs(a) <= 8, abs(b) <= 8 else { reset(); return .zero }
        let target = enabled && strength.isFinite ? min(1, max(0, strength)) : 0
        wet += (target - wet) * slew
        if target == 0 && wet < 0.00001 {
            wet = 0
            left = Lane()
            right = Lane()
            return .zero
        }
        let l = left.run(a, network: network) * wet
        let r = stereo ? right.run(b, network: network) * wet : l
        if l != 0 || r != 0 { frames &+= 1 }
        peak = max(peak, abs(l), abs(r))
        return SIMD2(l, r)
    }
}
