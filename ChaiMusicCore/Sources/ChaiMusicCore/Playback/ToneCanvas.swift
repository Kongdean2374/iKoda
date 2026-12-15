import Foundation

/// Relative adjustments to a snapshot. A trip around the pad never compounds the curve.
public struct TonePoint: Equatable, Sendable {
    public let brightness: Float
    public let focus: Float

    public init(brightness: Float = 0, focus: Float = 0) {
        func axis(_ v: Float) -> Float { v.isFinite ? min(1, max(-1, v)) : 0 }
        self.brightness = axis(brightness)
        self.focus = axis(focus)
    }

    // Octave bands 32 Hz ... 16 kHz. Positive focus favours presence over bass.
    private static let tilt: [Float] = [-1, -1.5, -2, -1.5, -0.5, 0, 0.5, 1.5, 2.5, 2]
    private static let presence: [Float] = [-2.5, -3, -2, -1, 0, 1.5, 2.5, 1.5, 0, 0]

    public func applying(to base: SoundSettings, preset: EqualizerPreset) -> SoundSettings {
        guard base.enabled, self != TonePoint() else { return base }
        var result = base.normalized
        if !base.customEnabled { result.gains = preset.gains }
        result.customEnabled = true
        for i in result.gains.indices {
            let delta = brightness * Self.tilt[i] + focus * Self.presence[i]
            result.gains[i] += (delta * 4).rounded() / 4
        }
        return result.normalized
    }
}
