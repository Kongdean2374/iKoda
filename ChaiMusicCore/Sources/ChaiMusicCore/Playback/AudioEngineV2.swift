import Accelerate
import Foundation

/// Sixteen independently controlled constant-Q-ish residual bands. No dry
/// crossover or reconstructed block latency. The SIMD bank is driven by
/// the real stereo-power STFT evidence from EnhancementSpectrumAnalyzer.
struct AdaptiveSixteenBands {
    static let centers: [Double] = [45, 70, 110, 170, 260, 400, 630, 1000,
                                     1600, 2500, 3500, 4800, 6300, 8500, 11500, 15500]
    static func band(for hz: Double) -> Int {
        for i in 0..<15 where hz < sqrt(centers[i] * centers[i + 1]) { return i }
        return 15
    }
    private struct Lane {
        var x1: Float = 0, x2: Float = 0
        var y1 = SIMD16<Float>.zero, y2 = SIMD16<Float>.zero
        mutating func run(_ x: Float, b0: SIMD16<Float>, a1: SIMD16<Float>,
                          a2: SIMD16<Float>) -> SIMD16<Float> {
            let y = b0 * (x - x2) - a1 * y1 - a2 * y2
            x2 = x1; x1 = x; y2 = y1; y1 = y
            return y
        }
    }
    private var left = Lane(), right = Lane()
    private var b0 = SIMD16<Float>.zero, a1 = SIMD16<Float>.zero, a2 = SIMD16<Float>.zero
    private var target = SIMD16<Float>.zero, gains = SIMD16<Float>.zero
    private let stereo: Bool
    private let step: Float
    private var spatialTarget: Float = 0
    private var spatialGain: Float = 0
    private var sideHigh: Biquad
    private var sideLow: Biquad

    init(rate: Double, stereo: Bool) {
        self.stereo = stereo
        step = Float(1 - exp(-1 / (rate * 0.060)))
        sideHigh = Biquad(coefficients: .highPass(550, sampleRate: rate))
        sideLow = Biquad(coefficients: .lowPass(6_000, sampleRate: rate))
        for i in 0..<16 {
            let w = 2 * Double.pi * min(Self.centers[i], rate * 0.43) / rate
            let alpha = sin(w) / (2 * 1.8)
            b0[i] = Float(alpha / (1 + alpha))
            a1[i] = Float(-2 * cos(w) / (1 + alpha))
            a2[i] = Float((1 - alpha) / (1 + alpha))
        }
    }
    mutating func reset() {
        left = Lane(); right = Lane(); target = .zero; gains = .zero
        spatialTarget = 0; spatialGain = 0; sideHigh.reset(); sideLow.reset()
    }
    mutating func update(shares: SIMD16<Float>, dynamics: Float, transient: Float,
                         width: Float, correlation: Float, tonal: Float) {
        var total: Float = 0
        for i in 0..<16 { total += shares[i] }
        guard total > 0.1 else { target = .zero; spatialTarget = 0; return }
        for i in 0..<16 {
            let p = shares[i]
            let neighbor = (shares[max(0, i - 1)] + shares[min(15, i + 1)]) * 0.5
            // Low bass retains the old shared bass budget. Reduce excess
            // energy in mud/body and sharp regions; add small presence only
            // when real adjacent musical energy and phase permit it.
            let cap: Float = i < 4 ? 0.035 : i < 8 ? 0.15 : i < 12 ? 0.10 : 0.12
            let baseline: Float = i < 4 ? 0.55 : 0.20
            let dominant = max(0, p - max(baseline, neighbor * 1.65))
            var g = -min(cap, dominant * 0.65) * dynamics
            if i >= 8 && i <= 10 && p > 0.008 && p < 0.14 && tonal > 0.18 {
                g += min(0.035, max(0, neighbor - p) * 0.35) * transient
            }
            target[i] = g
        }
        // Stereo-linked band controls plus a separate, very small M/S
        // correction. Do not widen negative-correlation or near-mono audio.
        spatialTarget = stereo && correlation > 0.15 && correlation < 0.97
            ? width * min(1, (correlation - 0.15) * 2) * (1 - correlation) : 0
    }
    mutating func run(_ a: Float, _ b: Float) -> SIMD2<Float> {
        gains += (target - gains) * step
        spatialGain += (spatialTarget - spatialGain) * step
        let l = left.run(a, b0: b0, a1: a1, a2: a2) * gains
        let r = stereo ? right.run(b, b0: b0, a1: a1, a2: a2) * gains : l
        let side = stereo ? sideLow.run(sideHigh.run((a - b) * 0.5)) * spatialGain : 0
        return SIMD2(l.sum() + side, r.sum() - side)
    }
}

/// A 128-tap minimum-phase correction synthesized from a short-time
/// frequency mask. The first 64 coefficients are evaluated directly, and
/// the remaining 64 use actual FFT multiplication / inverse FFT overlap-add.
/// The tail is ready one block before it is due: no block buffering of the dry
/// signal, and no extra audio/lyric/AutoMix timestamp offset. Filter changes
/// are smoothed before kernel synthesis. This is causal partitioned filtering,
/// not a conventional delayed WOLA replacement of the full music signal.
final class CausalSpectralReconstruction {
    private static let hop = 64
    private static let designSize = 256
    private final class Lane {
        var history = [Float](repeating: 0, count: 128)
        var cursor = 0
        var position = 0
        var real = [Float](repeating: 0, count: 128)
        var imag = [Float](repeating: 0, count: 128)
        var current = [Float](repeating: 0, count: 64)
        var overlap = [Float](repeating: 0, count: 64)
        func reset() {
            cursor = 0; position = 0
            for i in history.indices { history[i] = 0; real[i] = 0; imag[i] = 0 }
            for i in current.indices { current[i] = 0; overlap[i] = 0 }
        }
        func run(_ x: Float, prefix: [Float], tailReal: [Float], tailImag: [Float], setup: FFTSetup) -> Float {
            cursor = (cursor + 63) & 63
            history[cursor] = x; history[cursor + 64] = x
            var direct: Float = 0
            history.withUnsafeBufferPointer { h in
                prefix.withUnsafeBufferPointer { k in
                    vDSP_dotpr(h.baseAddress! + cursor, 1, k.baseAddress!, 1, &direct, 64)
                }
            }
            let result = direct + current[position]
            real[position] = x
            position += 1
            if position == 64 {
                for i in 64..<128 { real[i] = 0 }
                for i in 0..<128 { imag[i] = 0 }
                Self.fft(&real, &imag, setup: setup, power: 7, inverse: false)
                for i in 0..<128 {
                    let a = real[i], b = imag[i]
                    real[i] = a * tailReal[i] - b * tailImag[i]
                    imag[i] = a * tailImag[i] + b * tailReal[i]
                }
                Self.fft(&real, &imag, setup: setup, power: 7, inverse: true)
                for i in 0..<64 {
                    current[i] = real[i] / 128 + overlap[i]
                    overlap[i] = real[i + 64] / 128
                }
                position = 0
            }
            return result
        }
        static func fft(_ real: inout [Float], _ imag: inout [Float], setup: FFTSetup,
                        power: vDSP_Length, inverse: Bool) {
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    vDSP_fft_zip(setup, &split, 1, power,
                                 FFTDirection(inverse ? FFT_INVERSE : FFT_FORWARD))
                }
            }
        }
    }
    private let setup: FFTSetup
    private let stereo: Bool
    private let rate: Double
    private let left = Lane(), right = Lane()
    private var prefix = [Float](repeating: 0, count: 64)
    private var tailReal = [Float](repeating: 0, count: 128)
    private var tailImag = [Float](repeating: 0, count: 128)
    private var real = [Float](repeating: 0, count: 256)
    private var imag = [Float](repeating: 0, count: 256)
    private let lowerBand: [Int]
    private let blend: [Float]
    private let tailTaper = (0..<64).map { index in
        index < 32 ? Float(1) : 0.5 + 0.5 * cos(Float.pi * Float(index - 32) / 32)
    }
    private static let dbToNepers = Float(log(10.0) / 20)
    private var smoothed = SIMD16<Float>.zero
    private var neural: NeuralSpectralPolicy
    var neuralMetrics: NeuralInferenceMetrics? { neural.metrics }
    var neuralInferenceCount: UInt64 { neural.inferenceCount }
    var neuralMaxCorrectionDB: Float { neural.maxCorrectionDB }
    var neuralBackendName: String? { neural.backendName }
    var neuralBackendFailures: UInt64? { neural.backendFailures }
    private(set) var active = false

    init?(rate: Double, stereo: Bool, neuralBackend: NeuralInferenceBackend? = nil) {
        guard rate >= 44_100, let fft = vDSP_create_fftsetup(8, FFTRadix(kFFTRadix2)) else { return nil }
        setup = fft; self.rate = rate; self.stereo = stereo
        neural = NeuralSpectralPolicy(backend: neuralBackend)
        neural.reset()
        let centers = AdaptiveSixteenBands.centers
        var bands = [Int](), fractions = [Float]()
        for i in 0...128 {
            let hz = max(centers[0], Double(i) * rate / 256)
            var low = 0
            while low < 14 && hz >= centers[low + 1] { low += 1 }
            let f = min(1, max(0, log(hz / centers[low]) / log(centers[low + 1] / centers[low])))
            bands.append(low); fractions.append(Float(f))
        }
        lowerBand = bands; blend = fractions
    }
    deinit { vDSP_destroy_fftsetup(setup) }
    func reset(clearNeural: Bool = true) {
        if clearNeural { neural.reset() }
        left.reset(); right.reset(); smoothed = .zero; active = false
        for i in prefix.indices { prefix[i] = 0 }
        for i in tailReal.indices { tailReal[i] = 0; tailImag[i] = 0 }
    }

    /// Spectral cuts have a modest, bounded transfer function; the separately
    /// measured nonlinear harmonic generator remains responsible for bandwidth
    /// expansion. Do not treat a low high-band share as proof of lost content.
    func update(shares: SIMD16<Float>, tonal: Float, strength: Float, lowRateAAC: Bool = false) {
        var requested = SIMD16<Float>.zero
        for i in 8..<15 {
            let p = shares[i]
            let adjacent = max(0.001, (shares[i - 1] + shares[i + 1]) * 0.5)
            let ratio = p / adjacent
            if p > 0.018 && ratio > 2.0 {
                requested[i] = -min(1.8, log2(ratio / 2) * 0.75)
                    * strength * max(0, 1 - tonal)
            }
        }
        // Attenuation only, no automatic treble lift. Changes are bounded per
        // analysis window, so old overlap tails cannot create large steps.
        // Model estimates relative spectral correction of existing AAC energy,
        // not lost waveform restoration. Keep all combined changes bounded.
        let learned = neural.estimate(shares: shares, strength: strength, lowRateAAC: lowRateAAC)
        for i in 4..<15 { requested[i] = min(1.2, max(-1.8, requested[i] + learned[i])) }
        smoothed += (requested - smoothed) * 0.24
        var maxCut: Float = 0
        for i in 0..<16 { maxCut = max(maxCut, abs(smoothed[i])) }
        if maxCut < 0.015 {
            if active { reset(clearNeural: false) }
            return
        }
        active = true
        for i in 0..<256 {
            let bin = min(i, 256 - i)
            let band = lowerBand[bin], f = blend[bin]
            let dB = smoothed[band] * (1 - f) + smoothed[band + 1] * f
            real[i] = dB * Self.dbToNepers
            imag[i] = 0
        }
        // Real cepstrum -> causal cepstrum -> complex minimum-phase response.
        Lane.fft(&real, &imag, setup: setup, power: 8, inverse: true)
        for i in 0..<256 {
            real[i] *= i == 0 || i == 128 ? 1 / 256 : i < 128 ? 2 / 256 : 0
            imag[i] = 0
        }
        Lane.fft(&real, &imag, setup: setup, power: 8, inverse: false)
        for i in 0..<256 {
            let magnitude = exp(real[i]), phase = imag[i]
            real[i] = magnitude * cos(phase)
            imag[i] = magnitude * sin(phase)
        }
        Lane.fft(&real, &imag, setup: setup, power: 8, inverse: true)
        for i in 0..<64 {
            prefix[i] = real[i] / 256 - (i == 0 ? 1 : 0)
            tailReal[i] = real[i + 64] / 256 * tailTaper[i]
            tailReal[i + 64] = 0
        }
        for i in 0..<128 { tailImag[i] = 0 }
        Lane.fft(&tailReal, &tailImag, setup: setup, power: 7, inverse: false)
    }
    func run(_ a: Float, _ b: Float) -> SIMD2<Float> {
        guard active else { return .zero }
        let l = left.run(a, prefix: prefix, tailReal: tailReal, tailImag: tailImag, setup: setup)
        let r = stereo ? right.run(b, prefix: prefix, tailReal: tailReal, tailImag: tailImag, setup: setup) : l
        return SIMD2(l, r)
    }
}

/// BS.1770 K-weighting design at the actual PCM sample rate. A 400 ms
/// momentary measure advances on 100 ms boundaries. No integrated programme
/// gate or loudness certification is implied by this live comparison meter.
struct MomentaryKWeighting {
    private struct Lane {
        var shelf: Biquad
        var highPass: Biquad
        init(rate: Double) {
            let k = tan(Double.pi * 1681.974450955533 / rate)
            let q = 0.7071752369554196
            let vh = pow(10.0, 3.999843853973347 / 20)
            let vb = pow(vh, 0.4996667741545416)
            let a = 1 + k / q + k * k
            shelf = Biquad(coefficients: .init(b0: Float((vh + vb * k / q + k*k) / a),
                b1: Float(2 * (k*k - vh) / a), b2: Float((vh - vb*k/q + k*k) / a),
                a1: Float(2 * (k*k - 1) / a), a2: Float((1 - k/q + k*k) / a)))
            let h = tan(Double.pi * 38.13547087602444 / rate)
            let r = 0.5003270373238773
            let z = 1 + h/r + h*h
            highPass = Biquad(coefficients: .init(b0: 1, b1: -2, b2: 1,
                a1: Float(2 * (h*h - 1) / z), a2: Float((1 - h/r + h*h) / z)))
        }
        mutating func run(_ x: Float) -> Float {
            let y = shelf.run(x)
            return highPass.run(y)
        }
        mutating func reset() { shelf.reset(); highPass.reset() }
    }
    private var left: Lane, right: Lane
    private let stereo: Bool
    private let blockFrames: Int
    private var power = SIMD4<Double>.zero
    private var sum = 0.0
    private var position = 0, index = 0, completed = 0
    private(set) var energy: Double?
    var lufs: Float? {
        energy.flatMap { $0 > 0.000_000_1 ? Float(-0.691 + 10 * log10($0)) : nil }
    }
    init(rate: Double, stereo: Bool) {
        self.stereo = stereo; blockFrames = max(1, Int((rate * 0.1).rounded()))
        left = Lane(rate: rate); right = Lane(rate: rate)
    }
    mutating func reset() {
        left.reset(); right.reset(); power = .zero; sum = 0
        position = 0; index = 0; completed = 0; energy = nil
    }
    mutating func run(_ a: Float, _ b: Float) {
        let l = Double(left.run(a)), r = stereo ? Double(right.run(b)) : 0
        sum += l*l + r*r; position += 1
        if position == blockFrames {
            power[index] = sum / Double(blockFrames)
            index = (index + 1) & 3; completed = min(4, completed + 1)
            if completed == 4 { energy = (power[0] + power[1] + power[2] + power[3]) / 4 }
            position = 0; sum = 0
        }
    }
}

/// Four-phase, twelve-tap windowed-sinc intersample peak estimate. Linked
/// limiter uses 16 samples of lookahead (0.36 ms at 44.1 kHz), bounded release,
/// and conservative headroom. This is not a certified BS.1770 true-peak meter.
struct IntersamplePeakLimiter {
    static let latency = 16
    private struct History {
        var left = SIMD32<Float>.zero, right = SIMD32<Float>.zero
        var recentLeft = SIMD16<Float>.zero, recentRight = SIMD16<Float>.zero
        var cursor = 0

        @inline(__always) private static func inserting(_ value: Float, into h: SIMD16<Float>) -> SIMD16<Float> {
            SIMD16(value, h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], 0, 0, 0, 0)
        }

        mutating func push(_ a: Float, _ b: Float) {
            cursor = (cursor + 31) & 31
            left[cursor] = a; right[cursor] = b
            recentLeft = Self.inserting(a, into: recentLeft)
            recentRight = Self.inserting(b, into: recentRight)
        }
        func at(_ delay: Int) -> SIMD2<Float> {
            let i = (cursor + delay) & 31
            return SIMD2(left[i], right[i])
        }
        func peak(_ coefficients: [SIMD16<Float>]) -> Float {
            var peak = max(abs(left[cursor]), abs(right[cursor]))
            for c in coefficients {
                peak = max(peak, abs((c * recentLeft).sum()), abs((c * recentRight).sum()))
            }
            return peak
        }
    }
    private let coefficients: [SIMD16<Float>]
    private let transitionCeiling: Float
    private let release: Float
    private var input = History(), output = History()
    private var gain: Float = 1
    private var hold = 0
    private var filled = 0
    private var mix: Float = 0
    private(set) var measuredPeak: Float = 0
    private(set) var minimumBlockGain: Float = 1
    var latencyFrames: Int { mix > 0 ? Self.latency : 0 }
    init(rate: Double) {
        release = Float(1 - exp(-1 / (max(8000, rate) * 0.085)))
        coefficients = (1...3).map { phase in
            let center = 5 + Double(phase) / 4
            var c = SIMD16<Float>.zero
            var sum = 0.0
            for k in 0..<12 {
                let x = Double(k) - center
                let sinc = abs(x) < 1e-12 ? 1 : sin(Double.pi*x)/(Double.pi*x)
                let window = 0.42 - 0.5 * cos(2 * Double.pi * Double(k) / 11)
                    + 0.08 * cos(4 * Double.pi * Double(k) / 11)
                let v = sinc * window
                c[k] = Float(v); sum += v
            }
            return c / Float(sum)
        }
        transitionCeiling = 0.86 / coefficients.reduce(Float(1)) { maximum, c in
            var sum: Float = 0
            for k in 0..<12 { sum += abs(c[k]) }
            return max(maximum, sum)
        }
    }
    mutating func reset() {
        input = History(); output = History(); gain = 1; hold = 0
        filled = 0; mix = 0; beginBlock()
    }
    mutating func beginBlock() {
        measuredPeak = 0
        minimumBlockGain = 1
    }
    mutating func run(_ a: Float, _ b: Float, enabled: Bool) -> SIMD2<Float> {
        input.push(a, b)
        filled = min(Self.latency + 1, filled + 1)
        if !enabled && mix == 0 { gain = 1; hold = 0; return SIMD2(a,b) }
        // Keep the dry path exact while disabled. Warm up history before
        // crossing to the fixed lookahead path, including mid-track switches.
        if filled <= Self.latency {
            // During initial/seek warmup there is no lookahead yet. Apply the
            // conservative FIR absolute-sum bound before any hot EQ escapes.
            let amplitude = max(abs(a), abs(b))
            let safe = enabled ? min(1, transitionCeiling / max(0.000_001, amplitude)) : 1
            minimumBlockGain = min(minimumBlockGain, safe)
            let result = SIMD2(a,b) * safe
            output.push(result[0], result[1])
            measuredPeak = max(measuredPeak, output.peak(coefficients))
            return result
        }
        mix = enabled ? min(1, mix + 1/64) : max(0, mix - 1/64)
        let peak = input.peak(coefficients)
        let needed: Float = min(1, 0.86 / max(0.86, peak))
        if needed < 1 { gain = min(gain, needed); hold = 32 }
        else if hold > 0 { hold -= 1 }
        else { gain += (1 - gain) * release }
        let dry = SIMD2(a,b)
        let delayed = input.at(Self.latency)
        let wet = dry + (delayed - dry) * mix
        var applied = enabled ? gain : 1 - mix * (1 - gain)
        var result = wet * applied
        // The changing phase during the latency crossfade invalidates the
        // input-only peak estimate. Bound the linked output conservatively.
        if mix < 1 && mix > 0 {
            let amplitude = max(abs(result[0]), abs(result[1]))
            let protection = min(1, transitionCeiling / max(0.000_001, amplitude))
            result *= protection
            applied *= protection
        }
        minimumBlockGain = min(minimumBlockGain, applied)
        output.push(result[0], result[1])
        measuredPeak = max(measuredPeak, output.peak(coefficients))
        return result
    }
}
