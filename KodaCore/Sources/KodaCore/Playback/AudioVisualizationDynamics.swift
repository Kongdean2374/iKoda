import Foundation

/// Display-side math. No values from here are written back into the audio path.
public enum AudioVisualizationDisplay {
    public static let densities = [32, 64, 96, 128, 192, 256]

    public static func density(preference: Int, width: Double, scale: Double,
                               spacing: Double, limit: Int) -> Int {
        let usable = Int(max(1, min(256, width / (max(1, scale) < 2 ? 2.1 : 1.55) / (1 + spacing * 0.10))))
        let physical = densities.last(where: { $0 <= usable }) ?? min(32, usable)
        if preference != 0 { return max(1, min(preference, limit, max(1, Int(width * max(1, scale) / 2)))) }
        return max(1, min(physical, limit))
    }

    public static func decibels(amplitude: Float) -> Float {
        20 * log10(amplitude.isFinite ? max(0.000_001, abs(amplitude)) : 0.000_001)
    }

    public static func energyHeight(_ amplitude: Float, range: Double, gainDB: Double, frequency: Double = 0) -> Float {
        guard amplitude.isFinite, amplitude >= 0.000_1 else { return 0 }
        let width = max(40, min(90, range))
        let equalization = frequency > 0 ? max(-3, min(2.5, log2(frequency / 320) * 0.55)) : 0
        let aboveFloor = Double(decibels(amplitude: amplitude)) + gainDB + equalization + width
        guard aboveFloor > 0 else { return 0 }
        // Smooth asymptotic headroom. Stronger signals retain ordering past 0 dBFS.
        let knee = 0.70
        let position = aboveFloor / width
        let height = position <= knee ? position : knee + (1 - knee) * -expm1(-(position - knee) / (1 - knee))
        return Float(height)
    }

    public static func oscilloscopeY(_ sample: Float, gain: Double) -> Double {
        // Soft limiter on coordinates, preserving the sign and quiet waveform shape.
        tanh(Double(sample.isFinite ? sample : 0) * gain)
    }

    public static func aggregate(_ values: [Float], bucket: Int, of count: Int) -> Float {
        guard !values.isEmpty, count > 0 else { return 0 }
        let lower = min(values.count - 1, bucket * values.count / count)
        let upper = max(lower + 1, min(values.count, (bucket + 1) * values.count / count))
        return values[lower..<upper].max() ?? 0
    }
}

public struct AudioVisualizationEnvelope: Sendable {
    public let rms: Float
    public let peak: Float
    public let endFrame: Int64
}

public struct AudioVisualizationTiming: Sendable {
    public let segments: [AudioVisualizationEnvelope]
    public let endFrame: Int64
    public let waveform: [Float]
    public let waveformRight: [Float]
    public let triggerFound: Bool
    public let rms: Float
    public let peak: Float
    public let fullScaleRatio: Float
    public let onset: Float
    public let unreadFrames: Int64
}

public struct AudioVisualizationPCMAnalysis {
    private var generation: UInt64?
    private var cursor: Int64?
    private var history: [AudioVisualizationEnvelope] = []
    private var baseline: Float = 0
    private var unread: Int64 = 0
    private var triggerPeriod: Int?

    public init() {}

    public mutating func update(left: [Float], right: [Float], position: AudioVisualizationSamplePosition,
                                windowMS: Int, points: Int, trigger: Bool, channel: Int) -> AudioVisualizationTiming {
        let rate = position.sampleRate
        let end = position.framesWritten
        let firstFrame = end - Int64(position.availableFrames)
        let base = left.count - position.availableFrames
        if generation != position.generation {
            generation = position.generation
            cursor = nil
            history.removeAll(keepingCapacity: true)
            baseline = 0
            triggerPeriod = nil
        }
        if let cursor, firstFrame > cursor {
            unread += firstFrame - cursor
            // A lost window is not a continuous waveform.
            history.removeAll(keepingCapacity: true)
        }
        let stride = max(1, Int(rate * 0.005))
        var block = max(firstFrame, cursor ?? firstFrame)
        var latestRMS: Float = history.last?.rms ?? 0
        var onset: Float = 0
        while end - block >= stride {
            var sum: Float = 0
            var peak: Float = 0
            let index = base + Int(block - firstFrame)
            for i in index..<(index + stride) {
                let l = abs(AudioVisualizationAnalyzer.finite(left[i]))
                let r = position.channels > 1 ? abs(AudioVisualizationAnalyzer.finite(right[i])) : l
                sum += (l * l + r * r) * 0.5
                peak = max(peak, l, r)
            }
            latestRMS = (sum / Float(stride)).squareRoot()
            if baseline > 0.001, latestRMS > 0.008 {
                onset = max(onset, min(1, max(0, (latestRMS - baseline) / max(0.045, baseline * 1.5))))
            }
            baseline += (latestRMS - baseline) * (latestRMS > baseline ? 0.026 : 0.065)
            block += Int64(stride)
            history.append(.init(rms: latestRMS, peak: peak, endFrame: block))
        }
        cursor = block
        let floor = end - Int64(rate * 3.06)
        let obsolete = history.prefix { $0.endFrame < floor }.count
        if obsolete > 0 { history.removeFirst(obsolete) }

        let count = min(position.availableFrames, max(1, Int(rate * Double(windowMS) / 1000)))
        let meter = min(position.availableFrames, max(1, Int(rate * 0.024)))
        var signedSum: Float = 0
        var sideSum: Float = 0
        var power: Float = 0
        var peak: Float = 0
        var clipped = 0
        for i in (left.count - meter)..<left.count {
            let l = AudioVisualizationAnalyzer.finite(left[i])
            let r = position.channels > 1 ? AudioVisualizationAnalyzer.finite(right[i]) : l
            let level = max(abs(l), abs(r))
            peak = max(peak, level)
            power += (l * l + r * r) * 0.5
            signedSum += (l + r) * (l + r)
            sideSum += (l - r) * (l - r)
            if level >= 1 { clipped += 1 }
        }
        let useMid = position.channels > 1 && sideSum <= 4 * signedSum
        func signal(_ i: Int, _ selection: Int) -> Float {
            let l = AudioVisualizationAnalyzer.finite(left[i])
            guard position.channels > 1 else { return l }
            if selection == 2 { return AudioVisualizationAnalyzer.finite(right[i]) }
            return selection == 0 && useMid ? (l + AudioVisualizationAnalyzer.finite(right[i])) * 0.5 : l
        }
        let selection = channel == 3 ? 1 : channel
        var start = left.count - count
        var locked = false
        if trigger && count >= 2 {
            let from = max(base + 1, start - max(1, Int(rate * 0.028)))
            let to = min(start, left.count - 1)
            var previous = signal(from - 1, selection)
            var crossings: [Int] = []
            if from <= to {
                for i in from...to {
                    let value = signal(i, selection)
                    if previous <= 0, value > 0, value - previous > 0.001 {
                        crossings.append(i)
                    }
                    previous = value
                }
                if let last = crossings.last {
                    if crossings.count >= 2 { triggerPeriod = last - crossings[crossings.count - 2] }
                    start = last
                    locked = true
                } else if let triggerPeriod, triggerPeriod > 0, from <= to {
                    // A bounded fallback leaves the actual sample window intact.
                    start -= min(max(0, start - base), triggerPeriod / 2)
                }
            }
        }
        let n = min(max(2, points), 2048)
        func waveform(_ channel: Int) -> [Float] {
            (0..<n).map { i in
                let p = Double(i) * Double(count - 1) / Double(n - 1)
                let a = Int(p), b = min(count - 1, a + 1)
                return signal(start + a, channel) * Float(1 - (p - Double(a)))
                    + signal(start + b, channel) * Float(p - Double(a))
            }
        }
        return .init(segments: history, endFrame: end, waveform: waveform(selection),
                     waveformRight: channel == 3 && position.channels > 1 ? waveform(2) : [], triggerFound: locked,
                     rms: (power / Float(meter)).squareRoot(), peak: peak, fullScaleRatio: Float(clipped) / Float(meter),
                     onset: onset, unreadFrames: unread)
    }
}
