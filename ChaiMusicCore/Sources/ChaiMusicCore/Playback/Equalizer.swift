import Foundation

/// The equalizer's presets, as Music's Settings → EQ lists them: each a curve over ten bands
/// an octave apart, from 32 Hz to 16 kHz.
public enum EqualizerPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case off, acoustic, bassBooster, bassReducer, classical, dance, deep, electronic, hipHop, jazz, latin,
         loudness, lounge, piano, pop, rnb, rock, smallSpeakers, spokenWord, trebleBooster, trebleReducer, vocalBooster

    public var id: Self { self }

    public var title: String {
        switch self {
        case .off: NSLocalizedString("Off", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .acoustic: NSLocalizedString("Acoustic", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .bassBooster: NSLocalizedString("Bass Booster", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .bassReducer: NSLocalizedString("Bass Reducer", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .classical: NSLocalizedString("Classical", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .dance: NSLocalizedString("Dance", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .deep: NSLocalizedString("Deep", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .electronic: NSLocalizedString("Electronic", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .hipHop: NSLocalizedString("Hip-Hop", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .jazz: NSLocalizedString("Jazz", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .latin: NSLocalizedString("Latin", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .loudness: NSLocalizedString("Loudness", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .lounge: NSLocalizedString("Lounge", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .piano: NSLocalizedString("Piano", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .pop: NSLocalizedString("Pop", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .rnb: NSLocalizedString("R&B", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .rock: NSLocalizedString("Rock", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .smallSpeakers: NSLocalizedString("Small Speakers", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .spokenWord: NSLocalizedString("Spoken Word", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .trebleBooster: NSLocalizedString("Treble Booster", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .trebleReducer: NSLocalizedString("Treble Reducer", bundle: ChaiMusicLocalization.bundle, comment: "")
        case .vocalBooster: NSLocalizedString("Vocal Booster", bundle: ChaiMusicLocalization.bundle, comment: "")
        }
    }

    /// Decibels for each of `Equalizer.frequencies`.
    public var gains: [Float] {
        switch self {
        case .off: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case .acoustic: [4.5, 4.5, 3.5, 1, 1.5, 1.5, 3, 3.5, 3, 1.5]
        case .bassBooster: [5.5, 4.5, 3.5, 2.5, 1, 0, 0, 0, 0, 0]
        case .bassReducer: [-5.5, -4.5, -3.5, -2.5, -1, 0, 0, 0, 0, 0]
        case .classical: [4.5, 3.5, 3, 2.5, -1.5, -1.5, 0, 2, 3, 3.5]
        case .dance: [3.5, 6, 4.5, 0, 1.5, 3, 4.5, 4, 3, 0]
        case .deep: [4.5, 3.5, 1.5, 1, 3, 2.5, 1.5, -2, -3.5, -4.5]
        case .electronic: [4, 3.5, 1, 0, -2, 2, 1, 1.5, 4, 4.5]
        case .hipHop: [5, 4, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]
        case .jazz: [4, 3, 1.5, 2, -1.5, -1.5, 0, 1.5, 3, 3.5]
        case .latin: [4.5, 3, 0, 0, -1.5, -1.5, -1.5, 0, 3, 4.5]
        case .loudness: [6, 4, 0, 0, -2, 0, -1, -5, 5, 1]
        case .lounge: [-3, -1.5, -0.5, 1.5, 4, 2.5, 0, -1.5, 2, 1]
        case .piano: [3, 2, 0, 2.5, 3, 1.5, 3.5, 4.5, 3, 3.5]
        case .pop: [-1.5, -1, 0, 2, 4, 4, 2, 0, -1, -1.5]
        case .rnb: [2.5, 6.5, 5, 1.5, -2.5, -1.5, 2.5, 3, 3, 3.5]
        case .rock: [5, 4, 3, 1.5, -0.5, -1, 0.5, 2.5, 3.5, 4.5]
        case .smallSpeakers: [5.5, 4, 3.5, 2.5, 1, 0, -1, -2, -3, -4]
        case .spokenWord: [-3.5, -0.5, 0, 0.5, 3.5, 4.5, 5, 4, 2.5, 0]
        case .trebleBooster: [0, 0, 0, 0, 0, 1, 2.5, 3.5, 4.5, 5.5]
        case .trebleReducer: [0, 0, 0, 0, 0, -1, -2.5, -3.5, -4.5, -5.5]
        case .vocalBooster: [-1.5, -3, -3, 1.5, 3.5, 3.5, 3, 1.5, 0, -1.5]
        }
    }
}

/// The filters behind a preset: a low shelf, eight peaks an octave wide and a high shelf, and a
/// level cut so the curve's loudest point never pushes a loud master past full scale.
nonisolated enum Equalizer {
    static let frequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    struct Design: Sendable {
        var sections: [Biquad.Coefficients]
        /// Linear gain applied after the sections.
        var preamp: Float
        /// Explicit requested gain, separate from the conservative fixed fallback.
        /// Recovery is only allowed on a validated mono/stereo PCM path with a final limiter.
        var requestedPreamp: Float = 1
        var recoveryLimit: Float { max(1, requestedPreamp / max(preamp, 0.000_001)) }
    }

    /// Nil when the curve is flat: the song passes untouched.
    static func design(_ gains: [Float], sampleRate: Double) -> Design? {
        var sections: [Biquad.Coefficients] = []
        for (index, gain) in gains.prefix(frequencies.count).enumerated() where abs(gain) >= 0.05 {
            let frequency = frequencies[index]
            if index == 0 {
                sections.append(.lowShelf(frequency, gain: gain, sampleRate: sampleRate))
            } else if index == frequencies.count - 1 {
                sections.append(.highShelf(frequency, gain: gain, sampleRate: sampleRate))
            } else {
                sections.append(.peak(frequency, gain: gain, sampleRate: sampleRate))
            }
        }
        guard !sections.isEmpty else { return nil }
        let peak = peakResponse(sections, sampleRate: sampleRate)
        return Design(sections: sections, preamp: pow(10, -max(0, peak) / 20))
    }

    /// A fixed bank gives interactive curves stable filter histories, including flat bands.
    static func soundDesign(_ settings: SoundSettings, preset: EqualizerPreset, sampleRate: Double) -> Design {
        let value = settings.normalized
        let rate = sampleRate.isFinite && (8_000...384_000).contains(sampleRate) ? sampleRate : 48_000
        let gains = value.effectiveGains(preset: preset)
        let requested = value.enabled ? value.preampDB : 0
        guard gains.contains(where: { abs($0) >= 0.01 }) else {
            return Design(sections: [], preamp: pow(10, min(0, requested) / 20))
        }
        let sections: [Biquad.Coefficients] = gains.enumerated().map { index, gain in
            guard abs(gain) >= 0.01 else { return Biquad.Coefficients() }
            if index == 0 { return .lowShelf(frequencies[index], gain: gain, sampleRate: rate) }
            if index == frequencies.count - 1 { return .highShelf(frequencies[index], gain: gain, sampleRate: rate) }
            return .peak(frequencies[index], gain: gain, sampleRate: rate)
        }
        let peak = peakResponse(sections, sampleRate: rate)
        // A positive user preamp consumes existing headroom, rather than silently clipping.
        let safeDB = min(requested, -peak)
        return Design(sections: sections, preamp: pow(10, safeDB / 20),
                      requestedPreamp: pow(10, requested / 20))
    }

    /// The curve's highest point in decibels, over the audible range.
    static func peakResponse(_ sections: [Biquad.Coefficients], sampleRate: Double) -> Float {
        let top = min(20_000, sampleRate * 0.49)
        var peak = -Float.infinity
        for step in 0...240 {
            let frequency = 20 * pow(top / 20, Double(step) / 240)
            peak = max(peak, response(sections, at: frequency, sampleRate: sampleRate))
        }
        return peak
    }

    /// The sections' combined gain in decibels at one frequency.
    static func response(_ sections: [Biquad.Coefficients], at frequency: Double, sampleRate: Double) -> Float {
        let w = 2 * Double.pi * frequency / sampleRate
        let (c1, s1, c2, s2) = (cos(w), -sin(w), cos(2 * w), -sin(2 * w))
        var magnitude = 1.0
        for c in sections {
            let numRe = Double(c.b0) + Double(c.b1) * c1 + Double(c.b2) * c2
            let numIm = Double(c.b1) * s1 + Double(c.b2) * s2
            let denRe = 1 + Double(c.a1) * c1 + Double(c.a2) * c2
            let denIm = Double(c.a1) * s1 + Double(c.a2) * s2
            magnitude *= ((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm)).squareRoot()
        }
        return Float(20 * log10(magnitude))
    }
}

/// The Audio EQ Cookbook's peaking and shelving sections.
extension Biquad.Coefficients {
    /// A bell an octave wide.
    static func peak(_ frequency: Float, gain: Float, sampleRate: Double) -> Self {
        let (a, cosw, sinw) = terms(frequency, gain, sampleRate)
        let alpha = sinw / (2 * 1.41)
        let a0 = 1 + alpha / a
        return Self(b0: (1 + alpha * a) / a0, b1: -2 * cosw / a0, b2: (1 - alpha * a) / a0,
                    a1: -2 * cosw / a0, a2: (1 - alpha / a) / a0)
    }

    static func lowShelf(_ frequency: Float, gain: Float, sampleRate: Double) -> Self {
        let (a, cosw, sinw) = terms(frequency, gain, sampleRate)
        let beta = 2 * a.squareRoot() * sinw / 2 * Float(2).squareRoot()
        let a0 = (a + 1) + (a - 1) * cosw + beta
        return Self(b0: a * ((a + 1) - (a - 1) * cosw + beta) / a0,
                    b1: 2 * a * ((a - 1) - (a + 1) * cosw) / a0,
                    b2: a * ((a + 1) - (a - 1) * cosw - beta) / a0,
                    a1: -2 * ((a - 1) + (a + 1) * cosw) / a0,
                    a2: ((a + 1) + (a - 1) * cosw - beta) / a0)
    }

    static func highShelf(_ frequency: Float, gain: Float, sampleRate: Double) -> Self {
        let (a, cosw, sinw) = terms(frequency, gain, sampleRate)
        let beta = 2 * a.squareRoot() * sinw / 2 * Float(2).squareRoot()
        let a0 = (a + 1) - (a - 1) * cosw + beta
        return Self(b0: a * ((a + 1) + (a - 1) * cosw + beta) / a0,
                    b1: -2 * a * ((a - 1) + (a + 1) * cosw) / a0,
                    b2: a * ((a + 1) + (a - 1) * cosw - beta) / a0,
                    a1: 2 * ((a - 1) - (a + 1) * cosw) / a0,
                    a2: ((a + 1) - (a - 1) * cosw - beta) / a0)
    }

    private static func terms(_ frequency: Float, _ gain: Float, _ sampleRate: Double) -> (Float, Float, Float) {
        let f = min(frequency, Float(sampleRate) * 0.45)
        let w = 2 * Float.pi * f / Float(sampleRate)
        return (pow(10, gain / 40), cos(w), sin(w))
    }
}
