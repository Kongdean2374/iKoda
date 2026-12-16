import Accelerate
import Foundation

/// The nonlinear residual, NOT the dry music, is interpolated to 2x/4x, processed
/// at that rate and low-pass filtered before decimation. Fixed state, no render
/// allocation. The interpolator uses one source sample of history delay; the
/// dry path and playback clock never wait for it. This is not a new source format.
struct OversampledHarmonic {
    let factor: Int
    private var p0: Float = 0
    private var p1: Float = 0
    private var p2: Float = 0
    private var antiAlias1: Biquad
    private var antiAlias2: Biquad

    init(rate: Double, factor: Int) {
        precondition(factor == 2 || factor == 4)
        self.factor = factor
        let coefficients = Biquad.Coefficients.lowPass(Float(min(14_000, rate * 0.32)),
                                                        sampleRate: rate * Double(factor))
        antiAlias1 = Biquad(coefficients: coefficients)
        antiAlias2 = Biquad(coefficients: coefficients)
    }

    mutating func reset() {
        p0 = 0; p1 = 0; p2 = 0
        antiAlias1.reset(); antiAlias2.reset()
    }

    mutating func run(_ input: Float, cubicMix: Float) -> Float {
        let x = min(1, max(-1, input))
        // Catmull-Rom interpolation across the previous completed sample interval.
        let c1 = 0.5 * (p2 - p0)
        let c2 = p0 - 2.5 * p1 + 2 * p2 - 0.5 * x
        let c3 = 0.5 * (3 * (p1 - p2) + x - p0)
        if factor == 4 { _ = filter(((c3 * 0.25 + c2) * 0.25 + c1) * 0.25 + p1, cubicMix: cubicMix) }
        _ = filter(((c3 * 0.5 + c2) * 0.5 + c1) * 0.5 + p1, cubicMix: cubicMix)
        if factor == 4 { _ = filter(((c3 * 0.75 + c2) * 0.75 + c1) * 0.75 + p1, cubicMix: cubicMix) }
        let result = filter(p2, cubicMix: cubicMix)
        p0 = p1; p1 = p2; p2 = x
        return result
    }

    @inline(__always) private mutating func filter(_ input: Float, cubicMix: Float) -> Float {
        let sample = min(1, max(-1, input))
        let square = sample * sample
        return antiAlias2.run(antiAlias1.run(square + cubicMix * square * sample))
    }
}

/// Stereo power is combined AFTER each FFT; anti-phase content must not cancel.
/// All buffers and FFT setup are created in the audio tap's preparation path.
/// The analyzer reads actual before/after PCM, never fabricates an upper band
/// from the sample rate or calls the occupied band a verified codec cutoff.
final class EnhancementSpectrumAnalyzer {
    struct Measurement {
        var sourceUpperHz: Double?
        var outputUpperHz: Double?
        var sourceHighShare: Float?
        var sourceSeedShare: Float?
        var bandShares: SIMD16<Float>
        var tonalConcentration: Float
        var bandDelta: AudioBandEnergyDelta
        var outputHighShare: Float?
        var repairWeight: Float
        var cubicMix: Float
        var elapsedMicroseconds: Double
    }

    private struct Bands {
        var upperHz: Double?
        var highShare: Float?
        var seed: Float = 0
        var seedConcentration: Float = 0
        var lowerTarget: Float = 0
        var upperTarget: Float = 0
        var total: Float = 0
        var powers = SIMD8<Float>(repeating: 0)
        var detailed = SIMD16<Float>.zero
    }

    let length: Int
    private let rate: Double
    private let stereo: Bool
    private let power: vDSP_Length
    private let setup: FFTSetup
    private let window: [Float]
    private let bandForBin: [Int]
    private let detailedBandForBin: [Int]
    private let seedBins: Range<Int>
    private var sourceLeft: [Float]
    private var sourceRight: [Float]
    private var outputLeft: [Float]
    private var outputRight: [Float]
    private var real: [Float]
    private var imaginary: [Float]
    private var bins: [Float]
    private var channelPower: [Float]
    private var position = 0
    private var completedWindows = 0

    init?(rate: Double, stereo: Bool) {
        guard rate.isFinite, (44_100...192_000).contains(rate) else { return nil }
        let size = rate <= 48_000 ? 2048 : rate <= 96_000 ? 4096 : 8192
        let log2n = vDSP_Length(size.trailingZeroBitCount)
        guard let fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        self.rate = rate
        self.stereo = stereo
        self.length = size
        self.power = log2n
        self.setup = fft
        window = (0..<size).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(size - 1)) }
        let binHz = rate / Double(size)
        bandForBin = (0...size / 2).map { i in
            let hz = Double(i) * binHz
            switch hz {
            case 20..<140: return 0
            case 140..<720: return 1
            case 720..<5700: return 2
            case 5700..<9200: return 3
            case 9200...12900: return 4
            default: return 5
            }
        }
        detailedBandForBin = (0...size / 2).map { AdaptiveSixteenBands.band(for: Double($0) * binHz) }
        seedBins = Int(ceil(2000 / binHz))..<(Int(floor(4500 / binHz)) + 1)
        sourceLeft = .init(repeating: 0, count: size)
        sourceRight = .init(repeating: 0, count: size)
        outputLeft = .init(repeating: 0, count: size)
        outputRight = .init(repeating: 0, count: size)
        real = .init(repeating: 0, count: size)
        imaginary = .init(repeating: 0, count: size)
        bins = .init(repeating: 0, count: size / 2 + 1)
        channelPower = bins.map { _ in 0 }
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func reset() { position = 0; completedWindows = 0 }

    /// One aligned, nonoverlapping source/output window at a time. No output
    /// buffering or FFT resynthesis: spectral measurements guide causal repair.
    func push(sourceL: Float, sourceR: Float, outputL: Float, outputR: Float, every: Int = 1) -> Measurement? {
        sourceLeft[position] = sourceL
        outputLeft[position] = outputL
        if stereo {
            sourceRight[position] = sourceR
            outputRight[position] = outputR
        }
        position += 1
        guard position == length else { return nil }
        position = 0
        completedWindows &+= 1
        // Only complete aligned windows are measured.
        guard completedWindows % max(1, every) == 0 else { return nil }
        let start = DispatchTime.now().uptimeNanoseconds
        let source = measure(sourceLeft, sourceRight)
        let output = measure(outputLeft, outputRight)
        // A populated target band needs less additional harmonics. Use actual
        // source power, and never compensate silence or missing seed energy.
        var weight: Float = 0
        var cubic: Float = 0
        if source.total > 0, source.seed > source.total * 0.015 {
            let lowerRatio = source.lowerTarget / max(source.seed, 0.000_001)
            let upperRatio = source.upperTarget / max(source.seed, 0.000_001)
            // Suppress synthetic highs for diffuse/noise-like seeds. The
            // strongest three adjacent bins are a conservative tonal cue,
            // not a claim that we have identified a codec or the original master.
            let tonal = max(0, min(1, (source.seedConcentration - 0.045) / 0.20))
            weight = max(0, min(1, 1 - lowerRatio * 2.5)) * tonal
            cubic = max(0, min(0.32, 0.32 * (1 - upperRatio * 4))) * tonal
        }
        let floor = Float(length * length) * 0.000_000_001
        func delta(_ index: Int) -> Float? {
            let a = source.powers[index], b = output.powers[index]
            return a > floor && b > floor ? 10 * log10(b / a) : nil
        }
        let bands = AudioBandEnergyDelta(bass: delta(0), body: delta(1), mid: delta(2),
                                         lowerTreble: delta(3), upperTreble: delta(4))
        return Measurement(sourceUpperHz: source.upperHz, outputUpperHz: output.upperHz,
                           sourceHighShare: source.highShare,
                           sourceSeedShare: source.total > 0 ? source.seed / source.total : nil,
                           bandShares: source.total > 0 ? source.detailed / source.total : .zero,
                           tonalConcentration: source.seedConcentration,
                           bandDelta: bands, outputHighShare: output.highShare,
                           repairWeight: weight, cubicMix: cubic,
                           elapsedMicroseconds: Double(DispatchTime.now().uptimeNanoseconds - start) / 1000)
    }

    private func transform(_ signal: [Float], accumulate: Bool) {
        // Accelerate's vector kernels remove the scalar mean/window loops.
        // Buffers are allocated once and uniquely owned by this analyzer.
        signal.withUnsafeBufferPointer { input in
            window.withUnsafeBufferPointer { win in
                real.withUnsafeMutableBufferPointer { output in
                    guard let src = input.baseAddress, let w = win.baseAddress,
                          let dst = output.baseAddress else { return }
                    let n = vDSP_Length(length)
                    var mean: Float = 0
                    vDSP_meanv(src, 1, &mean, n)
                    mean = -mean
                    vDSP_vsadd(src, 1, &mean, dst, 1, n)
                    vDSP_vmul(dst, 1, w, 1, dst, 1, n)
                }
            }
        }
        imaginary.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress { vDSP_vclr(base, 1, vDSP_Length(length)) }
        }
        let halfCount = vDSP_Length(length / 2 + 1)
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, power, FFTDirection(FFT_FORWARD))
                if accumulate {
                    channelPower.withUnsafeMutableBufferPointer { scratch in
                        vDSP_zvmags(&split, 1, scratch.baseAddress!, 1, halfCount)
                        bins.withUnsafeMutableBufferPointer { values in
                            let output = values.baseAddress!
                            var half: Float = 0.5
                            vDSP_vadd(output, 1, scratch.baseAddress!, 1, output, 1, halfCount)
                            vDSP_vsmul(output, 1, &half, output, 1, halfCount)
                        }
                    }
                } else {
                    bins.withUnsafeMutableBufferPointer {
                        vDSP_zvmags(&split, 1, $0.baseAddress!, 1, halfCount)
                    }
                }
            }
        }
    }

    private func measure(_ left: [Float], _ right: [Float]) -> Bands {
        transform(left, accumulate: false)
        if stereo { transform(right, accumulate: true) }
        var result = Bands()
        var peak: Float = 0
        let hzPerBin = rate / Double(length)
        for i in 1..<bins.count {
            let energy = bins[i]
            result.total += energy
            peak = max(peak, energy)
            result.powers[bandForBin[i]] += energy
            result.detailed[detailedBandForBin[i]] += energy
            if seedBins.contains(i) { result.seed += energy }
        }
        if result.seed > 0 {
            var strongest: Float = 0
            for i in seedBins {
                var nearby = bins[i]
                if seedBins.contains(i - 1) { nearby += bins[i - 1] }
                if seedBins.contains(i + 1) { nearby += bins[i + 1] }
                strongest = max(strongest, nearby)
            }
            result.seedConcentration = min(1, strongest / result.seed)
        }
        result.lowerTarget = result.powers[3]
        result.upperTarget = result.powers[4]
        // Do not report noise-floor bins as the highest occupied band.
        // -50 dB relative to strongest bin plus an absolute low-level guard.
        guard result.total > Float(length * length) * 0.000_000_001, peak > 0 else { return Bands() }
        let threshold = max(peak * 0.000_01, result.total * 0.000_001)
        for i in (1..<bins.count).reversed() where bins[i] >= threshold {
            result.upperHz = Double(i) * hzPerBin
            break
        }
        result.highShare = (result.lowerTarget + result.upperTarget) / result.total
        return result
    }
}
