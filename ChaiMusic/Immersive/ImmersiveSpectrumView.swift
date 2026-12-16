import ChaiMusicCore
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
    let timing: AudioVisualizationTiming
    let spectrum: AudioVisualizationAnalyzer.Spectrum?
    let position: AudioVisualizationSamplePosition
    let sampledAt: Double
    let analysisTime: Double
    let fftTime: Double?
    let bassUpdated: Bool
    let setups: Int
}

actor ImmersiveAudioSampler {
    private var previousInput: AudioVisualizationInput?
    private var lastSerial: UInt64?
    private var lastGeneration: UInt64?
    private var lastBass = 0.0
    private var lastFFTLength: Int?
    private var analyzer = AudioVisualizationAnalyzer()
    private var pcm = AudioVisualizationPCMAnalysis()
    private var left: [Float] = []
    private var right: [Float] = []

    func read(_ input: AudioVisualizationInput, near time: TimeInterval, spectrum: Bool, constrained: Bool,
              window: Int, points: Int, trigger: Bool, channel: Int) -> ImmersiveAudioReading? {
        if previousInput !== input {
            previousInput = input
            lastSerial = nil
            lastGeneration = nil
            lastFFTLength = nil
            pcm = .init()
        }
        guard let position = input.copyPCM(left: &left, right: &right, after: lastSerial, near: time) else { return nil }
        lastSerial = position.serial
        let start = ProcessInfo.processInfo.systemUptime
        let reset = lastGeneration != position.generation
        lastGeneration = position.generation
        let bass = spectrum && (reset || lastFFTLength == nil || start - lastBass >= (constrained ? 0.047 : 0.030))
        let frequencyStart = ProcessInfo.processInfo.systemUptime
        let bands = spectrum ? analyzer.spectrum(left.suffix(position.availableFrames),
            rightChannel: position.channels > 1 ? right.suffix(position.availableFrames) : nil,
            sampleRate: position.sampleRate, constrained: constrained, updateBass: bass) : nil
        let actualBass = bands != nil && (bass || lastFFTLength != bands?.lengths.first)
        lastFFTLength = bands?.lengths.first
        if actualBass { lastBass = start }
        let fftTime = bands == nil ? nil : ProcessInfo.processInfo.systemUptime - frequencyStart
        let timing = pcm.update(left: left, right: right, position: position, windowMS: window, points: points,
                                trigger: trigger, channel: channel)
        let end = ProcessInfo.processInfo.systemUptime
        return .init(timing: timing, spectrum: bands, position: position, sampledAt: end,
                     analysisTime: end - start, fftTime: fftTime, bassUpdated: actualBass, setups: analyzer.setupCount)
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
            || self.profile.usesEnvelope != profile.usesEnvelope
            || (frame != nil && reading != nil && frame?.position.generation != reading?.position.generation) {
            painter.reset()
            if self.source != source { reading = nil }
        }
        self.source = source
        if let frame, frame.sampledAt != reading?.sampledAt {
            painter.insert(frame, profile: profile)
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
        let inputHasSignal = playbackActive && (reading?.timing.peak ?? 0) > 0.0001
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
        let isFresh = reading.map { ProcessInfo.processInfo.systemUptime - $0.position.capturedAt < 0.35 } == true
        painter.advance(profile: profile, interval: min(0.10, elapsed), available: playbackActive && isFresh)
        setNeedsDisplay()
        if (!playbackActive || !isFresh || !painter.hasSignal) && !painter.hasEnergy { stop() }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let draw = painter.draw(in: context, bounds: bounds, profile: profile, bandLimit: bandLimit,
                               scale: window?.windowScene?.screen.scale ?? traitCollection.displayScale, albumColor: albumColor)
        diagnostics?.recordDraw(draw, reading: reading, profile: profile)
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

struct ImmersiveDrawStats {
    var columns = 0
    var lowEnergy = 0
    var upper = 0
    var gain = 0.0
    var scopePoints = 0
}

private final class SpectrumPainter {
    private let count = AudioVisualizationAnalyzer.bandCount
    private var bands = [Float](repeating: 0, count: AudioVisualizationAnalyzer.bandCount)
    private var peaks = [Float](repeating: 0, count: AudioVisualizationAnalyzer.bandCount)
    private var holds = [Double](repeating: 0, count: AudioVisualizationAnalyzer.bandCount)
    private var frequencies: [Double] = []
    private var maximumCachedFrequency = 0.0
    private var target: ImmersiveAudioReading?
    private var waveOpacity: Float = 0
    private var gainDB = 0.0
    private var lastAnalysisTime: Double?
    private var advancing = false
    private var colors: Palette?
    private var colorCacheKey: Palette.Key?

    var hasSignal: Bool { (target?.timing.peak ?? 0) >= 0.0001 }
    var hasEnergy: Bool { bands.contains { $0 > 0.0001 } || peaks.contains { $0 > 0.001 } || waveOpacity > 0.012 }

    func reset() {
        for index in bands.indices {
            bands[index] = 0
            peaks[index] = 0
            holds[index] = 0
        }
        target = nil
        gainDB = 0
        lastAnalysisTime = nil
        advancing = false
        waveOpacity = 0
    }

    func insert(_ reading: ImmersiveAudioReading, profile: ImmersiveProfile) {
        let difference = lastAnalysisTime.map { reading.sampledAt - $0 } ?? 0
        let amplitude = reading.timing.rms
        if profile.visualization.automaticGain, amplitude >= 0.003 {
            let reference = Double(AudioVisualizationDisplay.decibels(amplitude: amplitude))
            let desired = min(14, max(-12, -19 - reference))
            let rate = AudioVisualizationAnalysis.smoothingFactor(interval: min(0.15, difference), timeConstant: desired > gainDB ? 2.8 : 1.4)
            gainDB += (desired - gainDB) * Double(rate)
        } else if !profile.visualization.automaticGain {
            gainDB = 0
        }
        lastAnalysisTime = reading.sampledAt
        target = reading
    }

    func advance(profile: ImmersiveProfile, interval: Double, available: Bool) {
        advancing = available
        let options = profile.visualization
        let onset = Double(available ? target?.timing.onset ?? 0 : 0) * options.rhythm.onset
        let attack = AudioVisualizationAnalysis.smoothingFactor(interval: interval,
            timeConstant: profile.attack * (1 + profile.smoothness) * (1 - onset * 0.70))
        let release = AudioVisualizationAnalysis.smoothingFactor(interval: interval, timeConstant: profile.release * (1 + profile.smoothness))
        let decay = Float(exp(-interval / options.peakRelease))
        let data = available ? target?.spectrum?.bands : nil
        if available == false {
            for i in holds.indices { holds[i] = 0 }
        }
        if data != nil || bands.contains(where: { $0 > 0.0001 }) || peaks.contains(where: { $0 > 0.001 }) {
            for index in bands.indices {
                let band = data?[index] ?? 0
                bands[index] += (band - bands[index]) * (band > bands[index] ? attack : release)
                if profile.showsPeaks && profile.spectrum != .waveform && profile.spectrum != .flow {
                    if bands[index] > peaks[index] + 0.0001 {
                        peaks[index] = bands[index]
                        holds[index] = options.peakHold
                    } else if holds[index] > 0 {
                        holds[index] -= interval
                    } else {
                        peaks[index] = max(bands[index], peaks[index] * decay)
                    }
                } else { peaks[index] = 0 }
            }
        }
        let amplitude: Float = available && hasSignal ? 1 : 0
        waveOpacity += (amplitude - waveOpacity) * (amplitude > waveOpacity ? attack : release)
    }

    private struct Palette {
        struct Key: Equatable {
            let custom: ImmersiveColor
            let album: UIColor
            let mode: ImmersiveSpectrumTint
        }
        let color: CGColor
        let gradient: CGGradient?
        let ringColors: [CGColor]

        init(_ key: Key) {
            func brighten(_ base: UIColor) -> UIColor {
                var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                guard base.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return base }
                return UIColor(hue: hue, saturation: max(0.35, saturation), brightness: max(0.91, brightness), alpha: alpha)
            }
            let custom = UIColor(key.custom.color)
            let vivid = brighten(custom)
            let album = brighten(key.album)
            let accent: UIColor = switch key.mode {
            case .album, .gradient: album
            case .height: vivid
            case .fixed: custom
            case .highContrast: .white
            }
            color = accent.cgColor
            let gradientColors: [CGColor] = switch key.mode {
            case .gradient: [vivid.cgColor, album.cgColor]
            case .height: [vivid.withAlphaComponent(0.62).cgColor, UIColor.white.cgColor]
            case .fixed, .album, .highContrast: []
            }
            gradient = gradientColors.isEmpty ? nil : CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: gradientColors as CFArray, locations: [0, 1])
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            var redB: CGFloat = 0, greenB: CGFloat = 0, blueB: CGFloat = 0, alphaB: CGFloat = 0
            if key.mode == .gradient, vivid.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
               album.getRed(&redB, green: &greenB, blue: &blueB, alpha: &alphaB) {
                ringColors = (0..<12).map { sector in
                    let weight = (1 - cos(2 * CGFloat.pi * CGFloat(sector) / 12)) * 0.5
                    return UIColor(red: red + weight * (redB - red), green: green + weight * (greenB - green),
                                   blue: blue + weight * (blueB - blue), alpha: 1).cgColor
                }
            } else { ringColors = [] }
        }
    }

    func draw(in context: CGContext, bounds: CGRect, profile: ImmersiveProfile, bandLimit: Int,
              scale: CGFloat, albumColor: UIColor) -> ImmersiveDrawStats {
        let options = profile.visualization
        let width = bounds.width * profile.visualWidth
        let x: CGFloat = switch profile.spectrumAlignment {
        case .leading: 0
        case .center: (bounds.width - width) / 2
        case .trailing: bounds.width - width
        }
        let rect = CGRect(x: x, y: 2, width: width, height: max(0, bounds.height - 4))
        guard rect.width > 0, rect.height > 0 else { return .init() }
        let key = Palette.Key(custom: profile.spectrumColor, album: albumColor, mode: profile.spectrumTint)
        if key != colorCacheKey { colors = Palette(key); colorCacheKey = key }
        guard let colors else { return .init() }
        context.setAlpha(profile.spectrumOpacity)
        context.setStrokeColor(colors.color)
        context.setFillColor(colors.color)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setLineWidth(profile.lineWeight)
        let gain = gainDB + 20 * log10(max(0.1, profile.sensitivity) / 0.65)
        let range = options.rhythm == .highDynamic ? min(90, options.dynamicRange + 10) : options.dynamicRange
        let softness = bandLimit < 96 ? 0 : options.glow
        if profile.spectrum == .waveform {
            let pixels = rect.width * scale
            let preferredPoints = options.scopePoints == 0 ? (pixels < 700 ? 512 : pixels < 1400 ? 1024 : 2048) : options.scopePoints
            let points = drawScope(in: context, rect: rect, points: preferredPoints, profile: profile,
                                   gainDB: gain, colors: colors, glow: softness)
            return .init(gain: gain, scopePoints: points)
        }
        let envelope = profile.spectrum == .flow || (profile.spectrum == .mirrored && profile.usesEnvelope)
        var circumference = rect.width
        if profile.spectrum == .ring { circumference = min(rect.width, rect.height) * .pi * profile.ringRadius }
        let columns = AudioVisualizationDisplay.density(preference: profile.bands, width: circumference,
                                                       scale: scale, spacing: profile.gap, limit: bandLimit)
        if envelope {
            return drawHistory(in: context, rect: rect, columns: columns, profile: profile, gain: gain,
                               range: range, colors: colors, glow: softness)
        }

        var result = ImmersiveDrawStats(columns: columns, gain: gain)
        let maximumHz = target?.spectrum?.maximumHz ?? 20_000
        if frequencies.count != columns || maximumCachedFrequency != maximumHz {
            frequencies = (0..<columns).map { 20 * pow(maximumHz / 20, (Double($0) + 0.5) / Double(columns)) }
            maximumCachedFrequency = maximumHz
        }
        let columnsPath = CGMutablePath()
        let markers = CGMutablePath()
        let green = CGMutablePath(), yellow = CGMutablePath(), red = CGMutablePath()
        let led = profile.spectrum == .led
        let ring = profile.spectrum == .ring
        if ring { context.setLineWidth(min(profile.lineWeight, circumference / Double(columns) * 0.68)) }
        let arcPaths = ring && bandLimit >= 96 ? colors.ringColors.map { _ in CGMutablePath() } : []
        for index in 0..<columns {
            let bucket = spectrumIndex(index, count: columns, profile: profile)
            let energy = AudioVisualizationDisplay.aggregate(bands, bucket: bucket, of: columns)
            let hz = frequencies[bucket]
            let value = Double(AudioVisualizationDisplay.energyHeight(energy, range: range, gainDB: gain, frequency: hz))
            if value >= 0.98 { result.upper += 1 }
            if value < 0.001 { result.lowEnergy += 1 }
            let peak = profile.showsPeaks ? Double(AudioVisualizationDisplay.energyHeight(
                AudioVisualizationDisplay.aggregate(peaks, bucket: bucket, of: columns), range: range, gainDB: gain, frequency: hz)) : 0
            if ring {
                if value > 0.001 {
                    let path = arcPaths.isEmpty ? columnsPath : arcPaths[index * arcPaths.count / columns]
                    radial(path, index: index, of: columns, value: value * profile.amplitude, rect: rect, profile: profile)
                }
                if peak > 0.003 { radial(markers, index: index, of: columns, value: peak * profile.amplitude, rect: rect, profile: profile, marker: true) }
                continue
            }
            let column = rect.width / Double(columns)
            let bar = max(1 / max(1, scale), min(column * optionsWidth(profile), column - min(column * 0.60, profile.gap * 0.35)))
            let left = rect.minX + column * Double(index) + (column - bar) / 2
            let height = rect.height * value * profile.amplitude
            if led {
                let segments = options.ledSegments
                let step = rect.height / Double(segments)
                let measured = min(segments, Int(ceil(Double(segments) * value * profile.amplitude)))
                for level in 0..<measured {
                    let y = rect.maxY - Double(level + 1) * step
                    let group = Double(level) / Double(segments)
                    let path = options.classicLED ? (group >= 0.8 ? red : group >= 0.57 ? yellow : green) : columnsPath
                    let shape = CGRect(x: left, y: y, width: bar, height: step - min(step * 0.65, options.ledGap))
                    rounded(path, shape, radius: options.corner)
                }
            } else if height > 0.18 {
                let y = profile.spectrum == .mirrored ? max(rect.minY, rect.midY - height * options.symmetry) : rect.maxY - height
                let bottom = profile.spectrum == .mirrored ? min(rect.maxY, rect.midY + height * (1 - options.symmetry)) : rect.maxY
                rounded(columnsPath, CGRect(x: left, y: y, width: bar, height: bottom - y), radius: options.corner)
            }
            if peak > 0.003 {
                let y = profile.spectrum == .mirrored
                    ? max(rect.minY, rect.midY - rect.height * peak * profile.amplitude * options.symmetry)
                    : rect.maxY - rect.height * peak * profile.amplitude
                markers.addRect(CGRect(x: left, y: y, width: bar, height: 1.1))
            }
        }
        if profile.spectrum == .mirrored && options.centerLine { centerLine(in: context, rect: rect, color: colors.color) }
        if led && options.classicLED {
            paint(green, in: context, rect: rect, color: UIColor(red: 0.24, green: 0.94, blue: 0.52, alpha: 1).cgColor)
            paint(yellow, in: context, rect: rect, color: UIColor(red: 1, green: 0.80, blue: 0.20, alpha: 1).cgColor)
            paint(red, in: context, rect: rect, color: UIColor(red: 1, green: 0.29, blue: 0.31, alpha: 1).cgColor)
        } else if !arcPaths.isEmpty {
            if softness > 0 {
                for path in arcPaths { columnsPath.addPath(path) }
                paintGlow(columnsPath, in: context, color: colors.color, stroke: true, intensity: softness)
            }
            for (path, color) in zip(arcPaths, colors.ringColors) { paint(path, in: context, rect: rect, color: color, stroke: true) }
        } else {
            paint(columnsPath, in: context, rect: rect, color: colors.color, gradient: colors.gradient,
                  stroke: ring, radial: ring, glow: softness)
        }
        context.setAlpha(profile.spectrumOpacity * options.peakOpacity)
        paint(markers, in: context, rect: rect, color: UIColor(options.peakColor.color).cgColor,
              stroke: profile.spectrum == .ring)
        return result
    }

    private func optionsWidth(_ profile: ImmersiveProfile) -> Double { max(0.25, min(0.97, profile.columnsWeight)) }

    private func spectrumIndex(_ index: Int, count: Int, profile: ImmersiveProfile) -> Int {
        let mirrored = profile.bilateralBands && (profile.spectrum == .bars || profile.spectrum == .led)
        let bucket = mirrored ? min(count - 1, abs(2 * index + 1 - count)) : index
        return profile.reverseBands ? count - bucket - 1 : bucket
    }

    private func radial(_ path: CGMutablePath, index: Int, of columns: Int, value: Double, rect: CGRect,
                        profile: ImmersiveProfile, marker: Bool = false) {
        let radius = max(0, (min(rect.width, rect.height) - profile.lineWeight * 2) / 2)
        let inner = radius * profile.ringRadius
        let end = profile.ringInward ? inner * (1 - value) : inner + (radius - inner) * value
        let start = marker ? max(0, end + (profile.ringInward ? 1.3 : -1.3)) : inner
        let angle = Double(index) * 2 * .pi / Double(columns) + profile.ringAngle * .pi / 180 - .pi / 2
        let cosine = cos(angle), sine = sin(angle)
        path.move(to: CGPoint(x: rect.midX + cosine * start, y: rect.midY + sine * start))
        path.addLine(to: CGPoint(x: rect.midX + cosine * end, y: rect.midY + sine * end))
    }

    private func drawScope(in context: CGContext, rect: CGRect, points: Int, profile: ImmersiveProfile, gainDB: Double,
                           colors: Palette, glow: Double) -> Int {
        guard let timing = target?.timing, waveOpacity > 0.01 else { return 0 }
        centerLine(in: context, rect: rect, color: colors.color)
        let gain = pow(10, gainDB / 20) * 1.3 * profile.amplitude
        let stereo = !timing.waveformRight.isEmpty
        let primary = stereo ? CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height / 2) : rect
        let secondary = primary.offsetBy(dx: 0, dy: rect.height / 2)
        let inputs = [(timing.waveform, primary), (timing.waveformRight, secondary)]
        context.setAlpha(profile.spectrumOpacity * Double(waveOpacity))
        for (samples, area) in inputs where samples.count > 1 {
            let path = CGMutablePath()
            let count = min(points, samples.count)
            for index in 0..<count {
                let fraction = Double(index) / Double(count - 1)
                let first = index * samples.count / count
                let end = (index + 1) * samples.count / count
                var sample = samples[first]
                for position in (first + 1)..<end where abs(samples[position]) > abs(sample) {
                    sample = samples[position]
                }
                let y = AudioVisualizationDisplay.oscilloscopeY(sample, gain: gain)
                let point = CGPoint(x: area.minX + area.width * fraction,
                                    y: area.midY - area.height * y * 0.48)
                if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            paint(path, in: context, rect: area, color: colors.color, gradient: colors.gradient, stroke: true, glow: glow)
        }
        return min(points, timing.waveform.count)
    }

    private func drawHistory(in context: CGContext, rect: CGRect, columns: Int, profile: ImmersiveProfile,
                             gain: Double, range: Double, colors: Palette, glow: Double) -> ImmersiveDrawStats {
        let options = profile.visualization
        var result = ImmersiveDrawStats(columns: columns, gain: gain)
        guard let reading = target, !reading.timing.segments.isEmpty, waveOpacity > 0.01 else { return result }
        let segments = reading.timing.segments
        let frames = reading.position.sampleRate * options.historySeconds
        let age = advancing ? ProcessInfo.processInfo.systemUptime - reading.sampledAt : 0
        let advance = min(Double(reading.position.sampleRate) * 0.04, max(0, age) * reading.position.sampleRate)
        let end = Double(reading.timing.endFrame) + advance
        let start = end - frames
        var cursor = 0
        let top = CGMutablePath(), under = CGMutablePath()
        let outline = CGMutablePath()
        var curve = [(CGFloat, CGFloat, CGFloat)]()
        let mirror = profile.spectrum == .mirrored || options.historySymmetric
        let split = profile.spectrum == .mirrored ? options.symmetry : 0.5
        for index in 0..<columns {
            let offset = (Double(index) + 0.5) / Double(columns)
            let frame = start + offset * frames
            while cursor + 1 < segments.count && Double(segments[cursor + 1].endFrame) <= frame { cursor += 1 }
            let sample = segments[cursor]
            guard frame >= Double(segments[0].endFrame) - reading.position.sampleRate * 0.006,
                  frame <= Double(segments.last?.endFrame ?? 0) + reading.position.sampleRate * 0.007 else { continue }
            let next = segments[min(segments.count - 1, cursor + 1)]
            let progress = Float(min(1, max(0, (frame - Double(sample.endFrame)) / Double(max(1, next.endFrame - sample.endFrame)))))
            let first = options.historyUsesPeak ? sample.peak : sample.rms
            let second = options.historyUsesPeak ? next.peak : next.rms
            let energy = first + (second - first) * progress
            let rangeHeight = Double(AudioVisualizationDisplay.energyHeight(energy, range: range, gainDB: gain))
            let amplitudeHeight = pow(rangeHeight, 2.4)
            if amplitudeHeight >= 0.98 { result.upper += 1 }
            if amplitudeHeight < 0.001 { result.lowEnergy += 1 }
            let height = rect.height * amplitudeHeight * profile.amplitude
            let horizontal = options.reverseHistory ? 1 - offset : offset
            let x = rect.minX + rect.width * horizontal
            let center = mirror ? rect.midY : rect.maxY - 1
            let above = mirror ? center - min(rect.height / 2, height * split) : center - height
            let below = mirror ? center + min(rect.height / 2, height * (1 - split)) : center
            if options.historyBars || profile.spectrum == .mirrored {
                let barWidth = rect.width / Double(columns) * profile.columnsWeight
                rounded(top, CGRect(x: x - barWidth / 2, y: above, width: barWidth, height: below - above), radius: options.corner)
            } else {
                curve.append((x, above, below))
            }
            if options.historyLayers && glow > 0, height > 0.1 {
                under.move(to: CGPoint(x: x, y: above))
                under.addLine(to: CGPoint(x: x, y: below))
            }
        }
        if let start = curve.first, let last = curve.last {
            func appendEdge(_ points: [CGPoint], to path: CGMutablePath) {
                guard var previous = points.first else { return }
                for point in points.dropFirst() {
                    let middle = CGPoint(x: (previous.x + point.x) / 2, y: (previous.y + point.y) / 2)
                    path.addQuadCurve(to: middle, control: previous)
                    previous = point
                }
                path.addLine(to: previous)
            }
            let upper = curve.map { CGPoint(x: $0.0, y: $0.1) }
            let lower = curve.reversed().map { CGPoint(x: $0.0, y: $0.2) }
            top.move(to: CGPoint(x: start.0, y: start.1))
            appendEdge(upper, to: top)
            top.addLine(to: CGPoint(x: last.0, y: last.2))
            appendEdge(lower, to: top)
            top.closeSubpath()
            outline.move(to: CGPoint(x: start.0, y: start.1))
            appendEdge(upper, to: outline)
            if mirror {
                outline.move(to: CGPoint(x: last.0, y: last.2))
                appendEdge(lower, to: outline)
            }
        }
        let opacity = profile.spectrumOpacity * Double(waveOpacity)
        context.setAlpha(opacity * (outline.isEmpty ? 1 : 0.26))
        if options.centerLine { centerLine(in: context, rect: rect, color: colors.color) }
        paint(top, in: context, rect: rect, color: colors.color, gradient: colors.gradient, glow: outline.isEmpty ? glow : 0)
        if !outline.isEmpty {
            context.setAlpha(opacity)
            paint(outline, in: context, rect: rect, color: colors.color, gradient: colors.gradient, stroke: true, glow: glow)
        }
        if options.historyLayers && glow > 0 {
            context.setAlpha(profile.spectrumOpacity * glow * Double(waveOpacity))
            paint(under, in: context, rect: rect, color: colors.color, stroke: true)
        }
        return result
    }

    private func rounded(_ path: CGMutablePath, _ rect: CGRect, radius: Double) {
        guard rect.width > 0, rect.height > 0.15 else { return }
        let corner = min(rect.width, rect.height) * radius * 0.5
        path.addRoundedRect(in: rect, cornerWidth: corner, cornerHeight: corner)
    }

    private func centerLine(in context: CGContext, rect: CGRect, color: CGColor) {
        context.saveGState()
        context.setAlpha(0.26)
        context.setStrokeColor(color)
        context.setLineWidth(0.6)
        context.move(to: CGPoint(x: rect.minX, y: rect.midY))
        context.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        context.strokePath()
        context.restoreGState()
    }

    private func paint(_ path: CGPath, in context: CGContext, rect: CGRect, color: CGColor,
                       gradient: CGGradient? = nil, stroke: Bool = false, radial: Bool = false, glow: Double = 0) {
        guard !path.isEmpty else { return }
        if glow > 0 { paintGlow(path, in: context, color: color, stroke: stroke, intensity: glow) }
        context.saveGState()
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.addPath(path)
        if let gradient {
            if stroke { context.replacePathWithStrokedPath() }
            context.clip()
            let midpoint = CGPoint(x: rect.midX, y: rect.midY)
            if radial {
                context.drawRadialGradient(gradient, startCenter: midpoint, startRadius: 0, endCenter: midpoint,
                                           endRadius: min(rect.width, rect.height) / 2, options: [.drawsAfterEndLocation])
            } else {
                context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.maxY),
                                           end: CGPoint(x: rect.maxX, y: rect.minY),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        } else if stroke { context.strokePath() }
        else { context.fillPath() }
        context.restoreGState()
    }

    private func paintGlow(_ path: CGPath, in context: CGContext, color: CGColor, stroke: Bool, intensity: Double) {
        guard !path.isEmpty, let glowColor = color.copy(alpha: intensity * 0.25) else { return }
        context.saveGState()
        context.setStrokeColor(glowColor)
        context.setFillColor(glowColor)
        context.setShadow(offset: .zero, blur: intensity * 5, color: color.copy(alpha: intensity * 0.48))
        context.addPath(path)
        context.drawPath(using: stroke ? .stroke : .fill)
        context.restoreGState()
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
        var bass = 0
        var spectrum = 0
        var scope = 0
        var envelope = 0
        var fftP95: Double?
        var fftMean: Double?
        var waitTime = 0.0
        var renderLag = 0.0
        var renderSamples = 0
        var reportedSaturation = 0.0
        var spectrumDraws = 0
        var lastReading: ImmersiveAudioReading?
        var draw: ImmersiveDrawStats?
        var range = 62.0
    }

    @ObservationIgnored private var running = Metrics()
    @ObservationIgnored private var started = 0.0
    @ObservationIgnored private var budget = 60
    @ObservationIgnored private var fftDurations: [Double] = []
    @ObservationIgnored private var envelopeEnd: Int64?
    // Freshness uses the most recent accepted sample independently of the
    // one-second rate snapshots. TimelineView reads this only when it refreshes.
    @ObservationIgnored private(set) var lastPCM: Double? = nil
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
        running.sampleRate = reading.position.sampleRate
        running.setups = reading.setups
        lastPCM = reading.position.capturedAt
        running.lastReading = reading
        running.waitTime += max(0, reading.sampledAt - reading.position.capturedAt - reading.analysisTime)
        if reading.bassUpdated { running.bass += 1 }
        if reading.spectrum != nil { running.spectrum += 1 }
        if reading.timing.waveform.count > 2 { running.scope += 1 }
        if let end = reading.timing.segments.last?.endFrame, end != envelopeEnd {
            envelopeEnd = end
            running.envelope += 1
        }
        if let fft = reading.fftTime, fftDurations.count < 512 { fftDurations.append(fft) }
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

    func recordDraw(_ drawn: ImmersiveDrawStats, reading: ImmersiveAudioReading?, profile: ImmersiveProfile) {
        running.draws += 1
        running.draw = drawn
        running.range = profile.visualization.dynamicRange
        if drawn.columns > 0 {
            running.spectrumDraws += 1
            running.reportedSaturation += Double(drawn.upper) / Double(drawn.columns)
        }
        if let reading {
            running.renderLag += max(0, ProcessInfo.processInfo.systemUptime - reading.sampledAt)
            running.renderSamples += 1
        }
    }

    func publish(at time: Double) {
        if started == 0 { started = time; return }
        let seconds = time - started
        guard seconds >= 0.75 else { return }
        running.seconds = seconds
        if !fftDurations.isEmpty {
            let sorted = fftDurations.sorted()
            running.fftP95 = sorted[min(sorted.count - 1, Int(ceil(Double(sorted.count) * 0.95)) - 1)]
            running.fftMean = sorted.reduce(0, +) / Double(sorted.count)
        }
        fftDurations.removeAll(keepingCapacity: true)
        metrics = running
        var next = Metrics(sampleRate: running.sampleRate, setups: running.setups)
        next.lastReading = running.lastReading
        next.draw = running.draw
        next.range = running.range
        running = next
        started = time
    }

    func reset() {
        running = .init()
        metrics = .init()
        lastPCM = nil
        fftDurations.removeAll(keepingCapacity: true)
        envelopeEnd = nil
        started = ProcessInfo.processInfo.systemUptime
    }
}

struct ImmersiveVisualizationDiagnosticsSection: View {
    let model: ImmersiveVisualDiagnostics

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let snapshot = entries(now: ProcessInfo.processInfo.systemUptime)
            Section {
                ForEach(snapshot.indices, id: \.self) { index in
                    let row = snapshot[index]
                    LabeledContent(row.label, value: row.value)
                        .monospacedDigit()
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: row.label))
                        .accessibilityValue(Text(verbatim: row.value))
                        .accessibilityIdentifier("immersive.diagnostics.\(row.identifier ?? String(index))")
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
        let identifier: String?

        init(_ label: String, _ value: String, identifier: String? = nil) {
            self.label = label
            self.value = value
            self.identifier = identifier
        }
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
        let reading = metrics.lastReading
        let position = reading?.position
        let spectrum = reading?.spectrum
        let draw = metrics.draw
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(1))) }
        let pcmAge = model.lastPCM.map { max(0, now - $0) }
        let pcm = pcmAge.map { $0 < 0.35 } == true
        let millisecond: (Double) -> String = { value in String(localized: "\(number(1000 * value)) ms") }
        return [
            .init(String(localized: "PCM Data"), pcmAge == nil ? none : pcm ? String(localized: "Available") : String(localized: "Stale"),
                  identifier: "pcm"),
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
            .init(String(localized: "PCM Format"), metrics.sampleRate.map { String(localized: "32-bit float · \(number($0)) Hz") } ?? none),
            .init(String(localized: "Bass FFT Rate"), frequency(metrics.bass)),
            .init(String(localized: "Mid and High FFT Rate"), frequency(metrics.spectrum)),
            .init(String(localized: "Oscilloscope Rate"), frequency(metrics.scope)),
            .init(String(localized: "Envelope Publication Rate"), frequency(metrics.envelope)),
            .init(String(localized: "FFT Lengths"), spectrum?.lengths.map { $0.formatted() }.joined(separator: " / ") ?? none),
            .init(String(localized: "FFT Resolution"), spectrum.map { result in
                result.lengths.map { number((position?.sampleRate ?? 0) / Double($0)) }.joined(separator: " / ") + " Hz"
            } ?? none),
            .init(String(localized: "FFT Window Durations"), spectrum.map { result in
                result.lengths.map { millisecond(Double($0) / max(1, position?.sampleRate ?? 1)) }.joined(separator: " / ")
            } ?? none),
            .init(String(localized: "Frequency Range"), spectrum.map { "20–\(number($0.maximumHz)) Hz" } ?? none),
            .init(String(localized: "Spectral Bands with Bin Evidence"), spectrum.map {
                "\($0.bands.count - $0.interpolated - $0.unresolved)"
            } ?? none),
            .init(String(localized: "Interpolated Analysis Bands"), spectrum.map { "\($0.interpolated)" } ?? none),
            .init(String(localized: "Bands Below FFT Resolution"), spectrum.map { "\($0.unresolved)" } ?? none),
            .init(String(localized: "Strongest Measured Bass Bin"), spectrum?.strongestMeasuredBassHz.map { number($0) + " Hz" } ?? none),
            .init(String(localized: "Strongest Measured Bass Level"), spectrum?.strongestMeasuredBassAmplitude.map {
                number(Double(AudioVisualizationDisplay.decibels(amplitude: $0))) + " dBFS"
            } ?? none),
            .init(String(localized: "Display Columns"), draw.map { "\($0.columns)" } ?? none),
            .init(String(localized: "Low Energy Columns"), draw.map { "\($0.lowEnergy)" } ?? none),
            .init(String(localized: "Unmapped Bands"), spectrum.map { result in
                result.bands.count(where: { !$0.isFinite }).formatted()
            } ?? none),
            .init(String(localized: "PCM Channels"), position.map { "\($0.channels)" } ?? none),
            .init(String(localized: "PCM Ring Capacity"), "\(AudioVisualizationInput.capacity)"),
            .init(String(localized: "Contiguous PCM Frames"), position.map { "\($0.availableFrames)" } ?? none),
            .init(String(localized: "Oscilloscope Points"), draw.flatMap { $0.scopePoints > 0 ? $0.scopePoints.formatted() : nil } ?? none),
            .init(String(localized: "Available Envelope History"), reading.map { value in
                let span = (value.timing.segments.last?.endFrame ?? 0) - (value.timing.segments.first?.endFrame ?? 0)
                return millisecond(Double(span) / value.position.sampleRate)
            } ?? none),
            .init(String(localized: "PCM Discontinuities"), position.map { "\($0.discontinuities)" } ?? none),
            .init(String(localized: "Overwritten PCM Frames"), position.map { "\($0.overwrittenFrames)" } ?? none),
            .init(String(localized: "Observed Missing PCM Frames"), reading.map { "\($0.timing.unreadFrames + $0.position.observedGapFrames)" } ?? none),
            .init(String(localized: "Last PCM Data Age"), pcmAge.map(millisecond) ?? none),
            .init(String(localized: "PCM Freshness Limit"), millisecond(0.35)),
            .init(String(localized: "Source RMS"), reading.map { number(Double(AudioVisualizationDisplay.decibels(amplitude: $0.timing.rms))) + " dBFS" } ?? none),
            .init(String(localized: "Source Peak"), reading.map { number(Double(AudioVisualizationDisplay.decibels(amplitude: $0.timing.peak))) + " dBFS" } ?? none),
            .init(String(localized: "Source Frames at Full Scale"), reading.map { percent(Double($0.timing.fullScaleRatio)) } ?? none),
            .init(String(localized: "Display Gain"), draw.map { number($0.gain) + " dB" } ?? none),
            .init(String(localized: "Display Range"), number(metrics.range) + " dB"),
            .init(String(localized: "Noise Floor"), "−80 dBFS"),
            .init(String(localized: "Display Limiting"), String(localized: "Soft Knee")),
            .init(String(localized: "Columns Near Display Ceiling"), draw.flatMap { $0.columns > 0 ? percent(Double($0.upper) / Double($0.columns)) : nil } ?? none),
            .init(String(localized: "Average Display Saturation"), metrics.spectrumDraws > 0
                ? percent(metrics.reportedSaturation / Double(metrics.spectrumDraws)) : none),
            .init(String(localized: "Average FFT Time"), metrics.fftMean.map(millisecond) ?? none),
            .init(String(localized: "FFT Time P95"), metrics.fftP95.map(millisecond) ?? none),
            .init(String(localized: "PCM Queue Delay"), metrics.analysis > 0 ? millisecond(metrics.waitTime / Double(metrics.analysis)) : none),
            .init(String(localized: "Analysis to Draw Delay"), metrics.renderSamples > 0 ? millisecond(metrics.renderLag / Double(metrics.renderSamples)) : none),
            .init(String(localized: "Hardware Output Delay"), none),
            .init(String(localized: "Audio Visualization"), model.active ? String(localized: "Active") : String(localized: "Inactive")),
            .init(String(localized: "Low Power Mode"), model.savedPower ? String(localized: "Enabled") : String(localized: "Disabled")),
            .init(String(localized: "Thermal State"), model.thermalLabel),
            .init(String(localized: "Resource Limit"), model.throttle)
        ]
    }
}
