import Foundation

/// Estimates a small correction to existing AAC band energy. Does not recover
/// missing bins, reverse codec artifacts or synthesize an unobserved master.
struct NeuralSpectralPolicy {
    private(set) var inferenceCount: UInt64 = 0
    private(set) var maxCorrectionDB: Float = 0
    // Prewarm generated weight storage before the render callback.
    private let backend: NeuralInferenceBackend?
    var metrics: NeuralInferenceMetrics? { backend?.metrics }
    var backendName: String? { backend?.name }
    var backendFailures: UInt64? { backend?.failures }
    init(backend: NeuralInferenceBackend? = NeuralInferenceBackend()) { self.backend = backend }
    mutating func reset() { inferenceCount = 0; maxCorrectionDB = 0; backend?.reset() }
    mutating func estimate(shares: SIMD16<Float>, strength: Float, lowRateAAC: Bool) -> SIMD16<Float> {
        maxCorrectionDB = 0
        guard let backend, lowRateAAC, strength.isFinite, strength > 0 else { return .zero }
        var total: Float = 0
        for i in 0..<16 {
            guard shares[i].isFinite, shares[i] >= 0 else { return .zero }
            total += shares[i]
        }
        guard total > 0.9, total < 1.1 else { return .zero }
        let prediction = backend.predict(shares / total)
        inferenceCount &+= 1
        var result = SIMD16<Float>.zero
        // No additional bass shelf; preserve shared bass budget. Do not amplify
        // a band with insufficient observed energy or outside the training domain.
        for i in 4..<15 where shares[i] > 0.000_001 {
            result[i] = min(1.2, max(-1.2, prediction[i] * min(1, strength) * 0.45))
            maxCorrectionDB = max(maxCorrectionDB, abs(result[i]))
        }
        return result
    }
}
