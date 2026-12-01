import Accelerate
import AudioToolbox
import Foundation
import os

public struct AudioVisualizationFrame: Sendable {
    public let spectrum: [Float]
    public let waveform: [Float]
    public let rms: Float
    public let peak: Float

    public init(spectrum: [Float], waveform: [Float], rms: Float, peak: Float) {
        self.spectrum = spectrum
        self.waveform = waveform
        self.rms = rms
        self.peak = peak
    }
}

public struct AudioVisualizationSamples: Sendable {
    public let values: [Float]
    public let sampleRate: Double
    public let itemTime: TimeInterval
    public let serial: UInt64
}

public struct AudioVisualizationSamplePosition: Sendable {
    public let sampleRate: Double
    public let itemTime: TimeInterval
    public let secondsPerFrame: Double
    public let capturedAt: TimeInterval
    public let serial: UInt64
    public let generation: UInt64
    public let framesWritten: Int64
    public let availableFrames: Int
    public let channels: Int
    public let discontinuities: Int
    public let overwrittenFrames: Int64
    public let observedGapFrames: Int64
}

public final class AudioVisualizationInput: @unchecked Sendable {
    public static let capacity = 16_384
    private static let mask = capacity - 1

    private struct Mailbox {
        // The worker creates these arrays when it first requests PCM.
        var left: [Float] = []
        var right: [Float] = []
        var cursor = 0
        var count = 0
        var sampleRate = 0.0
        var sampleStep = 0.0
        var channels = 0
        var itemTime = 0.0
        var serial: UInt64 = 0
        var generation: UInt64 = 0
        var framesWritten: Int64 = 0
        var overwrittenFrames: Int64 = 0
        var observedGapFrames: Int64 = 0
        var discontinuities = 0
        var updated = 0.0
        var lease = 0.0

        mutating func beginGeneration() {
            cursor = 0
            count = 0
            framesWritten = 0
            generation &+= 1
        }
    }

    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    // Synchronous pointer borrows for the lock body. No buffer escapes to the tap or the UI.
    private struct Source: @unchecked Sendable {
        let left: UnsafePointer<Float>
        let right: UnsafePointer<Float>?
    }
    private struct Destination: @unchecked Sendable {
        let left: UnsafeMutablePointer<Float>
        let right: UnsafeMutablePointer<Float>
    }

    public func samples(after serial: UInt64? = nil, near itemTime: TimeInterval) -> AudioVisualizationSamples? {
        var left: [Float] = []
        var right: [Float] = []
        guard let sample = copyPCM(left: &left, right: &right, after: serial, near: itemTime),
              sample.availableFrames >= 2048 else { return nil }
        return AudioVisualizationSamples(values: Array(left.suffix(2048)), sampleRate: sample.sampleRate,
                                         itemTime: sample.itemTime, serial: sample.serial)
    }

    /// Latest contiguous window. Scratch buffers are owned by the worker and reused.
    /// The samples end at itemTime and are right-aligned within the destination.
    public func copyPCM(left: inout [Float], right: inout [Float], after serial: UInt64?,
                        near itemTime: TimeInterval) -> AudioVisualizationSamplePosition? {
        if left.count != Self.capacity { left = .init(repeating: 0, count: Self.capacity) }
        if right.count != Self.capacity { right = .init(repeating: 0, count: Self.capacity) }
        let now = ProcessInfo.processInfo.systemUptime
        return left.withUnsafeMutableBufferPointer { lhs in
            right.withUnsafeMutableBufferPointer { rhs in
                guard let l = lhs.baseAddress, let r = rhs.baseAddress else { return nil }
                let destination = Destination(left: l, right: r)
                return mailbox.withLock { state in
                    if state.left.isEmpty {
                        state.left = .init(repeating: 0, count: Self.capacity)
                        state.right = .init(repeating: 0, count: Self.capacity)
                    }
                    state.lease = now + 0.44
                    guard state.count > 0, state.serial != serial, now - state.updated < 0.35,
                          abs(state.itemTime - itemTime) < 0.75 else { return nil }
                    let oldest = (state.cursor - state.count) & Self.mask
                    let first = min(state.count, Self.capacity - oldest)
                    let tail = state.count - first
                    let start = Self.capacity - state.count
                    func copy(_ values: [Float], to output: UnsafeMutablePointer<Float>) {
                        values.withUnsafeBufferPointer { buffer in
                            guard let base = buffer.baseAddress else { return }
                            output.advanced(by: start).update(from: base + oldest, count: first)
                            if tail > 0 {
                                output.advanced(by: start + first).update(from: base, count: tail)
                            }
                        }
                    }
                    copy(state.left, to: destination.left)
                    if state.channels > 1 { copy(state.right, to: destination.right) }
                    return .init(sampleRate: state.sampleRate, itemTime: state.itemTime, secondsPerFrame: state.sampleStep,
                                 capturedAt: state.updated, serial: state.serial, generation: state.generation,
                                 framesWritten: state.framesWritten, availableFrames: state.count, channels: state.channels,
                                 discontinuities: state.discontinuities, overwrittenFrames: state.overwrittenFrames,
                                 observedGapFrames: state.observedGapFrames)
                }
            }
        }
    }

    func reset() {
        mailbox.withLock {
            $0.beginGeneration()
            $0.lease = 0
        }
    }

    func capture(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, frames: Int, rate: Double,
                 end: Double, secondsPerFrame: Double? = nil) {
        guard rate.isFinite, (8_000...384_000).contains(rate), end.isFinite, let first = buffers.first,
              let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        let stride = Int(first.mNumberChannels)
        let step = secondsPerFrame ?? 1 / rate
        guard stride > 0, step.isFinite, step > 0 else { return }
        let frameBytes = MemoryLayout<Float>.size
        var available = min(frames, Int(first.mDataByteSize) / frameBytes / stride)
        var right: UnsafePointer<Float>?
        var rightStride = stride
        var channels = stride
        if stride > 1 {
            right = UnsafePointer(data + 1)
        } else if buffers.count > 1, let secondary = buffers[1].mData?.assumingMemoryBound(to: Float.self),
                  buffers[1].mNumberChannels > 0 {
            right = UnsafePointer(secondary)
            rightStride = Int(buffers[1].mNumberChannels)
            available = min(available, Int(buffers[1].mDataByteSize) / frameBytes / rightStride)
            channels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        }
        guard available > 0 else { return }
        let capturedFrames = available
        let capturedChannels = channels
        let stereoStride = rightStride
        let source = Source(left: UnsafePointer(data), right: right)
        let start = end - Double(frames) * step
        let copiedEnd = start + Double(capturedFrames) * step
        _ = mailbox.withLockIfAvailable { state in
            guard state.lease > 0, !state.left.isEmpty else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard state.lease > now else { state.lease = 0; return }
            if state.count > 0 {
                let gap = start - state.itemTime
                let formatChanged = state.sampleRate != rate || state.channels != capturedChannels
                    || abs(state.sampleStep / step - 1) > 0.01
                if formatChanged || now - state.updated > 0.44 || abs(gap) > max(0.001, 4 * step) {
                    state.discontinuities += 1
                    if !formatChanged, gap > 0, gap < 2 { state.observedGapFrames += Int64((gap / step).rounded()) }
                    state.beginGeneration()
                }
            }
            let discarded = max(0, state.count + capturedFrames - Self.capacity)
            for index in max(0, capturedFrames - Self.capacity)..<capturedFrames {
                state.left[state.cursor] = source.left[index * stride]
                if let right = source.right { state.right[state.cursor] = right[index * stereoStride] }
                state.cursor = (state.cursor + 1) & Self.mask
            }
            state.count = min(Self.capacity, state.count + capturedFrames)
            state.framesWritten += Int64(capturedFrames)
            state.overwrittenFrames += Int64(discarded)
            state.sampleRate = rate
            state.sampleStep = step
            state.channels = capturedChannels
            state.itemTime = copiedEnd
            state.updated = now
            state.serial &+= 1
        }
    }
}

/// The presentation owns one analyzer on its analysis executor.
public enum AudioVisualizationAnalysis {
    public static func analyze(_ values: [Float], sampleRate: Double) -> AudioVisualizationFrame? {
        AudioVisualizationAnalyzer().analyze(values, sampleRate: sampleRate)
    }

    /// Continuous-time attack/decay keeps the response consistent when the display rate varies.
    public static func smoothingFactor(interval: Double, timeConstant: Double) -> Float {
        guard interval.isFinite, interval > 0 else { return 0 }
        guard timeConstant.isFinite, timeConstant > 0 else { return 1 }
        return Float(-expm1(-interval / timeConstant))
    }

    /// The display's preference is constrained by the screen and by resource protection.
    public static func frameRate(preference: Int, displayMaximum: Int, automatic: Int, constrained: Bool) -> Int {
        let desired = preference == 0 ? automatic : preference
        return max(1, min(displayMaximum, desired, constrained ? 30 : 120))
    }
}

/// Reusable on one analysis worker. The compatibility method uses a single
/// transform sized for its caller; live analysis combines three measured windows.
public final class AudioVisualizationAnalyzer {
    public static let bandCount = 256
    private let low = Transform()
    private let mid = Transform()
    private let high = Transform()
    private var mapRate = 0.0
    private var mapLengths: [Int] = []
    private var mapping: [BandMap] = []
    public var setupCount: Int { low.setupCount + mid.setupCount + high.setupCount }

    private struct Span {
        var left: Int
        var right: Int
        var fraction: Float
        var bins: Range<Int>
        var belowResolution: Bool
    }
    private struct BandMap {
        var low: Span
        var mid: Span
        var high: Span
        var firstBlend: Float
        var secondBlend: Float
        var interpolated: Bool
        var unresolved: Bool
    }
    public struct Spectrum: Sendable {
        public let bands: [Float]
        public let interpolated: Int
        public let unresolved: Int
        public let lengths: [Int]
        public let maximumHz: Double
        public let strongestMeasuredBassHz: Double?
        public let strongestMeasuredBassAmplitude: Float?
    }

    public init() {}

    public func analyze(_ values: [Float], sampleRate: Double) -> AudioVisualizationFrame? {
        let count = values.count
        guard (256...8192).contains(count), count.nonzeroBitCount == 1,
              sampleRate.isFinite, (8_000...384_000).contains(sampleRate),
              low.run(values[...], length: count) else { return nil }
        var peak: Float = 0
        var squared: Float = 0
        var waveform = [Float](repeating: 0, count: 128)
        for (index, raw) in values.enumerated() {
            let x = Self.finite(raw)
            peak = max(peak, abs(x))
            squared += x * x
            let bucket = index * 128 / count
            if abs(x) > abs(waveform[bucket]) { waveform[bucket] = x }
        }
        let maximumHz = min(20_000, sampleRate / 2)
        let bands = (0..<128).map { index in
            low.magnitude(Self.span(index, count: 128, maximum: maximumHz, rate: sampleRate, length: count))
        }
        return .init(spectrum: bands, waveform: waveform, rms: (squared / Float(count)).squareRoot(), peak: peak)
    }

    public func spectrum(_ values: ArraySlice<Float>, rightChannel: ArraySlice<Float>? = nil,
                         sampleRate: Double, constrained: Bool, updateBass: Bool) -> Spectrum? {
        guard sampleRate.isFinite, (8_000...384_000).contains(sampleRate), values.count >= 1024 else { return nil }
        let bassLength = values.count >= 8192 && !constrained ? 8192 : values.count >= 4096 ? 4096 : values.count >= 2048 ? 2048 : 1024
        let midLength = values.count >= 4096 && !constrained ? 4096 : min(bassLength, 2048)
        let highLength = min(midLength, 1024)
        let lengths = [bassLength, midLength, highLength]
        let maximum = min(20_000, sampleRate / 2)
        let changed = mapRate != sampleRate || mapLengths != lengths
        if changed {
            mapRate = sampleRate
            mapLengths = lengths
            mapping = (0..<Self.bandCount).map { index in
                let hz = 20 * pow(maximum / 20, (Double(index) + 0.5) / Double(Self.bandCount))
                let bass = Self.span(index, count: Self.bandCount, maximum: maximum, rate: sampleRate, length: bassLength)
                let middle = Self.span(index, count: Self.bandCount, maximum: maximum, rate: sampleRate, length: midLength)
                let treble = Self.span(index, count: Self.bandCount, maximum: maximum, rate: sampleRate, length: highLength)
                let b = Float(min(1, max(0, (hz - 160) / 110)))
                let h = Float(min(1, max(0, (hz - 1450) / 800)))
                let virtual = (b < 1 && bass.bins.isEmpty) || (b > 0 && h < 1 && middle.bins.isEmpty)
                    || (h > 0 && treble.bins.isEmpty)
                let unresolved = (b == 1 || bass.belowResolution)
                    && (b == 0 || h == 1 || middle.belowResolution)
                    && (h == 0 || treble.belowResolution)
                return BandMap(low: bass, mid: middle, high: treble, firstBlend: b, secondBlend: h,
                               interpolated: virtual, unresolved: unresolved)
            }
        }
        let second = rightChannel.flatMap { $0.count == values.count ? $0 : nil }
        guard (updateBass || changed ? low.run(values, second: second, length: bassLength) : true),
              mid.run(values, second: second, length: midLength),
              high.run(values, second: second, length: highLength) else { return nil }
        let bands = mapping.map { band in
            let b = band.firstBlend, h = band.secondBlend
            let lower = b < 1 ? low.magnitude(band.low) * (1 - b) : 0
            let middle = b > 0 && h < 1 ? mid.magnitude(band.mid) * b * (1 - h) : 0
            let higher = h > 0 ? high.magnitude(band.high) * h : 0
            return lower + middle + higher
        }
        let bassPeak = low.peakFrequency(through: 160, sampleRate: sampleRate, length: bassLength)
        let unresolved = mapping.count(where: \.unresolved)
        return Spectrum(bands: bands, interpolated: mapping.count(where: \.interpolated) - unresolved,
                        unresolved: unresolved, lengths: lengths, maximumHz: maximum,
                        strongestMeasuredBassHz: bassPeak?.hz, strongestMeasuredBassAmplitude: bassPeak?.amplitude)
    }

    private static func span(_ index: Int, count: Int, maximum: Double, rate: Double, length: Int) -> Span {
        let exponent = log(maximum / 20) / Double(count)
        let width = rate / Double(length)
        let lower = 20 * exp(exponent * Double(index)) / width
        let upper = lower * exp(exponent)
        let center = (lower * upper).squareRoot()
        let limit = length / 2
        let a = max(1, min(limit, Int(floor(center))))
        let b = min(limit, a + 1)
        let begin = min(limit, max(1, Int(ceil(lower))))
        let finish = min(limit + 1, max(begin, Int(ceil(upper))))
        return Span(left: a, right: b, fraction: Float(min(1, max(0, center - Double(a)))),
                    bins: begin..<finish, belowResolution: upper < 1)
    }

    static func finite(_ value: Float) -> Float { value.isFinite ? value : 0 }

    private final class Transform {
        private var setup: FFTSetup?
        private var window: [Float] = []
        private var real: [Float] = []
        private var imaginary: [Float] = []
        private var magnitudes: [Float] = []
        private var power: vDSP_Length = 0
        private var normalization: Float = 1
        private(set) var setupCount = 0

        deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

        func run(_ data: ArraySlice<Float>, second: ArraySlice<Float>? = nil, length: Int) -> Bool {
            if window.count != length || setup == nil {
                if let setup { vDSP_destroy_fftsetup(setup) }
                power = vDSP_Length(length.trailingZeroBitCount)
                setup = vDSP_create_fftsetup(power, FFTRadix(kFFTRadix2))
                guard setup != nil else { return false }
                setupCount += 1
                let step = 2 * Float.pi / Float(length - 1)
                window = (0..<length).map { 0.5 - 0.5 * cos(Float($0) * step) }
                normalization = 2 / window.reduce(0, +)
                real = .init(repeating: 0, count: length)
                imaginary = .init(repeating: 0, count: length)
                magnitudes = .init(repeating: 0, count: length / 2 + 1)
            }
            guard let setup else { return false }
            transform(data, length: length, setup: setup)
            for index in 1..<magnitudes.count {
                magnitudes[index] = hypot(real[index], imaginary[index]) * normalization
            }
            if let second {
                transform(second, length: length, setup: setup)
                for index in 1..<magnitudes.count {
                    let right = hypot(real[index], imaginary[index]) * normalization
                    let left = magnitudes[index]
                    // Combine channel power after the transforms. Sample-level mixing
                    // could cancel a frequency with opposite left and right phase.
                    magnitudes[index] = ((left * left + right * right) * 0.5).squareRoot()
                }
            }
            magnitudes[length / 2] *= 0.5
            return true
        }

        private func transform(_ data: ArraySlice<Float>, length: Int, setup: FFTSetup) {
            let start = data.endIndex - length
            // Reject DC leakage before windowing. DC itself is outside the display.
            let sum = data.suffix(length).reduce(Float.zero) { $0 + AudioVisualizationAnalyzer.finite($1) }
            let mean = sum / Float(length)
            for index in 0..<length {
                real[index] = (AudioVisualizationAnalyzer.finite(data[start + index]) - mean) * window[index]
                imaginary[index] = 0
            }
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    guard let r = real.baseAddress, let i = imaginary.baseAddress else { return }
                    var split = DSPSplitComplex(realp: r, imagp: i)
                    vDSP_fft_zip(setup, &split, 1, power, FFTDirection(FFT_FORWARD))
                }
            }
        }

        func magnitude(_ span: Span) -> Float {
            guard !span.belowResolution else { return 0 }
            guard !span.bins.isEmpty else {
                let a = magnitudes[span.left], b = magnitudes[span.right]
                return ((1 - span.fraction) * a * a + span.fraction * b * b).squareRoot()
            }
            // Peak aggregation retains a narrow tone inside a broad display band.
            return magnitudes[span.bins].max() ?? 0
        }

        func peakFrequency(through frequency: Double, sampleRate: Double, length: Int) -> (hz: Double, amplitude: Float)? {
            let step = sampleRate / Double(length)
            let lower = max(1, Int(ceil(20 / step)))
            let upper = min(magnitudes.count - 1, Int(floor(frequency / step)))
            guard lower <= upper,
                  let index = (lower...upper).max(by: { magnitudes[$0] < magnitudes[$1] }),
                  magnitudes[index] > 0.000_1 else { return nil }
            return (Double(index) * step, magnitudes[index])
        }
    }
}
