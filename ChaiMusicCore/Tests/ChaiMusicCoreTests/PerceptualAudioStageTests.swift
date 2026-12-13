import Foundation
import Testing
@testable import ChaiMusicCore

@Suite struct PerceptualAudioStageTests {
    @Test(arguments: [44_100.0, 48_000.0, 96_000.0])
    func silenceAndResetAreExact(rate: Double) {
        var stage = PerceptualAudioStage(rate: rate, stereo: true)
        for _ in 0..<4_096 {
            #expect(stage.run(left: .zero, right: .zero, dynamics: 1, transient: 1, width: 0.2, correlation: 1) == .zero)
        }
        _ = stage.run(left: SIMD4(0.1, 0.2, 0.4, 0.1), right: SIMD4(0.1, 0.2, -0.3, 0.1),
                      dynamics: 1, transient: 1, width: 0.2, correlation: 1)
        stage.reset()
        #expect(stage.run(left: .zero, right: .zero, dynamics: 1, transient: 1, width: 0.2, correlation: 1) == .zero)
    }

    @Test func bodyMaskingRequiresPresenceAndDoesNotBoostBass() {
        var stage = PerceptualAudioStage(rate: 48_000, stereo: false)
        let signal = SIMD4<Float>(0.1, 0.4, 0.12, 0.01)
        var residual = SIMD2<Float>.zero
        for _ in 0..<24_000 {
            residual = stage.run(left: signal, right: signal, dynamics: 1, transient: 0, width: 0, correlation: 1)
        }
        #expect(residual[0] < -0.005 && residual[0] > -0.05)
        #expect(residual[0] == residual[1])
        stage.reset()
        let bassOnly = SIMD4<Float>(0.4, 0, 0, 0)
        for _ in 0..<12_000 {
            residual = stage.run(left: bassOnly, right: bassOnly, dynamics: 1, transient: 1, width: 0.2, correlation: 1)
        }
        #expect(residual == .zero)
    }

    @Test func spatialResidualPreservesMonoFoldDownAndRejectsAntiPhase() {
        var stage = PerceptualAudioStage(rate: 48_000, stereo: true)
        var maxEffect: Float = 0
        for i in 0..<4_096 {
            let sample = Float(sin(Double(i) * 0.13)) * 0.4
            let l = SIMD4<Float>(0, 0, sample, 0)
            let r = SIMD4<Float>(0, 0, sample * 0.5, 0)
            let correction = stage.run(left: l, right: r, dynamics: 0, transient: 0, width: 0.2, correlation: 0.8)
            #expect(abs(correction[0] + correction[1]) < 0.000_001)
            #expect(correction[0].isFinite && abs(correction[0]) < 0.02)
            maxEffect = max(maxEffect, abs(correction[0]))
            let blocked = stage.run(left: l, right: r, dynamics: 0, transient: 0, width: 0.2, correlation: -1)
            #expect(blocked == .zero)
        }
        #expect(maxEffect > 0.000_1)
        stage.reset()
        let mono = SIMD4<Float>(0, 0, 0.2, 0)
        #expect(stage.run(left: mono, right: mono, dynamics: 0, transient: 0, width: 0.2, correlation: 1) == .zero)
    }
}
