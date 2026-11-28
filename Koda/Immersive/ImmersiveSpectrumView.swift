import KodaCore
import QuartzCore
import SwiftUI
import UIKit

struct ImmersiveSpectrumView: View {
    let frame: ImmersiveAudioReading?
    let source: UUID
    let profile: ImmersiveProfile
    let bandLimit: Int
    let active: Bool
    let waiting: Bool
    let mayRender: Bool
    let fps: Int
    let albumColor: Color
    let diagnostics: ImmersiveVisualDiagnostics

    var body: some View {
        ImmersiveSpectrumSurface(frame: frame, source: source, profile: profile, bandLimit: bandLimit,
            active: active, mayRender: mayRender, fps: fps, albumColor: UIColor(albumColor), diagnostics: diagnostics)
            .overlay {
                if active && waiting {
                    Text("Audio Visualization Unavailable")
                        .font(.caption)
                        .padding(8)
                        .background(.black.opacity(0.60), in: Capsule())
                }
            }
            .accessibilityLabel("Audio Visualization")
            .allowsHitTesting(false)
    }
}

struct ImmersiveAudioReading: Sendable {
    let frame: AudioVisualizationFrame
    let sampledAt: Double
    let sampleRate: Double
    let analysisTime: Double
    let setups: Int
}

actor ImmersiveAudioSampler {
    private var previousInput: AudioVisualizationInput?
    private var lastSerial: UInt64?
    private let analyzer = AudioVisualizationAnalyzer()
    private var samples: [Float] = []

    func read(_ input: AudioVisualizationInput, near time: TimeInterval) -> ImmersiveAudioReading? {
        if previousInput !== input {
            previousInput = input
            lastSerial = nil
        }
        guard let pcm = input.copySamples(into: &samples, after: lastSerial, near: time) else { return nil }
        lastSerial = pcm.serial
        let start = ProcessInfo.processInfo.systemUptime
        guard let analysis = analyzer.analyze(samples, sampleRate: pcm.sampleRate) else { return nil }
        let end = ProcessInfo.processInfo.systemUptime
        return .init(frame: analysis, sampledAt: end, sampleRate: pcm.sampleRate,
                     analysisTime: end - start, setups: analyzer.setupCount)
    }
}

private struct ImmersiveSpectrumSurface: UIViewRepresentable {
    let frame: ImmersiveAudioReading?
    let source: UUID
    let profile: ImmersiveProfile
    let bandLimit: Int
    let active: Bool
    let mayRender: Bool
    let fps: Int
    let albumColor: UIColor
    let diagnostics: ImmersiveVisualDiagnostics

    func makeUIView(context: Context) -> SpectrumRenderer { SpectrumRenderer() }

    func updateUIView(_ view: SpectrumRenderer, context: Context) {
        view.update(frame: frame, source: source, profile: profile, bands: bandLimit, active: active, mayRender: mayRender, fps: fps,
                    albumColor: albumColor, diagnostics: diagnostics)
    }

    static func dismantleUIView(_ view: SpectrumRenderer, coordinator: ()) { view.stop() }
}

private final class SpectrumRenderer: UIView {
    private let painter = SpectrumPainter()
    private var displayLink: CADisplayLink?
    private var profile = ImmersiveProfile()
    private var bandLimit = 64
    private var reading: ImmersiveAudioReading?
    private var source: UUID?
    private var albumColor = UIColor.white
    private weak var diagnostics: ImmersiveVisualDiagnostics?
    private var lastTick = 0.0
    private var playbackActive = false
    private var mayRender = false
    private var fps = 60
    private var appliedFPS: Int?

    init() {
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { nil }

    func update(frame: ImmersiveAudioReading?, source: UUID, profile: ImmersiveProfile, bands: Int, active: Bool,
                mayRender: Bool, fps: Int, albumColor: UIColor, diagnostics: ImmersiveVisualDiagnostics) {
        let appearanceChanged = self.profile != profile || bands != bandLimit || self.albumColor != albumColor
            || self.mayRender != mayRender || (reading != nil) != (frame != nil)
        if self.source != source || self.profile.spectrum != profile.spectrum
            || self.profile.usesEnvelope != profile.usesEnvelope {
            painter.reset()
            if self.source != source { reading = nil }
        }
        self.source = source
        if let frame, frame.sampledAt != reading?.sampledAt {
            painter.insert(frame, historySize: profile.waveformHistory)
        } else if frame == nil && active && reading != nil {
            painter.reset()
        }
        self.profile = profile
        self.bandLimit = bands
        self.reading = frame
        self.albumColor = albumColor
        self.diagnostics = diagnostics
        self.playbackActive = active
        self.mayRender = mayRender
        if !mayRender { painter.reset() }
        self.fps = fps
        updateLink()
        if displayLink == nil && appearanceChanged { setNeedsDisplay() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLink()
    }

    private func updateLink() {
        let inputHasSignal = playbackActive && (reading?.frame.peak ?? 0) > 0.00001
        guard window != nil, mayRender, inputHasSignal || painter.hasEnergy else {
            stop()
            return
        }
        if displayLink == nil {
            let target = DisplayTarget(self)
            let link = CADisplayLink(target: target, selector: #selector(DisplayTarget.tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        if appliedFPS != fps {
            let maximum = Float(fps)
            displayLink?.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, maximum),
                                                                    maximum: maximum, preferred: maximum)
            appliedFPS = fps
        }
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        appliedFPS = nil
        lastTick = 0
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let elapsed = lastTick > 0 ? link.timestamp - lastTick : 1 / Double(fps)
        lastTick = link.timestamp
        diagnostics?.recordDisplay(interval: elapsed)
        let isFresh = reading.map { ProcessInfo.processInfo.systemUptime - $0.sampledAt < 0.36 } == true
        painter.advance(profile: profile, interval: min(0.10, elapsed), available: playbackActive && isFresh)
        setNeedsDisplay()
        if (!playbackActive || !isFresh || !painter.hasSignal) && !painter.hasEnergy { stop() }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        diagnostics?.recordDraw()
        painter.draw(in: context, bounds: bounds, profile: profile, bandLimit: bandLimit, albumColor: albumColor)
    }

    private final class DisplayTarget: NSObject {
        weak var owner: SpectrumRenderer?
        init(_ owner: SpectrumRenderer) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            if let owner { owner.tick(link) }
            else { link.invalidate() }
        }
    }
}

private final class SpectrumPainter {
    private let count = 128
    private var bands = [Float](repeating: 0, count: 128)
    private var peaks = [Float](repeating: 0, count: 128)
    private var envelope = [Float](repeating: 0, count: 128)
    private var history: [[Float]] = []
    private var target: AudioVisualizationFrame?
    private var waveOpacity: Float = 0

    var hasSignal: Bool { (target?.peak ?? 0) > 0.00001 }
    var hasEnergy: Bool {
        bands.contains { $0 > 0.00004 } || peaks.contains { $0 > 0.00004 }
            || envelope.contains { $0 > 0.00004 } || waveOpacity > 0.01
    }

    func reset() {
        for index in 0..<count { bands[index] = 0; peaks[index] = 0; envelope[index] = 0 }
        target = nil
        history.removeAll(keepingCapacity: true)
        waveOpacity = 0
    }

    func insert(_ reading: ImmersiveAudioReading, historySize: Int) {
        target = reading.frame
        if history.count >= historySize { history.removeFirst(history.count - historySize + 1) }
        history.append(reading.frame.waveform)
    }

    func advance(profile: ImmersiveProfile, interval: Double, available: Bool) {
        let attack = AudioVisualizationAnalysis.smoothingFactor(interval: interval, timeConstant: profile.attack * (1 + profile.smoothness))
        let release = AudioVisualizationAnalysis.smoothingFactor(interval: interval, timeConstant: profile.release * (1 + profile.smoothness))
        let decay = Float(exp(-interval / (profile.release * 1.8)))
        let data = available ? target : nil
        for index in 0..<count {
            let band = data?.spectrum[index] ?? 0
            bands[index] += (band - bands[index]) * (band > bands[index] ? attack : release)
            peaks[index] = profile.showsPeaks ? max(bands[index], peaks[index] * decay) : 0
            let value = abs(data?.waveform[index] ?? 0)
            envelope[index] += (value - envelope[index]) * (value > envelope[index] ? attack : release)
        }
        let amplitude: Float = available && hasSignal ? 1 : 0
        waveOpacity += (amplitude - waveOpacity) * (amplitude > waveOpacity ? attack : release)
    }

    func draw(in context: CGContext, bounds: CGRect, profile: ImmersiveProfile, bandLimit: Int, albumColor: UIColor) {
        let width = bounds.width * profile.visualWidth
        let x: CGFloat = switch profile.spectrumAlignment {
        case .leading: 0
        case .center: (bounds.width - width) / 2
        case .trailing: bounds.width - width
        }
        let rect = CGRect(x: x, y: 2, width: width, height: max(0, bounds.height - 4))
        guard rect.width > 0, rect.height > 0 else { return }
        let primary = UIColor(profile.spectrumColor.color)
        let color = profile.spectrumTint == .album ? albumColor : primary
        context.setAlpha(profile.spectrumOpacity)
        context.setStrokeColor(color.cgColor)
        context.setFillColor(color.cgColor)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(profile.lineWeight)
        let gain = profile.sensitivity * 3 * profile.amplitude
        let gradient = profile.spectrumTint == .gradient
            ? CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                         colors: [primary.cgColor, albumColor.cgColor] as CFArray, locations: [0, 1])
            : nil

        if profile.spectrum == .waveform {
            for (index, samples) in history.enumerated() where !samples.isEmpty && waveOpacity > 0.01 {
                let age = history.count - 1 - index
                context.setAlpha(profile.spectrumOpacity * CGFloat(waveOpacity) * pow(0.48, Double(age)))
                context.setStrokeColor((index == history.count - 1 ? color : albumColor).cgColor)
                context.addPath(waveform(samples, rect: rect, gain: gain, softness: profile.smoothness))
                if let gradient {
                    applyGradient(gradient, in: context, bounds: rect, stroked: true)
                } else {
                    context.strokePath()
                }
            }
            return
        }

        let envelopeMode = profile.spectrum == .mirrored && profile.usesEnvelope
        let bucketCount = min(count, limitFor(profile, bandLimit: bandLimit, envelopeMode: envelopeMode))
        let values = envelopeMode ? envelope : bands
        let mirror = profile.spectrum == .bars && profile.bilateralBands
        let path = CGMutablePath()
        let caps = CGMutablePath()
        for index in 0..<bucketCount {
            var bucket = mirror ? abs(index - bucketCount / 2) * 2 : index
            bucket = min(bucketCount - 1, bucket)
            if profile.reverseBands && !envelopeMode { bucket = bucketCount - bucket - 1 }
            let lower = bucket * count / bucketCount
            let upper = (bucket + 1) * count / bucketCount
            let energy = values[lower..<upper].max() ?? 0
            let magnitude = min(1, (envelopeMode ? Double(energy) : Double(energy).squareRoot()) * gain)
            guard magnitude > 0.002 else { continue }
            if profile.spectrum == .ring {
                let radius = max(0, (min(rect.width, rect.height) - profile.lineWeight * 2) / 2)
                let inner = radius * profile.ringRadius
                let end = profile.ringInward ? inner * (1 - magnitude) : inner + (radius - inner) * magnitude
                let angle = Double(index) * 2 * .pi / Double(bucketCount) + profile.ringAngle * .pi / 180 - .pi / 2
                path.move(to: CGPoint(x: rect.midX + cos(angle) * inner, y: rect.midY + sin(angle) * inner))
                path.addLine(to: CGPoint(x: rect.midX + cos(angle) * end, y: rect.midY + sin(angle) * end))
            } else {
                let column = rect.width / Double(bucketCount)
                let extent = rect.height * magnitude
                let y = profile.spectrum == .mirrored ? rect.midY - extent / 2 : rect.maxY - extent
                let barWidth = max(0.5, column * profile.columnsWeight - profile.gap * 0.35)
                let left = rect.minX + column * Double(index) + (column - barWidth) / 2
                path.addRoundedRect(in: CGRect(x: left, y: y, width: barWidth, height: extent),
                                    cornerWidth: min(3, barWidth / 2), cornerHeight: min(3, extent / 2))
                if profile.spectrum == .bars && profile.showsPeaks {
                    let peak = peaks[lower..<upper].max() ?? 0
                    let py = rect.maxY - rect.height * min(1, Double(peak).squareRoot() * gain)
                    caps.addRect(CGRect(x: left, y: py, width: barWidth, height: 1.5))
                }
            }
        }
        guard !path.isEmpty else { return }
        context.addPath(path)
        if let gradient {
            applyGradient(gradient, in: context, bounds: rect, stroked: profile.spectrum == .ring)
        } else if profile.spectrum == .ring {
            context.strokePath()
        } else {
            context.fillPath()
        }
        context.addPath(caps)
        context.fillPath()
    }

    private func applyGradient(_ gradient: CGGradient, in context: CGContext, bounds: CGRect, stroked: Bool) {
        context.saveGState()
        if stroked { context.replacePathWithStrokedPath() }
        context.clip()
        context.drawLinearGradient(gradient, start: CGPoint(x: bounds.minX, y: bounds.maxY),
                                   end: CGPoint(x: bounds.maxX, y: bounds.minY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    private func limitFor(_ profile: ImmersiveProfile, bandLimit: Int, envelopeMode: Bool) -> Int {
        min(bandLimit, envelopeMode ? 64 : profile.bands)
    }

    private func waveform(_ samples: [Float], rect: CGRect, gain: Double, softness: Double) -> CGPath {
        let path = CGMutablePath()
        let blend = Float(softness * 0.22)
        for index in samples.indices {
            let before = samples[max(0, index - 1)], after = samples[min(samples.count - 1, index + 1)]
            let sample = samples[index] * (1 - 2 * blend) + (before + after) * blend
            let point = CGPoint(x: rect.minX + rect.width * Double(index) / Double(max(1, samples.count - 1)),
                                y: rect.midY - rect.height * min(1, max(-1, Double(sample) * gain)) * 0.48)
            if index == 0 { path.move(to: point) }
            else { path.addLine(to: point) }
        }
        return path
    }
}

@MainActor @Observable final class ImmersiveVisualDiagnostics {
    struct Metrics {
        var callbacks = 0
        var draws = 0
        var analysis = 0
        var intervals = 0
        var intervalSum = 0.0
        var intervalSquares = 0.0
        var slower = 0
        var analysisTime = 0.0
        var seconds = 0.0
        var sampleRate: Double?
        var setups: Int?
        var lastPCM: Double?
    }

    @ObservationIgnored private var running = Metrics()
    @ObservationIgnored private var started = 0.0
    @ObservationIgnored private var budget = 60
    private(set) var metrics = Metrics()
    var request = 0
    var maximum = 60
    var effective = 60
    var active = false
    var bandCount = 64
    var savedPower = false
    var thermalLabel = ""
    var throttle = ""

    func update(request: Int, maximum: Int, effective: Int, active: Bool, bands: Int,
                savedPower: Bool, thermal: String, throttle: String) {
        self.request = request
        self.maximum = maximum
        self.effective = effective
        self.active = active
        self.bandCount = bands
        self.savedPower = savedPower
        self.thermalLabel = thermal
        self.throttle = throttle
        budget = effective
    }

    func recordAnalysis(_ reading: ImmersiveAudioReading) {
        running.analysis += 1
        running.analysisTime += reading.analysisTime
        running.sampleRate = reading.sampleRate
        running.setups = reading.setups
        running.lastPCM = reading.sampledAt
    }

    func recordDisplay(interval: Double) {
        running.callbacks += 1
        if interval > 0, interval < 0.5 {
            running.intervals += 1
            running.intervalSum += interval
            running.intervalSquares += interval * interval
            if interval > 1.5 / Double(budget) { running.slower += 1 }
        }
    }

    func recordDraw() { running.draws += 1 }

    func publish(at time: Double) {
        if started == 0 { started = time; return }
        let seconds = time - started
        guard seconds >= 0.75 else { return }
        running.seconds = seconds
        metrics = running
        running = Metrics(sampleRate: running.sampleRate, setups: running.setups, lastPCM: running.lastPCM)
        started = time
    }

    func reset() {
        running = .init()
        metrics = .init()
        started = ProcessInfo.processInfo.systemUptime
    }
}

struct ImmersiveVisualizationDiagnosticsSection: View {
    let model: ImmersiveVisualDiagnostics

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let snapshot = entries(now: ProcessInfo.processInfo.systemUptime)
            Section {
                ForEach(snapshot, id: \.label) { row in
                    LabeledContent(row.label, value: row.value)
                        .monospacedDigit()
                }
                Button("Copy Diagnostics", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = snapshot.map { "\($0.label) — \($0.value)" }.joined(separator: "\n")
                }
            } footer: {
                Text("Display callbacks, render draws, and analysis samples are measured separately. The display’s physical refresh rate is managed by the system.")
            }
        }
    }

    private struct Row {
        let label: String
        let value: String
        init(_ label: String, _ value: String) { self.label = label; self.value = value }
    }

    private func entries(now: Double) -> [Row] {
        let metrics = model.metrics
        let none = String(localized: "Not Measured")
        func number(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(1))) }
        func frequency(_ count: Int) -> String {
            metrics.seconds > 0 ? String(localized: "\(number(Double(count) / metrics.seconds)) Hz") : none
        }
        let average = metrics.intervals > 0 ? metrics.intervalSum / Double(metrics.intervals) : 0
        let deviation = metrics.intervals > 0
            ? sqrt(max(0, metrics.intervalSquares / Double(metrics.intervals) - average * average)) : 0
        let pcm = metrics.lastPCM.map { now - $0 < 0.5 } == true
        let millisecond: (Double) -> String = { value in String(localized: "\(number(1000 * value)) ms") }
        return [
            .init(String(localized: "Requested Frame Rate"), model.request == 0 ? String(localized: "Automatic") : "\(model.request)"),
            .init(String(localized: "Screen Maximum"), "\(model.maximum)"),
            .init(String(localized: "Effective Frame Rate Preference"), "\(model.effective)"),
            .init(String(localized: "Display Link Callbacks"), frequency(metrics.callbacks)),
            .init(String(localized: "Render Draws"), frequency(metrics.draws)),
            .init(String(localized: "Audio Analysis Rate"), frequency(metrics.analysis)),
            .init(String(localized: "Average Frame Interval"), metrics.intervals == 0 ? none : millisecond(average)),
            .init(String(localized: "Frame Interval Variation"), metrics.intervals == 0 ? none : millisecond(deviation)),
            .init(String(localized: "Slow Frames"), metrics.intervals == 0 ? none
                : (Double(metrics.slower) / Double(metrics.intervals)).formatted(.percent.precision(.fractionLength(1)))),
            .init(String(localized: "Average Analysis Time"), metrics.analysis == 0 ? none
                : millisecond(metrics.analysisTime / Double(metrics.analysis))),
            .init(String(localized: "FFT Configurations"), metrics.setups.map { $0.formatted() } ?? none),
            .init(String(localized: "PCM Data"), metrics.lastPCM == nil ? none : pcm ? String(localized: "Available") : String(localized: "Stale")),
            .init(String(localized: "PCM Format"), metrics.sampleRate.map { String(localized: "32-bit float · \(number($0)) Hz") } ?? none),
            .init(String(localized: "Frequency Bands"), "\(model.bandCount)"),
            .init(String(localized: "Audio Visualization"), model.active ? String(localized: "Active") : String(localized: "Inactive")),
            .init(String(localized: "Low Power Mode"), model.savedPower ? String(localized: "Enabled") : String(localized: "Disabled")),
            .init(String(localized: "Thermal State"), model.thermalLabel),
            .init(String(localized: "Resource Limit"), model.throttle)
        ]
    }
}
