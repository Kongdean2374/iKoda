import Accelerate
import AudioToolbox
import AVFoundation
import MediaToolbox
import ObjectiveC
import os

/// The mixer channel each song plays through with AutoMix or the equalizer on: an
/// `MTAudioProcessingTap` on the item's audio that applies the equalizer's curve, then an
/// `Automation` (gain, high-pass, low-pass) by the item's own time, sample by sample, so
/// fades never step and filter sweeps never zipper.
///
/// The render thread never waits: it takes the newest automation only when the lock is free
/// and otherwise keeps the one it has. Levels it measures are left for the player to read
/// the same way.
final class TransitionDSP: @unchecked Sendable {
    struct Meter: Sendable {
        /// The block's peak after processing, and the item time it was at.
        var peak: Float = 0
        var rms: Float = 0
        var time: Double = 0
        var gain: Float = 1
        var highPass: Float = Automation.highPassOff
        var lowPass: Float = 20_000
        var measuredFrames: Int = 0
        var eqRecoverySmoothedGain: Float? = nil
        var minimumLimiterGain: Float? = nil
    }

    private struct Shared {
        var automation = Automation()
        var version = 0
        var meter = Meter()
        var diagnosticInterval = DiagnosticTapInterval()
        var diagnosticEnabled = false
        var diagnosticGeneration: UInt64 = 0
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    private var pendingDiagnosticInterval = DiagnosticTapInterval()
    private var diagnosticGeneration: UInt64?

    func beginDiagnosticCapture() {
        shared.withLock { state in
            state.diagnosticGeneration &+= 1
            state.diagnosticInterval = DiagnosticTapInterval()
            state.diagnosticEnabled = true
        }
    }

    func endDiagnosticCapture() -> DiagnosticTapInterval? {
        shared.withLock { state in
            state.diagnosticEnabled = false
            let snapshot = state.diagnosticInterval
            state.diagnosticInterval = DiagnosticTapInterval()
            return snapshot.blocks > 0 ? snapshot : nil
        }
    }

    /// Called only outside the render thread; drain published interval once.
    func takeDiagnosticInterval() -> DiagnosticTapInterval? {
        shared.withLock { state in
            guard state.diagnosticInterval.blocks > 0 else { return nil }
            let snapshot = state.diagnosticInterval
            state.diagnosticInterval = DiagnosticTapInterval()
            return snapshot
        }
    }
    let visualization = AudioVisualizationInput()
    let label: String
    private let enhancementControl: AudioEnhancementControl?
    private let sourceMetadata: AudioStreamMetadata?
    private let neuralBackend: NeuralInferenceBackend?
    private var enhancementConfiguration = AudioEnhancementConfiguration()
    private var enhancement: AudioEnhancementProcessor?
    private var enhancementTiming = AudioEnhancementTiming()
    private var emergencyGuard = EmergencySignalGuard(rate: 44_100)
    private var peakLimiter = IntersamplePeakLimiter(rate: 44_100)
    private var eqHeadroom = AdaptiveEQHeadroom(rate: 44_100, stereo: true)
    private var peakLastEnd: Double?
    private let peakReport = OSAllocatedUnfairLock(initialState: (peak: Optional<Float>.none, latency: 0))
    private let emergencyReport = OSAllocatedUnfairLock(initialState: (events: UInt64(0), attenuating: false, available: false))
    private var enhancementFormat = AudioEnhancementTelemetry(limit: .prepared)
    private let enhancementReport = OSAllocatedUnfairLock(initialState: (AudioEnhancementTelemetry(limit: .prepared), AudioEnhancementTiming()))
    private var reportedEnhancementActive = false

    var enhancementTelemetry: AudioEnhancementTelemetry {
        var (report, timing) = enhancementReport.withLock { $0 }
        timing.summarize(&report)
        let safety = emergencyReport.withLock { $0 }
        if safety.available {
            report.emergencyEvents = safety.events
            report.emergencyAttenuating = safety.attenuating
        }
        let peak = peakReport.withLock { $0 }
        report.estimatedTruePeak = peak.peak
        report.algorithmicLatencyFrames = report.sampleRate == nil ? nil : peak.latency
        let final = shared.withLock { $0.meter }
        if final.measuredFrames > 0 {
            report.finalTapRMS = final.rms
            report.finalTapSamplePeak = final.peak
            report.finalTapStartSeconds = final.time
            report.finalTapFrames = final.measuredFrames
            report.eqRecoverySmoothedGain = final.eqRecoverySmoothedGain
            report.finalTapAutomationGain = final.gain
            report.finalTapLimiterGain = final.minimumLimiterGain
        }
        return report
    }

    // Render-thread state, touched only by the tap's callbacks.
    private var automation = Automation()
    private var version = -1
    private var sampleRate: Double = 44_100
    private var isFloat = true
    private struct HighPassStages {
        var first = Biquad()
        var second = Biquad()
    }
    private var highPassStages: [HighPassStages] = []
    private var lowPassStage: [Biquad] = []
    private var highPassOn = false
    private var lowPassOn = false
    private var lastHighPass: Float = 0
    private var lastLowPass: Float = 0
    private var formatNoted = false
    private var appliedSoundSerial = -1
    private struct PreparedSound: Sendable {
        var serial: Int
        var design: Equalizer.Design
        var protects: Bool
    }
    private struct EqualizerConfiguration: Sendable {
        var settings = SoundSettings()
        var preset = EqualizerPreset.off
        var revision = 0

        func prepare(at rate: Double) -> PreparedSound {
            PreparedSound(serial: revision, design: Equalizer.soundDesign(settings, preset: preset, sampleRate: rate),
                          protects: settings.requiresProcessing(preset: preset))
        }
    }
    private struct EqualizerPreparation: Sendable {
        var configuration = EqualizerConfiguration()
        var rates = [Double: Int]()
        var prepared = [Double: PreparedSound]()
        var scheduled = false
    }
    private static let equalizerPreparation = OSAllocatedUnfairLock(initialState: EqualizerPreparation())
    private static let equalizerWorker = DispatchQueue(label: "ChaiMusic.EqualizerPreparation", qos: .userInitiated)
    private var registeredEqualizerRate: Double?
    private var soundProcessors: [SoundProcessor] = []
    private var protectsSound = false
    private var soundProtectionRequested = false

    init(label: String, enhancementControl: AudioEnhancementControl? = nil, sourceMetadata: AudioStreamMetadata? = nil) {
        self.label = label
        self.enhancementControl = enhancementControl
        self.sourceMetadata = sourceMetadata
        // The tap is constructed before attachment. Model setup and tensor
        // allocation stay out of AVFoundation’s audio callback lifecycle.
        self.neuralBackend = enhancementControl != nil && AudioEnhancementSource(metadata: sourceMetadata).compressed
            ? NeuralInferenceBackend() : nil
    }

    func set(_ automation: Automation) {
        shared.withLock {
            $0.automation = automation
            $0.version += 1
        }
    }

    /// Ease back to an open channel at full gain from wherever the moves are at `time`, over
    /// `seconds`, so stopping a transition part-way never clicks.
    func release(at time: Double, over seconds: Double = 0.3) {
        shared.withLock {
            let current = $0.automation
            guard !current.isEmpty else { return }
            var open = Automation()
            open.gain = Automation.ramp(time, time + seconds, from: current.gain(at: time), to: 1)
            open.highPass = Automation.ramp(time, time + seconds, from: current.highPass(at: time), to: Automation.highPassOff)
            open.lowPass = Automation.ramp(time, time + seconds, from: current.lowPass(at: time), to: 20_000)
            $0.automation = open
            $0.version += 1
        }
    }

    func clear() { set(Automation()) }

    var meter: Meter { shared.withLock { $0.meter } }

    // MARK: Equalizer

    static func setEqualizer(_ gains: [Float]) {
        var settings = SoundSettings()
        settings.customEnabled = true
        settings.gains = gains
        setSoundSettings(settings, preset: .off)
    }

    static func setSoundSettings(_ settings: SoundSettings, preset: EqualizerPreset) {
        var legacy = settings.normalized
        legacy.enhancement = .init()
        let configuration = legacy
        let needsWork = equalizerPreparation.withLock { state in
            guard state.configuration.settings != configuration || state.configuration.preset != preset else { return false }
            state.configuration.settings = configuration
            state.configuration.preset = preset
            state.configuration.revision += 1
            return Self.scheduleEqualizer(&state)
        }
        if needsWork { equalizerWorker.async { prepareEqualizerChanges() } }
    }

    private static func scheduleEqualizer(_ state: inout EqualizerPreparation) -> Bool {
        guard !state.scheduled, !state.rates.isEmpty else { return false }
        state.scheduled = true
        return true
    }

    private static func prepareEqualizerChanges() {
        while true {
            let (configuration, rates) = equalizerPreparation.withLock { ($0.configuration, Array($0.rates.keys)) }
            let designs = rates.map { ($0, configuration.prepare(at: $0)) }
            let finished = equalizerPreparation.withLock { state in
                guard state.configuration.revision == configuration.revision else { return false }
                for (rate, design) in designs where state.rates[rate] != nil { state.prepared[rate] = design }
                guard state.rates.keys.allSatisfy({ state.prepared[$0]?.serial == configuration.revision }) else { return false }
                state.scheduled = false
                return true
            }
            if finished { return }
        }
    }

    private func registerEqualizerRate() -> PreparedSound {
        unregisterEqualizerRate()
        let rate = sampleRate
        registeredEqualizerRate = rate
        let snapshot = Self.equalizerPreparation.withLock { state in
            state.rates[rate, default: 0] += 1
            return (state.configuration, state.prepared[rate])
        }
        let prepared: PreparedSound
        if let cached = snapshot.1, cached.serial == snapshot.0.revision { prepared = cached }
        else { prepared = snapshot.0.prepare(at: rate) }
        let needsWork = Self.equalizerPreparation.withLock { state in
            guard state.configuration.revision == prepared.serial else { return Self.scheduleEqualizer(&state) }
            state.prepared[rate] = prepared
            return false
        }
        if needsWork { Self.equalizerWorker.async { Self.prepareEqualizerChanges() } }
        return prepared
    }

    private func unregisterEqualizerRate() {
        guard let rate = registeredEqualizerRate else { return }
        registeredEqualizerRate = nil
        Self.equalizerPreparation.withLock { state in
            let clients = state.rates[rate, default: 1] - 1
            if clients == 0 {
                state.rates[rate] = nil
                state.prepared[rate] = nil
            } else { state.rates[rate] = clients }
        }
    }

    // MARK: Attaching

    /// The channel of `item`, if it has one.
    static func of(_ item: AVPlayerItem) -> TransitionDSP? {
        objc_getAssociatedObject(item, &dspKey) as? TransitionDSP
    }

    /// Give `item` a channel. Needs the asset's audio track, so it waits for the asset to
    /// load that; before the item plays, so attaching never interrupts sound.
    @MainActor
    static func attach(to item: AVPlayerItem, label: String, enhancement: AudioEnhancementControl? = nil,
                       sourceMetadata: AudioStreamMetadata? = nil) async -> TransitionDSP? {
        if let existing = of(item) { return existing }
        let asset = item.asset
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            AutoMixLog.note("tap for \(label): no audio track")
            return nil
        }
        // Track loading yields the main actor; another attachment may have completed.
        if let existing = of(item) { return existing }
        guard !Task.isCancelled, item.audioMix == nil else { return nil }
        let dsp = TransitionDSP(label: label, enhancementControl: enhancement, sourceMetadata: sourceMetadata)
        guard let tap = makeTap(dsp) else {
            AutoMixLog.note("tap for \(label): MTAudioProcessingTapCreate failed")
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
        objc_setAssociatedObject(item, &dspKey, dsp, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return dsp
    }

    private static func makeTap(_ dsp: TransitionDSP) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(dsp).toOpaque(),
            init: { _, clientInfo, storage in
                storage.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().prepare(format.pointee)
            },
            unprepare: { tap in
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().unprepare()
            },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                var range = CMTimeRange()
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, &range, framesOut)
                guard status == noErr else { return }
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .process(buffers, frames: Int(framesOut.pointee), range: range)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged.passUnretained(dsp).release()
            return nil
        }
        return tap
    }

    // MARK: Rendering

    func prepare(_ format: AudioStreamBasicDescription) {
        pendingDiagnosticInterval = DiagnosticTapInterval()
        diagnosticGeneration = nil
        shared.withLock { state in
            if !state.diagnosticEnabled { state.diagnosticInterval = DiagnosticTapInterval() }
        }
        sampleRate = format.mSampleRate.isFinite && format.mSampleRate > 0 ? format.mSampleRate : 44_100
        isFloat = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
        let channels = Int(format.mChannelsPerFrame)
        emergencyGuard = EmergencySignalGuard(rate: sampleRate)
        peakLimiter = IntersamplePeakLimiter(rate: sampleRate); peakLastEnd = nil
        eqHeadroom = AdaptiveEQHeadroom(rate: sampleRate, stereo: channels == 2)
        peakReport.withLock { $0 = (nil, 0) }
        shared.withLock { $0.meter = Meter() }
        emergencyReport.withLock { $0 = (0, false, false) }
        let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        enhancementTiming = AudioEnhancementTiming()
        enhancement = isFloat ? AudioEnhancementProcessor(rate: format.mSampleRate, channels: channels, isInterleaved: interleaved,
            source: .init(metadata: sourceMetadata, decodedChannels: channels), neuralBackend: neuralBackend) : nil
        enhancementFormat = enhancement?.telemetry ?? .init(limit: .unsupportedPCM, sampleRate: format.mSampleRate,
                                                              channels: channels, isInterleaved: interleaved)
        enhancementReport.withLock { $0 = (enhancementFormat, enhancementTiming) }
        reportedEnhancementActive = false
        highPassStages = Array(repeating: HighPassStages(), count: channels)
        lowPassStage = (0..<channels).map { _ in Biquad() }
        soundProcessors = (0..<channels).map { _ in SoundProcessor() }
        highPassOn = false
        lowPassOn = false
        lastHighPass = 0
        lastLowPass = 0
        appliedSoundSerial = -1
        applyPreparedSound(registerEqualizerRate())
        if !formatNoted {
            formatNoted = true
            let line = "tap \(label): \(Int(sampleRate)) Hz, \(channels) ch, float \(isFloat), interleaved \(interleaved)"
            DispatchQueue.global(qos: .utility).async { AutoMixLog.note(line) }
        }
    }

    func unprepare() {
        shared.withLock { state in
            if state.diagnosticEnabled, diagnosticGeneration == state.diagnosticGeneration {
                state.diagnosticInterval.merge(pendingDiagnosticInterval)
            }
        }
        pendingDiagnosticInterval = DiagnosticTapInterval()
        unregisterEqualizerRate()
        enhancement = nil
        peakLimiter.reset(); peakLastEnd = nil
        eqHeadroom.reset()
        peakReport.withLock { $0 = (nil, 0) }
        shared.withLock { $0.meter = Meter() }
        emergencyReport.withLock { $0 = (0, false, false) }
        enhancementTiming = AudioEnhancementTiming()
        enhancementReport.withLock { $0 = (.init(limit: .prepared), enhancementTiming) }
        reportedEnhancementActive = false
    }

    /// Coefficients and per-sample interpolation are refreshed every this many frames.
    private static let chunk = 32

    private func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, range: CMTimeRange) {
        // One non-blocking control read per callback; no interval math when disabled.
        if let state = shared.withLockIfAvailable({ state in
            (state.diagnosticEnabled ? state.diagnosticGeneration : nil,
             state.version == version ? nil : (state.automation, state.version))
        }) {
            if state.0 != diagnosticGeneration {
                pendingDiagnosticInterval = DiagnosticTapInterval()
                diagnosticGeneration = state.0
            }
            if let fresh = state.1 {
                automation = fresh.0
                version = fresh.1
            }
        }
        let diagnosticCallbackStarted = diagnosticGeneration == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        guard isFloat, frames > 0, range.start.isValid else { return }
        // The list's buffers sit inline after its count; read them in place (the CoreAudio
        // overlay's UnsafeMutableAudioBufferListPointer isn't in every SDK this builds with).
        let offset = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers) ?? MemoryLayout<UInt32>.stride * 2
        let first = UnsafeMutableRawPointer(list).advanced(by: offset).assumingMemoryBound(to: AudioBuffer.self)
        let buffers = UnsafeMutableBufferPointer(start: first, count: Int(list.pointee.mNumberBuffers))
        // Prevent invalid/very large samples from contaminating recursive DSP filters.
        let finalPCM = emergencyPCM(buffers, frames: frames)
        if let pcm = finalPCM {
            emergencyGuard.sanitize(left: pcm.left, stride: pcm.stride, right: pcm.right, rightStride: pcm.rightStride, frames: frames)
        }
        let start = range.start.seconds
        // Item seconds per frame: faster than 1 / sampleRate while the song plays sped up.
        let step = range.duration.isValid && range.duration.seconds > 0 ? range.duration.seconds / Double(frames) : 1 / sampleRate
        if let last = peakLastEnd, abs(start - last) > max(0.002, 4 * step) {
            peakLimiter.reset(); eqHeadroom.reset()
        }
        peakLastEnd = start + Double(frames) * step
        let enhanced = processEnhancement(buffers, frames: frames)
        // Only the validated PCM layout can use adaptive gain or bypass the
        // old soft knee: every such sample reaches the final peak limiter.
        let supportsFinalLimiter = finalPCM != nil
        var diagnosticTruePeak: Float? = nil
        var minimumLimiterGain: Float? = nil
        let appliedEQ = applyEqualizer(buffers, frames: frames, pcm: finalPCM, recordRange: diagnosticGeneration != nil)
        let active = !automation.isEmpty || highPassOn || lowPassOn

        if active {
            var frame = 0
            var gainFrom = automation.gain(at: start)
            while frame < frames {
                let count = min(Self.chunk, frames - frame)
                let t = start + Double(frame) * step
                let gainTo = automation.gain(at: t + Double(count) * step)
                updateFilters(highPass: automation.highPass(at: t), lowPass: automation.lowPass(at: t))
                for (c, buffer) in buffers.enumerated() {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    // Interleaved buffers hold every channel; non-interleaved, one each.
                    let stride = Int(buffer.mNumberChannels)
                    guard stride > 0 else { continue }
                    let availableFrames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / stride
                    let safeCount = min(count, max(0, availableFrames - frame))
                    for ch in 0..<stride {
                        let channel = buffers.count > 1 ? c : ch
                        guard channel < lowPassStage.count else { continue }
                        for i in 0..<safeCount {
                            let index = (frame + i) * stride + ch
                            var x = data[index]
                            if highPassOn {
                                x = highPassStages[channel].first.run(x)
                                x = highPassStages[channel].second.run(x)
                            }
                            if lowPassOn { x = lowPassStage[channel].run(x) }
                            let g = gainFrom + (gainTo - gainFrom) * Float(i) / Float(count)
                            x *= g
                            // AutoMix's gain and filters are processing too, even with EQ off.
                            // Bound the post-automation source before Player budgets the mix.
                            if !supportsFinalLimiter { x = SoundSafety.limit(x, ceiling: 1) }
                            data[index] = x
                        }
                    }
                }
                gainFrom = gainTo
                frame += count
            }
        } else if !supportsFinalLimiter && (protectsSound || enhanced) {
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let count = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride, frames * Int(buffer.mNumberChannels))
                for i in 0..<count { data[i] = SoundSafety.limit(data[i], ceiling: 1) }
            }
        }
        // Independent, mandatory guard after enhancement, EQ and transition automation.
        if let pcm = finalPCM {
            emergencyGuard.process(left: pcm.left, stride: pcm.stride, right: pcm.right, rightStride: pcm.rightStride, frames: frames)
            _ = emergencyReport.withLockIfAvailable { $0 = (emergencyGuard.events, emergencyGuard.isAttenuating, true) }
            // Protect the actual post-EQ/transition PCM, without feeding the
            // emergency detector attenuated peaks or replaying a held sample
            // after it has tripped. Reset lookahead across item-time jumps.
            if emergencyGuard.isAttenuating {
                peakLimiter.reset(); eqHeadroom.reset()
                _ = peakReport.withLockIfAvailable { $0 = (nil, 0) }
            } else {
                let enabled = enhanced || protectsSound || active
                peakLimiter.beginBlock()
                for i in 0..<frames {
                    let l = i * pcm.stride, r = i * pcm.rightStride
                    let a = pcm.left[l], b = pcm.right?[r] ?? a
                    let y = peakLimiter.run(a, b, enabled: enabled)
                    pcm.left[l] = y[0]; pcm.right?[r] = y[1]
                }
                let latency = peakLimiter.latencyFrames
                let value: Float? = latency > 0 ? peakLimiter.measuredPeak : nil
                diagnosticTruePeak = value
                minimumLimiterGain = peakLimiter.minimumBlockGain
                _ = peakReport.withLockIfAvailable { $0 = (value, latency) }
            }
        } else {
            _ = emergencyReport.withLockIfAvailable { $0.available = false }
            _ = peakReport.withLockIfAvailable { $0 = (nil, 0) }
        }
        // Meter the protected samples, not the pre-guard signal.
        var peak: Float = 0
        var sumSquares: Float = 0
        var samples = 0
        for buffer in buffers {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = min(Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride, frames * Int(buffer.mNumberChannels))
            guard count > 0 else { continue }
            if supportsFinalLimiter {
                // The guard guarantees finite mono/stereo PCM in this layout.
                var bufferPeak: Float = 0
                var bufferSquares: Float = 0
                vDSP_maxmgv(data, 1, &bufferPeak, vDSP_Length(count))
                vDSP_svesq(data, 1, &bufferSquares, vDSP_Length(count))
                peak = max(peak, bufferPeak)
                sumSquares += bufferSquares
            } else {
                for i in 0..<count {
                    let x = data[i]
                    if x.isFinite { peak = max(peak, abs(x)); sumSquares += x * x }
                }
            }
            samples += count
        }
        samples = max(1, samples)
        let meter = Meter(peak: peak, rms: (sumSquares / Float(samples)).squareRoot(), time: start,
                          gain: automation.gain(at: start), highPass: highPassOn ? lastHighPass : Automation.highPassOff,
                          lowPass: lowPassOn ? lastLowPass : 20_000, measuredFrames: frames,
                          eqRecoverySmoothedGain: supportsFinalLimiter ? eqHeadroom.gain : nil,
                          minimumLimiterGain: minimumLimiterGain)
        _ = shared.withLockIfAvailable { $0.meter = meter }
        visualization.capture(buffers, frames: frames, rate: sampleRate, end: start + Double(frames) * step, secondsPerFrame: step)
        // Include enhancement, EQ, transition, limiter, metering, visualization;
        // exclude only the following diagnostic accumulation/publication itself.
        if supportsFinalLimiter, let generation = diagnosticGeneration {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - diagnosticCallbackStarted) / 1_000
            pendingDiagnosticInterval.append(start: start, end: start + Double(frames) * step,
                frames: frames, samples: samples, squareSum: Double(sumSquares), peak: peak,
                truePeak: diagnosticTruePeak, eqGain: appliedEQ?.lowerBound,
                maxEQGain: appliedEQ?.upperBound, callbackMicroseconds: elapsed,
                deadlineMicroseconds: Double(frames) / sampleRate * 1_000_000, minimumLimiterGain: minimumLimiterGain)
            if shared.withLockIfAvailable({ state in
                if state.diagnosticEnabled, state.diagnosticGeneration == generation {
                    state.diagnosticInterval.merge(pendingDiagnosticInterval)
                }
                return true
            }) == true { pendingDiagnosticInterval = DiagnosticTapInterval() }
        }
    }

    private func emergencyPCM(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, frames: Int) -> PCM? {
        guard frames > 0, let first = buffers.first,
              let left = first.mData?.assumingMemoryBound(to: Float.self) else { return nil }
        let stride = Int(first.mNumberChannels)
        guard (1...2).contains(stride),
              Int(first.mDataByteSize) / MemoryLayout<Float>.stride / stride >= frames else { return nil }
        if buffers.count == 1 {
            return (left, stride, stride == 2 ? left + 1 : nil, stride)
        }
        guard buffers.count == 2, stride == 1, buffers[1].mNumberChannels == 1,
              Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.stride >= frames,
              let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else { return nil }
        return (left, 1, right, 1)
    }

    /// The enhancement is written directly into the same PCM AVFoundation plays. Full stereo
    /// geometry must be available before touching either channel. Tests use this same entry.
    @discardableResult
    func processEnhancement(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, frames: Int) -> Bool {
        guard let enhancementControl else { return false }
        if let configuration = enhancementControl.mailbox.withLockIfAvailable({ $0 }) { enhancementConfiguration = configuration }
        guard enhancementConfiguration.settings.isEnabled || enhancement?.telemetry.active == true
            || enhancementConfiguration.spatial.headphones || enhancementConfiguration.spatial.cancellation != nil
            || enhancement?.telemetry.spatialProcessingActive == true || reportedEnhancementActive else { return false }
        guard let channels = enhancement?.channels, (1...16_384).contains(frames), let primary = buffers.first,
              let left = primary.mData?.assumingMemoryBound(to: Float.self) else { return reportUnsupportedEnhancement() }
        let stride = Int(primary.mNumberChannels)
        let interleaved = stride == 2 && buffers.count == 1 && channels == 2
        let planar = stride == 1 && (buffers.count == channels)
        let right: UnsafeMutablePointer<Float>?
        if interleaved {
            right = left + 1
        } else if planar && channels == 2,
                  buffers[1].mNumberChannels == 1 && Int(buffers[1].mDataByteSize) / MemoryLayout<Float>.stride >= frames {
            right = buffers[1].mData?.assumingMemoryBound(to: Float.self)
        } else {
            right = nil
        }
        guard (interleaved || planar), stride > 0, (channels == 1 || right != nil),
              Int(primary.mDataByteSize) / MemoryLayout<Float>.stride / stride >= frames else {
            return reportUnsupportedEnhancement()
        }
        let started = DispatchTime.now().uptimeNanoseconds
        let budgetCeiling = enhancementTiming.reducedUntil > started ? enhancementTiming.reducedTo : .maximum
        enhancement?.process(left: left, stride: stride, right: right, rightStride: interleaved ? 2 : 1, frames: frames,
                             configuration: enhancementConfiguration, budgetCeiling: budgetCeiling)
        let end = DispatchTime.now().uptimeNanoseconds
        if let report = enhancement?.telemetry {
            let timingMode = report.active ? report.mode : report.spatialProcessingActive == true ? .high : .original
            enhancementTiming.record(nanoseconds: end - started, frames: frames, rate: sampleRate, now: end, mode: timingMode)
            if enhancementReport.withLockIfAvailable({ $0 = (report, enhancementTiming); return true }) == true {
                reportedEnhancementActive = report.active
            }
            return report.active || report.spatialProcessingActive == true
        }
        return false
    }

    private func reportUnsupportedEnhancement() -> Bool {
        let unsupported = AudioEnhancementTelemetry(limit: .unsupportedPCM, sampleRate: enhancementFormat.sampleRate,
                                                    channels: enhancementFormat.channels, isInterleaved: enhancementFormat.isInterleaved)
        if enhancementReport.withLockIfAvailable({ $0 = (unsupported, enhancementTiming); return true }) == true {
            reportedEnhancementActive = false
        }
        return false
    }

    private func applyPreparedSound(_ prepared: PreparedSound) {
        let smooth = appliedSoundSerial != -1
        appliedSoundSerial = prepared.serial
        for channel in soundProcessors.indices {
            soundProcessors[channel].configure(design: prepared.design, sampleRate: sampleRate, smooth: smooth)
        }
        eqHeadroom.configure(prepared.design)
        soundProtectionRequested = prepared.protects
    }

    /// Installs precomputed coefficients without scheduling work or allocating on the tap.
    private typealias PCM = (left: UnsafeMutablePointer<Float>, stride: Int, right: UnsafeMutablePointer<Float>?, rightStride: Int)

    private func applyEqualizer(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, frames: Int,
                                pcm: PCM?, recordRange: Bool) -> ClosedRange<Float>? {
        if let prepared = Self.equalizerPreparation.withLockIfAvailable({ $0.prepared[sampleRate] }),
           let prepared, prepared.serial > appliedSoundSerial { applyPreparedSound(prepared) }
        // Keep the guard only through the crossfade when switching back to bypass.
        protectsSound = soundProtectionRequested || abs(eqHeadroom.gain - 1) > 0.00001
            || soundProcessors.contains { $0.isTransitioning }
        guard protectsSound else { return recordRange && pcm != nil ? 1...1 : nil }
        if let pcm, soundProcessors.count == (pcm.right == nil ? 1 : 2) {
            var minimum = Float.infinity
            var maximum = -Float.infinity
            for i in 0..<frames {
                let l = i * pcm.stride, r = i * pcm.rightStride
                let a = pcm.left[l], b = pcm.right?[r] ?? a
                let x = soundProcessors[0].run(a)
                let y = pcm.right == nil ? x : soundProcessors[1].run(b)
                let recovered = eqHeadroom.run(dryL: a, dryR: b, eqL: x, eqR: y)
                pcm.left[l] = recovered[0]; pcm.right?[r] = recovered[1]
                if recordRange {
                    minimum = min(minimum, eqHeadroom.appliedGain)
                    maximum = max(maximum, eqHeadroom.appliedGain)
                }
            }
            return recordRange && minimum <= maximum ? minimum...maximum : nil
        }
        // Multichannel/unsupported layout retains the fixed safe preamp.
        for (c, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = Int(buffer.mNumberChannels)
            guard stride > 0 else { continue }
            let safeFrames = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride / stride)
            for ch in 0..<stride {
                let channel = buffers.count > 1 ? c : ch
                guard channel < soundProcessors.count else { continue }
                for i in 0..<safeFrames {
                    let index = i * stride + ch
                    data[index] = soundProcessors[channel].run(data[index])
                }
            }
        }
        return nil
    }

    private func updateFilters(highPass: Float, lowPass: Float) {
        let wantsHighPass = highPass > Automation.highPassOff
        if wantsHighPass, !highPassOn {
            // From a standstill; a few hertz above off this settles in well under a beat.
            for c in highPassStages.indices { highPassStages[c] = HighPassStages() }
            lastHighPass = 0
        }
        highPassOn = wantsHighPass
        if wantsHighPass, highPass != lastHighPass {
            let coefficients = Biquad.Coefficients.highPass(highPass, sampleRate: sampleRate)
            for c in highPassStages.indices {
                highPassStages[c].first.coefficients = coefficients
                highPassStages[c].second.coefficients = coefficients
            }
            lastHighPass = highPass
        }
        let wantsLowPass = lowPass < Automation.lowPassOff
        if wantsLowPass, !lowPassOn {
            for c in lowPassStage.indices { lowPassStage[c] = Biquad(primed: true) }
            lastLowPass = 0
        }
        lowPassOn = wantsLowPass
        if wantsLowPass, lowPass != lastLowPass {
            let coefficients = Biquad.Coefficients.lowPass(lowPass, sampleRate: sampleRate)
            for c in lowPassStage.indices { lowPassStage[c].coefficients = coefficients }
            lastLowPass = lowPass
        }
    }
}

nonisolated(unsafe) private var dspKey: UInt8 = 0

/// One second-order filter section (Butterworth, from the Audio EQ Cookbook), direct form I,
/// which stays quiet while its cutoff moves.
nonisolated struct Biquad {
    struct Coefficients: Sendable {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

        static func highPass(_ frequency: Float, sampleRate: Double) -> Coefficients {
            let (cosw, alpha) = Self.terms(frequency, sampleRate)
            let a0 = 1 + alpha
            return Coefficients(b0: (1 + cosw) / 2 / a0, b1: -(1 + cosw) / a0, b2: (1 + cosw) / 2 / a0,
                                a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
        }

        static func lowPass(_ frequency: Float, sampleRate: Double) -> Coefficients {
            let (cosw, alpha) = Self.terms(frequency, sampleRate)
            let a0 = 1 + alpha
            return Coefficients(b0: (1 - cosw) / 2 / a0, b1: (1 - cosw) / a0, b2: (1 - cosw) / 2 / a0,
                                a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
        }

        private static func terms(_ frequency: Float, _ sampleRate: Double) -> (Float, Float) {
            let nyquist = Float(sampleRate / 2)
            let f = min(max(frequency, 5), nyquist * 0.95)
            let w = 2 * Float.pi * f / Float(sampleRate)
            return (cos(w), sin(w) / (2 * Float(0.7071)))
        }
    }

    var coefficients = Coefficients()
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
    /// A low-pass switched on mid-song starts as if it had always been passing the signal,
    /// rather than ramping up from zero.
    private var primed = false

    init(coefficients: Coefficients = .init(), primed: Bool = false) {
        self.coefficients = coefficients
        self.primed = primed
    }

    mutating func reset() {
        x1 = 0; x2 = 0; y1 = 0; y2 = 0
    }

    mutating func run(_ x: Float) -> Float {
        if primed {
            primed = false
            x1 = x; x2 = x; y1 = x; y2 = x
        }
        let c = coefficients
        let y = c.b0 * x + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }
}

 
/// Fixed digital-signal emergency guard, not a calibrated hearing-protection device.
/// Does not normalize ordinary music or infer headphone SPL. No lookahead buffer,
/// allocation, locks or adjustable parameters. Stereo channels share attenuation.
struct EmergencySignalGuard {
    private let rate: Double
    private let windowFrames: Int
    private var previousL: Float = 0
    private var previousR: Float = 0
    private var count = 0
    private var energyL: Float = 0
    private var energyR: Float = 0
    private var deltaL: Float = 0
    private var deltaR: Float = 0
    private var clippedL = 0
    private var clippedR = 0
    private var consecutive = 0
    private var hold = 0
    private var gain: Float = 1
    private(set) var events: UInt64 = 0
    var isAttenuating: Bool { hold > 0 || gain < 1 }

    init(rate: Double) {
        self.rate = rate.isFinite && (8_000...384_000).contains(rate) ? rate : 44_100
        windowFrames = max(1, Int(self.rate * 0.010))
    }

    private mutating func trip() {
        if gain > 0 { events &+= 1 }
        gain = 0
        hold = Int(rate * 0.35)
    }

    /// PCM outside this very generous range or NaN/Inf is exceptional. Reject the
    /// entire affected callback before any filters can propagate the invalid values.
    mutating func sanitize(left: UnsafeMutablePointer<Float>, stride: Int,
                           right: UnsafeMutablePointer<Float>?, rightStride: Int, frames: Int) {
        var bad = false
        for i in 0..<frames {
            let a = left[i * stride], b = right?[i * rightStride] ?? a
            if !a.isFinite || !b.isFinite || abs(a) >= 1.8 || abs(b) >= 1.8 { bad = true; break }
        }
        guard bad else { return }
        trip()
        for i in 0..<frames {
            left[i * stride] = 0
            right?[i * rightStride] = 0
        }
    }

    mutating func process(left: UnsafeMutablePointer<Float>, stride: Int,
                          right: UnsafeMutablePointer<Float>?, rightStride: Int, frames: Int) {
        guard frames > 0 else { return }
        sanitize(left: left, stride: stride, right: right, rightStride: rightStride, frames: frames)
        let recoveryStep = Float(1 / (rate * 0.3))
        var offset = 0
        while offset < frames {
            let length = min(windowFrames - count, frames - offset)
            for i in offset..<(offset + length) {
                let a = left[i * stride], b = right?[i * rightStride] ?? a
                let da = a - previousL, db = b - previousR
                previousL = a; previousR = b
                energyL += a * a; energyR += b * b
                deltaL += da * da; deltaR += db * db
                if abs(a) >= 0.97 { clippedL += 1 }
                if abs(b) >= 0.97 { clippedR += 1 }
            }
            count += length
            if count == windowFrames {
                let n = Float(count)
                // Very high RMS AND rapid oscillation, or severe clipping with
                // broadband/rapidly changing energy. Ordinary bass peaks alone
                // do not qualify. Require consecutive windows to reject transients.
                func severe(_ energy: Float, _ delta: Float, _ clipped: Int) -> Bool {
                    let meanSquare = energy / n
                    let variation = delta / max(energy, 0.000001)
                    return (meanSquare >= 0.36 && variation >= 1.25)
                        || (meanSquare >= 0.49 && variation >= 0.65 && Float(clipped) / n >= 0.20)
                }
                if severe(energyL, deltaL, clippedL) || severe(energyR, deltaR, clippedR) {
                    consecutive = min(3, consecutive + 1)
                    if consecutive >= 3 { trip() }
                } else {
                    consecutive = 0
                }
                count = 0; energyL = 0; energyR = 0; deltaL = 0; deltaR = 0
                clippedL = 0; clippedR = 0
            }
            // Inspect this window before writing it out. A detected emergency
            // immediately suppresses the current window and holds across callbacks.
            if gain < 1 || hold > 0 {
                for i in offset..<(offset + length) {
                    if hold > 0 { hold -= 1 }
                    else { gain = min(1, gain + recoveryStep) }
                    left[i * stride] *= gain
                    if let right { right[i * rightStride] *= gain }
                }
            }
            offset += length
        }
    }
}
