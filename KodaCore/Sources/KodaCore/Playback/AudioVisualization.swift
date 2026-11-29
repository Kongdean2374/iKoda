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
    public let serial: UInt64
}

/// A reader on the analysis executor renews a short lease. The tap never waits
/// for the reader and stops copying as soon as that lease expires.
public final class AudioVisualizationInput: @unchecked Sendable {
    private static let capacity = 2048

    private struct Mailbox {
        var values = ContiguousArray(repeating: Float.zero, count: AudioVisualizationInput.capacity)
        var cursor = 0
        var count = 0
        var sampleRate = 0.0
        var itemTime = 0.0
        var serial: UInt64 = 0
        var updated = 0.0
        var lease = 0.0
    }

    private let mailbox = OSAllocatedUnfairLock(initialState: Mailbox())

    // The synchronous try-lock body borrows this buffer only for the duration
    // of the render callback. It is never stored in the mailbox or sent elsewhere.
    private struct RenderBuffer: @unchecked Sendable {
        let samples: UnsafePointer<Float>
    }

    public func samples(after serial: UInt64? = nil, near itemTime: TimeInterval) -> AudioVisualizationSamples? {
        var values: [Float] = []
        guard let sample = copySamples(into: &values, after: serial, near: itemTime) else { return nil }
        return AudioVisualizationSamples(values: values, sampleRate: sample.sampleRate,
                                         itemTime: sample.itemTime, serial: sample.serial)
    }

    // As with RenderBuffer, this pointer is borrowed synchronously and never
    // retained in the mailbox. The reader owns its scratch array.
    private struct ReadBuffer: @unchecked Sendable {
        let samples: UnsafeMutablePointer<Float>
    }

    public func copySamples(into values: inout [Float], after serial: UInt64?, near itemTime: TimeInterval)
        -> AudioVisualizationSamplePosition? {
        if values.count != Self.capacity { values = .init(repeating: 0, count: Self.capacity) }
        let now = ProcessInfo.processInfo.systemUptime
        return values.withUnsafeMutableBufferPointer { buffer in
            guard let address = buffer.baseAddress else { return nil }
            let destination = ReadBuffer(samples: address)
            return mailbox.withLock { state in
                state.lease = now + 0.4
                guard state.count == Self.capacity, state.serial != serial,
                      now - state.updated < 0.4, abs(state.itemTime - itemTime) < 0.6 else { return nil }
                state.values.withUnsafeBufferPointer { source in
                    guard let samples = source.baseAddress else { return }
                    let leading = Self.capacity - state.cursor
                    destination.samples.update(from: samples + state.cursor, count: leading)
                    if state.cursor > 0 {
                        destination.samples.advanced(by: leading).update(from: samples, count: state.cursor)
                    }
                }
                return AudioVisualizationSamplePosition(sampleRate: state.sampleRate, itemTime: state.itemTime, serial: state.serial)
            }
        }
    }

    func reset() {
        mailbox.withLock {
            $0.count = 0
            $0.cursor = 0
            $0.lease = 0
        }
    }

    func capture(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, frames: Int, rate: Double, end: Double) {
        guard rate.isFinite, rate > 0, end.isFinite, let first = buffers.first,
              let data = first.mData?.assumingMemoryBound(to: Float.self) else { return }
        let stride = Int(first.mNumberChannels)
        guard stride > 0 else { return }
        let available = min(frames, Int(first.mDataByteSize) / MemoryLayout<Float>.size / stride)
        guard available > 0 else { return }
        let source = RenderBuffer(samples: UnsafePointer(data))
        _ = mailbox.withLockIfAvailable { state in
            guard state.lease > 0 else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard state.lease > now else { state.lease = 0; return }
            if state.sampleRate != rate || now - state.updated > 0.4 || abs(state.itemTime - end) > 0.6 {
                state.count = 0
                state.cursor = 0
            }
            // The first decoded channel avoids cancellation of opposite-phase
            // stereo. This measures the current item, before output-route mixing.
            for index in max(0, available - Self.capacity)..<available {
                state.values[state.cursor] = source.samples[index * stride]
                state.cursor = (state.cursor + 1) & (Self.capacity - 1)
            }
            state.count = min(Self.capacity, state.count + available)
            state.sampleRate = rate
            state.itemTime = end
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

/// Scratch memory and FFT handles are confined to one non-realtime executor.
public final class AudioVisualizationAnalyzer {
    private var setup: FFTSetup?
    private var power: vDSP_Length = 0
    private var window: [Float] = []
    private var real: [Float] = []
    private var imaginary: [Float] = []
    private var bandForBin: [Int] = []
    private var rate: Double = 0
    public private(set) var setupCount = 0

    public init() {}

    deinit {
        if let setup { vDSP_destroy_fftsetup(setup) }
    }

    public func analyze(_ values: [Float], sampleRate: Double) -> AudioVisualizationFrame? {
        let count = values.count
        guard (256...4096).contains(count), count.nonzeroBitCount == 1,
              sampleRate.isFinite, (8_000...384_000).contains(sampleRate),
              configure(count: count, sampleRate: sampleRate), let setup else { return nil }
        let stride = count / 128
        var peak: Float = 0
        var energy: Float = 0
        var waveform = [Float](repeating: 0, count: 128)
        for index in values.indices {
            let raw = values[index]
            let value = raw.isFinite ? min(1, max(-1, raw)) : 0
            real[index] = value * window[index]
            imaginary[index] = 0
            peak = max(peak, abs(value))
            energy += value * value
            let bucket = index / stride
            if abs(value) > abs(waveform[bucket]) { waveform[bucket] = value }
        }
        var bands = [Float](repeating: 0, count: 128)
        if peak > 0.00001 {
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    guard let real = real.baseAddress, let imaginary = imaginary.baseAddress else { return }
                    var split = DSPSplitComplex(realp: real, imagp: imaginary)
                    vDSP_fft_zip(setup, &split, 1, power, FFTDirection(FFT_FORWARD))
                }
            }
            let normalization = 4 / Float(count)
            for bin in bandForBin.indices where bandForBin[bin] >= 0 {
                let band = bandForBin[bin]
                bands[band] = max(bands[band], hypot(real[bin], imaginary[bin]) * normalization)
            }
        }
        return .init(spectrum: bands, waveform: waveform, rms: (energy / Float(count)).squareRoot(), peak: peak)
    }

    private func configure(count: Int, sampleRate: Double) -> Bool {
        if count != window.count || setup == nil {
            if let setup { vDSP_destroy_fftsetup(setup) }
            power = vDSP_Length(count.trailingZeroBitCount)
            setup = vDSP_create_fftsetup(power, FFTRadix(kFFTRadix2))
            guard setup != nil else { return false }
            setupCount += 1
            let denominator = Float(count - 1)
            window = (0..<count).map { 0.5 - 0.5 * cos(2 * .pi * Float($0) / denominator) }
            real = .init(repeating: 0, count: count)
            imaginary = .init(repeating: 0, count: count)
            rate = 0
        }
        if rate != sampleRate {
            rate = sampleRate
            let upper = min(20_000, rate * 0.5)
            let span = log(upper / 20)
            bandForBin = (0..<(count / 2)).map { index in
                let frequency = Double(index) * rate / Double(count)
                return (20..<upper).contains(frequency) ? min(127, Int(log(frequency / 20) / span * 128)) : -1
            }
        }
        return true
    }
}
