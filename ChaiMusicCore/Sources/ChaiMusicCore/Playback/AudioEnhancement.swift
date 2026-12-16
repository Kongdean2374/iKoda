import Foundation
import os

public enum AudioEnhancementMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case original, light, balanced, high, maximum

    public var id: Self { self }

    var rank: Int {
        switch self {
        case .original: 0
        case .light: 1
        case .balanced: 2
        case .high: 3
        case .maximum: 4
        }
    }

    var analysisHz: Double {
        switch self {
        case .original: 0
        case .light: 12
        case .balanced: 20
        case .high: 28
        case .maximum: 40
        }
    }
}

public enum AudioEnhancementStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, punchy, smooth
    public var id: Self { self }
}

public struct AudioEnhancementSettings: Codable, Equatable, Sendable {
    public internal(set) var mode: AudioEnhancementMode = .original
    public private(set) var style: AudioEnhancementStyle = .automatic
    var amount: Float = 0.86
    var detail: Float = 0.58
    var dynamics: Float = 0.77
    var bass: Float = 0.76
    var transient: Float = 0.62
    /// Zero is native stereo. Positive and negative settings stay near the source width.
    var width: Float = 0.04

    public init() {}

    public var isEnabled: Bool { mode != .original && amount > 0 }
    public mutating func setEnabled(_ enabled: Bool) { mode = enabled ? .maximum : .original }

    public mutating func selectStyle(_ selected: AudioEnhancementStyle) {
        let currentMode = mode
        self = Self()
        mode = currentMode
        style = selected
        switch selected {
        case .automatic: break
        case .punchy:
            amount = 0.94
            detail = 0.73
            dynamics = 0.88
            bass = 0.94
            transient = 0.85
            width = 0.05
        case .smooth:
            amount = 0.85
            detail = 0.32
            dynamics = 0.60
            bass = 0.72
            transient = 0.52
            width = 0.025
        }
    }

    private enum CodingKeys: String, CodingKey { case mode, style, amount }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let savedMode = try values.decodeIfPresent(AudioEnhancementMode.self, forKey: .mode) ?? .original
        let savedAmount = try values.decodeIfPresent(Float.self, forKey: .amount) ?? 1
        let savedStyle = try values.decodeIfPresent(AudioEnhancementStyle.self, forKey: .style) ?? .automatic
        self.init()
        selectStyle(savedStyle)
        // Upgrade enabled legacy modes, including old device profiles. An
        // original-mode or zero-strength profile keeps the DSP disabled.
        setEnabled(savedMode != .original && savedAmount.isFinite && savedAmount > 0)
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(isEnabled ? AudioEnhancementMode.maximum : .original, forKey: .mode)
        try values.encode(style, forKey: .style)
    }

    public var normalized: Self {
        var value = self
        func unit(_ value: Float) -> Float { value.isFinite ? max(0, min(1, value)) : 0 }
        value.amount = unit(amount)
        value.detail = unit(detail)
        value.dynamics = unit(dynamics)
        value.bass = unit(bass)
        value.transient = unit(transient)
        value.width = width.isFinite ? max(-0.2, min(0.2, width)) : 0
        return value
    }
}

public enum AudioEnhancementLimit: String, Codable, Equatable, Sendable {
    case thermal, memoryPressure, buffering, externalOutput, callbackBudget
    case tapUnavailable, unsupportedPCM, noAudio, prepared
}

struct AudioEnhancementResources {
    var externalOutput = false
    var memoryPressure = false
    var thermalState: ProcessInfo.ThermalState = .nominal
    var buffering = false

    var budget: (mode: AudioEnhancementMode, reason: AudioEnhancementLimit?) {
        if externalOutput { return (.original, .externalOutput) }
        if memoryPressure { return (.original, .memoryPressure) }
        switch thermalState {
        case .critical: return (.original, .thermal)
        case .serious: return (.light, .thermal)
        default: break
        }
        if buffering { return (.light, .buffering) }
        return (.maximum, nil)
    }
}

/// One control mailbox per Player. Render state and telemetry belong to each actual Tap.
struct AudioEnhancementConfiguration: Sendable {
    var settings = AudioEnhancementSettings()
    var comparisonDry = false
    var ceiling: AudioEnhancementMode = .maximum
    var reason: AudioEnhancementLimit?
    var legacyBassDB: Float = 0
    var builtInSpeakerVolume: Float?
    var resetRevision: UInt64 = 0
    var spatial = SpatialRenderPolicy()

    var mode: AudioEnhancementMode {
        guard settings.isEnabled else { return .original }
        return settings.mode.rank <= ceiling.rank ? settings.mode : ceiling
    }
}

final class AudioEnhancementControl: Sendable {
    let mailbox = OSAllocatedUnfairLock(initialState: AudioEnhancementConfiguration())
}

struct AudioEnhancementSource: Sendable {
    var compressedLowRate = false
    var compressed = false

    init(metadata: AudioStreamMetadata? = nil, decodedChannels: Int? = nil) {
        guard let metadata, let codec = metadata.codec else { return }
        guard codec.contains("AAC") else { return }
        compressed = true
        if let bitrate = metadata.bitrate, let channels = metadata.channels ?? decodedChannels, (1...2).contains(channels) {
            compressedLowRate = bitrate > 0 && bitrate / channels <= 72_000
        }
    }
}

public enum HarmonicProcessingStatus: String, Codable, Equatable, Sendable {
    case bypass, mode, disabled, sampleRate, waiting, quiet, phase, insufficientSeed
    case sufficientHighBand, buildingConfidence, active
}

public struct AudioBandEnergyDelta: Codable, Equatable, Sendable {
    public var bass: Float?
    public var body: Float?
    public var mid: Float?
    public var lowerTreble: Float?
    public var upperTreble: Float?
}

public struct AudioEnhancementTelemetry: Codable, Equatable, Sendable {
    public internal(set) var mode: AudioEnhancementMode = .original
    public internal(set) var limit: AudioEnhancementLimit?
    public internal(set) var sampleRate: Double?
    public internal(set) var channels: Int?
    public internal(set) var isInterleaved: Bool?
    public internal(set) var frames: Int?
    public internal(set) var active = false
    public internal(set) var bandwidthHz: Double?
    public internal(set) var enhancedBandwidthHz: Double?
    public internal(set) var sourceHighBandShare: Float?
    public internal(set) var enhancedHighBandShare: Float?
    public internal(set) var spectralRepairWeight: Float?
    public internal(set) var spectralWindowFrames: Int?
    public internal(set) var spectralAnalysisMicroseconds: Double?
    public internal(set) var harmonicOversampling: Int?
    public internal(set) var harmonicStatus: HarmonicProcessingStatus?
    public internal(set) var spectralBandDelta: AudioBandEnergyDelta?
    public internal(set) var spectralSeedShare: Float?
    public internal(set) var sourceMomentaryLUFS: Float?
    public internal(set) var outputMomentaryLUFS: Float?
    public internal(set) var estimatedTruePeak: Float?
    public internal(set) var algorithmicLatencyFrames: Int?
    public internal(set) var finalTapRMS: Float?
    public internal(set) var finalTapSamplePeak: Float?
    public internal(set) var finalTapStartSeconds: Double?
    public internal(set) var finalTapFrames: Int?
    public internal(set) var eqRecoverySmoothedGain: Float?
    public internal(set) var finalTapAutomationGain: Float?
    public internal(set) var finalTapLimiterGain: Float?
    public internal(set) var neuralMetrics: NeuralInferenceMetrics?
    public internal(set) var neuralInferenceCount: UInt64?
    public internal(set) var neuralEstimatedMaxCorrectionDB: Float?
    public internal(set) var neuralBackendName: String?
    public internal(set) var neuralBackendFailures: UInt64?
    public internal(set) var spatialRenderedFrames: UInt64?
    public internal(set) var spatialTrackingActive: Bool?
    public internal(set) var virtualBassFrames: UInt64?
    public internal(set) var virtualBassPeak: Float?
    public internal(set) var crossTalkFrames: UInt64?
    public internal(set) var builtInSpeakerSpaceActive: Bool?
    public internal(set) var builtInSpeakerSpaceFrames: UInt64?
    public internal(set) var builtInSpeakerBassGain: Float?
    public internal(set) var waveformRepairStrength: Float?
    public internal(set) var waveformRepairModelVersion: String?
    public internal(set) var spatialProcessingActive: Bool?
    public internal(set) var waveformRepairFrames: UInt64?
    public internal(set) var waveformRepairPeak: Float?
    public internal(set) var adaptiveBandCount: Int?
    public internal(set) var spectralResynthesisActive: Bool?
    public internal(set) var emergencyEvents: UInt64?
    public internal(set) var emergencyAttenuating: Bool?
    public internal(set) var confidence: Float = 0
    public internal(set) var correlation: Float?
    public internal(set) var sourceRMS: Float?
    public internal(set) var outputRMS: Float?
    public internal(set) var samplePeak: Float?
    public internal(set) var limiterGain: Float?
    public internal(set) var comparisonGain: Float?
    public internal(set) var detailApplied = false
    public internal(set) var dynamicsApplied = false
    public internal(set) var bassApplied = false
    public internal(set) var transientApplied = false
    public internal(set) var widthApplied = false
    public internal(set) var analysisUpdates: UInt64 = 0
    public internal(set) var analysisFrames: UInt64 = 0
    public internal(set) var analysisMicroseconds: Double?
    public internal(set) var measuredBlocks: UInt64 = 0
    public internal(set) var maximumModeFrames: UInt64 = 0
    public internal(set) var overloads: UInt64 = 0
    public internal(set) var averageMicroseconds: Double?
    public internal(set) var p95Microseconds: Double?
    public internal(set) var p99Microseconds: Double?
    public internal(set) var maxMicroseconds: Double?

    public var measuredAnalysisHz: Double? {
        guard let sampleRate, sampleRate > 0, analysisFrames > 0 else { return nil }
        return Double(analysisUpdates) * sampleRate / Double(analysisFrames)
    }
}

/// Fixed-size timing histogram. Percentiles are upper bounds of logarithmic buckets,
/// with the measured maximum as the bound for the last (open) bucket.
struct AudioEnhancementTiming: Sendable {
    private var histogram = SIMD16<UInt64>(repeating: 0)
    private(set) var count: UInt64 = 0
    private var sum = 0.0
    private var max = 0.0
    private var maximumModeFrames: UInt64 = 0
    private(set) var overloads: UInt64 = 0
    private var consecutive = 0
    private(set) var reducedUntil: UInt64 = 0
    private(set) var reducedTo: AudioEnhancementMode = .light

    mutating func record(nanoseconds: UInt64, frames: Int, rate: Double, now: UInt64, mode: AudioEnhancementMode = .maximum) {
        let microseconds = Swift.max(1.0, Double(nanoseconds) / 1_000)
        let whole = UInt64(microseconds)
        let bin = Swift.min(15, 63 - whole.leadingZeroBitCount)
        histogram[bin] &+= 1
        count &+= 1
        if mode == .maximum { maximumModeFrames &+= UInt64(frames) }
        sum += microseconds
        max = Swift.max(max, microseconds)
        let blockTime = Double(frames) / rate * 1_000_000_000
        if Double(nanoseconds) > blockTime * 0.25 { overloads &+= 1 }
        // Log early headroom misses. Lower processing only for sustained
        // pressure that also leaves too little time for the rest of the tap.
        guard Double(nanoseconds) > blockTime * 0.5, mode != .original else {
            consecutive = 0
            return
        }
        consecutive += 1
        guard consecutive >= 3 else { return }
        reducedTo = switch mode {
        case .maximum: .high
        case .high, .balanced: .light
        case .light, .original: .original
        }
        reducedUntil = now &+ 15_000_000_000
        consecutive = 0
    }

    func summarize(_ telemetry: inout AudioEnhancementTelemetry) {
        guard count > 0 else { return }
        func percentile(_ fraction: Double) -> Double {
            let rank = UInt64((Double(count) * fraction).rounded(.up))
            var accumulated: UInt64 = 0
            for i in 0..<16 {
                accumulated &+= histogram[i]
                if accumulated >= rank { return i == 15 ? max : Swift.min(max, Double(1 << (i + 1))) }
            }
            return max
        }
        telemetry.measuredBlocks = count
        telemetry.maximumModeFrames = maximumModeFrames
        telemetry.overloads = overloads
        telemetry.averageMicroseconds = sum / Double(count)
        telemetry.maxMicroseconds = max
        telemetry.p95Microseconds = percentile(0.95)
        telemetry.p99Microseconds = percentile(0.99)
    }
}

/// In-place stereo/mono DSP shared by the audio tap and objective tests. All filters,
/// time constants and storage have fixed size. There is no block or lookahead latency.
struct AudioEnhancementProcessor {
    private struct Channel {
        var low, mid, presence, highCut, side: Biquad
        var detailInputLow, detailInputHigh, detailOutputLow, detailOutputHigh: Biquad
        var precisionInput, precisionOutput: Biquad
        var harmonic2x, harmonic4x: OversampledHarmonic
        var lastHarmonicFactor = 0

        init(rate: Double) {
            func lowPass(_ hz: Float) -> Biquad { Biquad(coefficients: .lowPass(hz, sampleRate: rate)) }
            func highPass(_ hz: Float) -> Biquad { Biquad(coefficients: .highPass(hz, sampleRate: rate)) }
            low = lowPass(140); mid = lowPass(720); presence = lowPass(4_100); highCut = highPass(10_800); side = highPass(160)
            detailInputLow = lowPass(4_500); detailInputHigh = highPass(2_000)
            detailOutputLow = lowPass(12_900); detailOutputHigh = highPass(5_700)
            precisionInput = lowPass(4_500); precisionOutput = lowPass(12_900)
            harmonic2x = OversampledHarmonic(rate: rate, factor: 2)
            harmonic4x = OversampledHarmonic(rate: rate, factor: 4)
        }

        mutating func reset() {
            low.reset(); mid.reset(); presence.reset(); highCut.reset(); side.reset()
            detailInputLow.reset(); detailInputHigh.reset(); detailOutputLow.reset(); detailOutputHigh.reset()
            resetHarmonic()
        }

        mutating func bands(_ sample: Float) -> SIMD4<Float> {
            let bass = low.run(sample), lowMid = mid.run(sample), upper = presence.run(sample)
            return SIMD4(bass, lowMid - bass, upper - lowMid, highCut.run(sample))
        }

        mutating func resetHarmonic() {
            detailInputLow.reset(); detailInputHigh.reset()
            detailOutputLow.reset(); detailOutputHigh.reset()
            precisionInput.reset(); precisionOutput.reset()
            harmonic2x.reset(); harmonic4x.reset()
            lastHarmonicFactor = 0
        }

        mutating func harmonic(_ sample: Float, factor: Int, cubicMix: Float) -> Float {
            if factor != lastHarmonicFactor {
                resetHarmonic()
                lastHarmonicFactor = factor
            }
            var seed = detailInputLow.run(detailInputHigh.run(sample))
            if factor == 4 { seed = precisionInput.run(seed) }
            let nonlinear: Float
            switch factor {
            case 4: nonlinear = harmonic4x.run(seed, cubicMix: cubicMix)
            case 2: nonlinear = harmonic2x.run(seed, cubicMix: 0)
            default: nonlinear = seed * seed
            }
            let residual = detailOutputLow.run(detailOutputHigh.run(nonlinear))
            return factor == 4 ? precisionOutput.run(residual) : residual
        }
    }

    private struct Statistics {
        var frames = 0
        var source: Float = 0
        var candidate: Float = 0
        var output: Float = 0
        var right: Float = 0
        var cross: Float = 0
        var bands = SIMD4<Float>(repeating: 0)
        var peak: Float = 0
        var minGain: Float = 1
    }

    let rate: Double
    let channels: Int
    let source: AudioEnhancementSource
    private var left, right: Channel
    private var refinement: AdaptiveBandRefinement
    private var refining = false
    private var detailedBands: AdaptiveSixteenBands
    private var perceptual: PerceptualAudioStage
    private var binaural: ModeledBinauralStage
    private var virtualBass: VirtualBassStage
    private var crossTalk: CalibratedCrossTalkStage
    private var speakerSpace: SpeakerSpaceStage
    private var speakerBass: SpeakerBassContour
    private var speakerBassTarget: Float = 0
    private var waveformRepair: AACWaveformRepair
    private var repairTonalConcentration: Float?
    private let spectralReconstruction: CausalSpectralReconstruction?
    private var v2Active = false
    private var sourceLoudness: MomentaryKWeighting
    private var candidateLoudness: MomentaryKWeighting
    private var outputLoudness: MomentaryKWeighting
    private let spectrum: EnhancementSpectrumAnalyzer?
    private var spectrumActive = false
    private var spectralGuide: Float = 0
    private var evidenceStatus: HarmonicProcessingStatus = .waiting
    private var spectralCubicTarget: Float = 0
    private var spectralCubicMix: Float = 0
    private var stats = Statistics()
    private var wet: Float = 0
    private var match: Float = 1
    private var desiredMatch: Float = 1
    private var limiter: Float = 1
    private var fast: Float = 0
    private var slow: Float = 0
    private var bassGain: Float = 0
    private var bodyGain: Float = 0
    private var presenceGain: Float = 0
    private var detailGain: Float = 0
    private var desiredBass: Float = 0
    private var desiredBody: Float = 0
    private var desiredPresence: Float = 0
    private var desiredDetail: Float = 0
    private var widthGain: Float = 0
    private var smoothedCorrelation: Float = 0
    private var hasCorrelation = false
    private var bassFast: Float = 0
    private var bassSlow: Float = 0
    private var presenceFast: Float = 0
    private var presenceSlow: Float = 0
    private var lastMode: AudioEnhancementMode = .original
    private var lastSettings = AudioEnhancementSettings()
    private var lastReset: UInt64 = 0
    private var analysisElapsed = 0.0
    private let wetCoefficient, dynamicsCoefficient, fastCoefficient, slowCoefficient, limiterRelease: Float
    private(set) var telemetry: AudioEnhancementTelemetry

    init?(rate: Double, channels: Int, isInterleaved: Bool, source: AudioEnhancementSource = .init(),
          neuralBackend: NeuralInferenceBackend? = nil) {
        guard rate.isFinite, (16_000...192_000).contains(rate), (1...2).contains(channels) else { return nil }
        self.rate = rate
        self.channels = channels
        self.source = source
        left = Channel(rate: rate)
        right = Channel(rate: rate)
        refinement = AdaptiveBandRefinement(rate: rate, stereo: channels == 2)
        detailedBands = AdaptiveSixteenBands(rate: rate, stereo: channels == 2)
        perceptual = PerceptualAudioStage(rate: rate, stereo: channels == 2)
        binaural = ModeledBinauralStage(rate: rate)
        virtualBass = VirtualBassStage(rate: rate)
        crossTalk = CalibratedCrossTalkStage(rate: rate)
        speakerSpace = SpeakerSpaceStage(rate: rate)
        speakerBass = SpeakerBassContour(rate: rate)
        waveformRepair = AACWaveformRepair(rate: rate, stereo: channels == 2)
        spectralReconstruction = CausalSpectralReconstruction(rate: rate, stereo: channels == 2, neuralBackend: neuralBackend)
        sourceLoudness = MomentaryKWeighting(rate: rate, stereo: channels == 2)
        candidateLoudness = MomentaryKWeighting(rate: rate, stereo: channels == 2)
        outputLoudness = MomentaryKWeighting(rate: rate, stereo: channels == 2)
        spectrum = EnhancementSpectrumAnalyzer(rate: rate, stereo: channels == 2)
        func coefficient(_ time: Double) -> Float { Float(1 - exp(-1 / (rate * time))) }
        wetCoefficient = coefficient(0.008)
        dynamicsCoefficient = coefficient(0.045)
        fastCoefficient = coefficient(0.004)
        slowCoefficient = coefficient(0.055)
        limiterRelease = coefficient(0.07)
        telemetry = .init(limit: .prepared, sampleRate: rate, channels: channels, isInterleaved: isInterleaved)
    }

    mutating func process(left first: UnsafeMutablePointer<Float>, stride: Int,
                          right second: UnsafeMutablePointer<Float>?, rightStride: Int, frames: Int,
                          configuration: AudioEnhancementConfiguration, budgetCeiling: AudioEnhancementMode = .maximum) {
        guard frames > 0 else { return }
        if configuration.resetRevision != lastReset { reset(revision: configuration.resetRevision) }
        let requested = configuration.mode
        let mode = requested.rank > budgetCeiling.rank ? budgetCeiling : requested
        let targetWet = configuration.comparisonDry || mode == .original ? 0 : configuration.settings.amount
        telemetry.limit = mode != requested ? .callbackBudget : configuration.reason
        telemetry.mode = mode
        telemetry.frames = frames
        // Space is orthogonal to the enhancer and uses the same pre-EQ PCM.
        // Recovery/budget policy still protects both, including audio-only space.
        let spatialAllowed = channels == 2 && !configuration.comparisonDry
            && min(budgetCeiling.rank, configuration.ceiling.rank) >= AudioEnhancementMode.high.rank
        let spatialPolicy = spatialAllowed ? configuration.spatial : SpatialRenderPolicy()
        defer {
            processSpace(first, stride: stride, second, rightStride: rightStride, frames: frames, policy: spatialPolicy)
        }
        if targetWet == 0 && wet == 0 {
            telemetry.active = false
            telemetry.builtInSpeakerBassGain = nil
            telemetry.harmonicOversampling = nil
            telemetry.harmonicStatus = .bypass
            telemetry.detailApplied = false
            telemetry.confidence = 0
            if spectrumActive { clearSpectrum() }
            if v2Active { resetV2() }
            return
        }
        if mode != .original { lastMode = mode; lastSettings = configuration.settings }
        if wet == 0 && targetWet > 0 {
            // Start the audible contour in this block while the first measured
            // analysis window gathers evidence. Harmonic synthesis still waits for evidence.
            desiredBass = 0.42
            desiredPresence = 0.035
        }
        let workingMode = lastMode
        let settings = lastSettings
        let dynamic = workingMode.rank >= 2 && settings.dynamics > 0
        let transients = workingMode.rank >= 2 && settings.transient > 0
        let detailBlock: HarmonicProcessingStatus?
        if workingMode.rank < 3 { detailBlock = .mode }
        else if settings.detail <= 0 { detailBlock = .disabled }
        else if rate < 44_100 { detailBlock = .sampleRate }
        else { detailBlock = nil }
        let canDetail = detailBlock == nil
        let canWiden = channels == 2 && settings.width != 0 && workingMode.rank >= 2
        let precision = workingMode == .maximum
        let advanced = workingMode.rank >= 3
        let oversampling = precision ? 4 : advanced ? 2 : 1
        if !advanced && spectrumActive { clearSpectrum() }
        let refine = advanced && (settings.dynamics > 0 || settings.bass > 0)
        if refining != refine { refinement.reset(); refining = refine }
        let v2 = precision && rate >= 44_100 && settings.dynamics > 0
        if v2Active != v2 { resetV2(); v2Active = v2 }
        var usedOversampling: Int? = nil
        let analysisInterval = max(1, Int(rate / max(1, workingMode.analysisHz)))
        let bassCeiling = max(0, 6 - configuration.legacyBassDB)
        let baseBass = (pow(Float(10), bassCeiling / 20) - 1) * settings.bass
        let speakerVolume = configuration.builtInSpeakerVolume
        let addsSpeakerBass = speakerVolume != nil && advanced
        let adaptWaveform = source.compressedLowRate && v2
        var waveformStrength = adaptWaveform ? AACRepairDetailPolicy.strength(
            configured: settings.detail, highBandShare: telemetry.sourceHighBandShare,
            tonalConcentration: repairTonalConcentration) : 0
        let attackReserve = v2 && transients
        let lowRateAAC = source.compressedLowRate
        let width = canWiden && settings.width > 0 ? settings.width * max(0, smoothedCorrelation + 0.15) / 1.15
            : canWiden ? settings.width : 0

        for frame in 0..<frames {
            let li = frame * stride, ri = frame * rightStride
            let a = abs(first[li]) <= 8 ? first[li] : 0
            let b = second.map { abs($0[ri]) <= 8 ? $0[ri] : 0 } ?? a
            let level = max(abs(a), abs(b))
            wet += (targetWet - wet) * wetCoefficient
            if targetWet == 0, wet < 0.000_01 { wet = 0 }
            if wet == 0 { continue }
            fast += (level - fast) * fastCoefficient
            slow += (level - slow) * slowCoefficient
            let onset = transients && slow > 0.004
                ? max(0, min(0.06, (fast - slow * 1.45) * 0.6)) * settings.transient * max(0, 1 - level) : 0
            // Higher modes make better use of the existing shared 6 dB bass budget.
            // Do not stack another bass shelf or raise the entire signal.
            let bassTarget = advanced && desiredBass > 0 ? min(1, desiredBass * 1.45 + 0.10) : desiredBass
            let bodyTarget = advanced ? max(-0.29, desiredBody * 1.8) : desiredBody
            let presenceTarget = advanced ? max(-0.17, min(0.25, desiredPresence * 1.85)) : desiredPresence
            let speakerBudget = addsSpeakerBass ? speakerBassTarget : 0
            let shelfBudget = max(0, baseBass - speakerBudget)
            let sustain = attackReserve ? BassAttackBudget.sustained(bassTarget, transient: settings.transient) : bassTarget
            bassGain += (sustain * shelfBudget - bassGain) * dynamicsCoefficient
            bodyGain += ((dynamic ? bodyTarget * settings.dynamics : 0) - bodyGain) * dynamicsCoefficient
            presenceGain += ((dynamic ? presenceTarget * settings.dynamics : 0) - presenceGain) * dynamicsCoefficient
            detailGain += ((canDetail ? desiredDetail * settings.detail : 0) - detailGain) * dynamicsCoefficient
            widthGain += (width - widthGain) * dynamicsCoefficient
            let leftBands = workingMode == .light ? SIMD4(left.low.run(a), 0, 0, 0) : left.bands(a)
            let rightBands = channels == 2 ? (workingMode == .light ? SIMD4(right.low.run(b), 0, 0, 0) : right.bands(b)) : leftBands
            let side = channels == 2 && widthGain != 0 ? left.side.run((a - b) * 0.5) * widthGain : 0
            spectralCubicMix += ((precision ? spectralCubicTarget : 0) - spectralCubicMix) * dynamicsCoefficient
            var detailLeft: Float = 0
            var detailRight: Float = 0
            if detailGain > 0.000_01 {
                detailLeft = left.harmonic(a, factor: oversampling, cubicMix: spectralCubicMix) * detailGain
                detailRight = channels == 2
                    ? right.harmonic(b, factor: oversampling, cubicMix: spectralCubicMix) * detailGain : detailLeft
                usedOversampling = oversampling
            } else if left.lastHarmonicFactor != 0 || right.lastHarmonicFactor != 0 {
                left.resetHarmonic(); right.resetHarmonic()
            }
            // Stereo-linked, band-specific attack detection: bass drums and presence
            // transients get separate envelopes instead of a single broadband gain.
            // Advance state even when the effect is off to avoid stale attacks on re-enable.
            var bassPunch: Float = 0
            var presencePunch: Float = 0
            if advanced {
                let bassLevel = max(abs(leftBands[0]), abs(rightBands[0]))
                let presenceLevel = max(abs(leftBands[2]), abs(rightBands[2]))
                bassFast += (bassLevel - bassFast) * fastCoefficient
                bassSlow += (bassLevel - bassSlow) * slowCoefficient
                presenceFast += (presenceLevel - presenceFast) * fastCoefficient
                presenceSlow += (presenceLevel - presenceSlow) * slowCoefficient
                if transients {
                    let room = max(0, 1 - level)
                    let maxPunch: Float = precision ? 0.30 : 0.22
                    let bassAttack = max(0, bassFast - 1.4 * bassSlow) / max(0.06, bassSlow)
                    let presenceAttack = max(0, presenceFast - 1.4 * presenceSlow) / max(0.06, presenceSlow)
                    // Respect the original EQ bass budget, even on strong attacks.
                    let available = max(0, shelfBudget - bassGain)
                    let punch = attackReserve ? BassAttackBudget.punch(attack: bassAttack, available: available)
                        : min(maxPunch, bassAttack * 0.14, available)
                    bassPunch = punch
                        * settings.transient * room
                    presencePunch = min(maxPunch, presenceAttack * 0.18) * settings.transient * room
                }
            } else {
                bassFast = 0; bassSlow = 0; presenceFast = 0; presenceSlow = 0
            }
            let coefficients = SIMD4(bassGain + bassPunch, bodyGain, presenceGain, 0)
            let l = leftBands * coefficients, r = rightBands * coefficients
            // Share the existing bass headroom and RMS/limiter stage; no new
            // unconditional gain or playback delay. The extra bands operate on
            // residuals, so the base signal and crossover phase stay intact.
            let correction = refine ? refinement.run(a, b, dynamics: v2 ? settings.dynamics * 0.35 : settings.dynamics,
                transient: settings.transient, bassRoom: max(0, shelfBudget - bassGain - bassPunch)) : SIMD2<Float>.zero
            let adaptive = v2 ? detailedBands.run(a, b) : .zero
            let spectral = v2 ? spectralReconstruction?.run(a, b) ?? .zero : .zero
            let perceptualResidual = v2 ? perceptual.run(left: leftBands, right: rightBands,
                dynamics: settings.dynamics, transient: settings.transient,
                width: settings.width, correlation: smoothedCorrelation, lowRateAAC: lowRateAAC) : .zero
            var rawL = a + l[0] + l[1] + l[2] + detailLeft + (onset + presencePunch) * leftBands[2] + side + correction[0] + adaptive[0] + spectral[0] + perceptualResidual[0]
            var rawR = b + r[0] + r[1] + r[2] + detailRight + (onset + presencePunch) * rightBands[2] - side + correction[1] + adaptive[1] + spectral[1] + perceptualResidual[1]
            if addsSpeakerBass {
                let room = max(0, 0.87 - max(abs(rawL), abs(rawR)))
                let contour = speakerBass.run((a + b) * 0.5, target: speakerBudget, headroom: room)
                rawL += contour
                rawR += contour
            }
            if v2 {
                let bassRoom = max(0, min(1, shelfBudget - bassGain - bassPunch))
                let virtual = virtualBass.run((leftBands[0] + rightBands[0]) * 0.5,
                    amount: settings.bass, room: bassRoom)
                rawL += virtual; rawR += virtual
                let wave = waveformRepair.run(a, b, enabled: source.compressedLowRate, strength: waveformStrength)
                rawL += wave[0]; rawR += wave[1]
                sourceLoudness.run(a, b); candidateLoudness.run(rawL, rawR)
            }
            match += (desiredMatch - match) * dynamicsCoefficient
            let candidatePeak = max(abs(rawL * match), abs(rawR * match))
            let needed: Float = min(1, 0.90 / max(0.90, candidatePeak))
            limiter = needed < limiter ? needed : min(needed, limiter + (1 - limiter) * limiterRelease)
            let gain = limiter * match
            let outL = SoundSafety.limit(a + wet * (rawL * gain - a), ceiling: 1)
            let outR = SoundSafety.limit(b + wet * (rawR * gain - b), ceiling: 1)
            first[li] = outL
            if let second { second[ri] = outR }
            if v2 { outputLoudness.run(outL, outR) }
            if advanced, let spectrum {
                spectrumActive = true
                if let measurement = spectrum.push(sourceL: a, sourceR: b, outputL: outL, outputR: outR, every: precision ? 2 : 3) {
                    telemetry.bandwidthHz = measurement.sourceUpperHz
                    telemetry.enhancedBandwidthHz = measurement.outputUpperHz
                    telemetry.sourceHighBandShare = measurement.sourceHighShare
                    telemetry.enhancedHighBandShare = measurement.outputHighShare
                    telemetry.spectralRepairWeight = measurement.repairWeight
                    telemetry.spectralSeedShare = measurement.sourceSeedShare
                    telemetry.spectralBandDelta = measurement.bandDelta
                    telemetry.spectralWindowFrames = spectrum.length
                    telemetry.spectralAnalysisMicroseconds = measurement.elapsedMicroseconds
                    spectralGuide = measurement.repairWeight
                    repairTonalConcentration = measurement.tonalConcentration
                    if adaptWaveform {
                        waveformStrength = AACRepairDetailPolicy.strength(configured: settings.detail,
                            highBandShare: measurement.sourceHighShare, tonalConcentration: measurement.tonalConcentration)
                    }
                    spectralCubicTarget = measurement.cubicMix
                    if v2 {
                        detailedBands.update(shares: measurement.bandShares, dynamics: settings.dynamics,
                            transient: settings.transient, width: settings.width, correlation: smoothedCorrelation,
                            tonal: measurement.tonalConcentration)
                        spectralReconstruction?.update(shares: measurement.bandShares,
                            tonal: measurement.tonalConcentration, strength: settings.dynamics,
                            lowRateAAC: source.compressedLowRate)
                    }
                }
            }
            stats.frames += 1
            stats.source += a * a
            stats.right += b * b
            stats.candidate += (rawL * rawL + rawR * rawR) * 0.5
            stats.output += (outL * outL + outR * outR) * 0.5
            stats.cross += a * b
            stats.bands += (leftBands * leftBands + rightBands * rightBands) * 0.5
            stats.peak = max(stats.peak, abs(outL), abs(outR))
            stats.minGain = min(stats.minGain, limiter)
            // A render block can contain several analysis intervals (e.g. 4096 frames).
            // Update on the sample clock, independent of AVFoundation's callback size.
            if stats.frames >= analysisInterval {
                let started = DispatchTime.now().uptimeNanoseconds
                updateAnalysis(allowDetail: canDetail, speakerVolume: speakerVolume, bassBudget: baseBass)
                analysisElapsed += Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000
                telemetry.analysisMicroseconds = analysisElapsed / Double(telemetry.analysisUpdates)
            }
        }
        telemetry.active = wet > 0
        telemetry.adaptiveBandCount = v2 ? 16 : nil
        telemetry.neuralMetrics = v2 && source.compressedLowRate ? spectralReconstruction?.neuralMetrics : nil
        telemetry.neuralInferenceCount = v2 ? spectralReconstruction?.neuralInferenceCount : nil
        telemetry.neuralEstimatedMaxCorrectionDB = v2 ? spectralReconstruction?.neuralMaxCorrectionDB : nil
        telemetry.neuralBackendName = v2 ? spectralReconstruction?.neuralBackendName : nil
        telemetry.neuralBackendFailures = v2 ? spectralReconstruction?.neuralBackendFailures : nil
        telemetry.virtualBassFrames = v2 ? virtualBass.frames : nil
        telemetry.virtualBassPeak = v2 ? virtualBass.peak : nil
        telemetry.waveformRepairModelVersion = v2 && source.compressedLowRate && waveformRepair.supported ? AACWaveformWeights.version : nil
        telemetry.waveformRepairFrames = v2 && waveformRepair.supported ? waveformRepair.frames : nil
        telemetry.waveformRepairPeak = v2 && waveformRepair.supported ? waveformRepair.peak : nil
        telemetry.waveformRepairStrength = v2 && source.compressedLowRate && waveformRepair.supported ? waveformStrength : nil
        telemetry.builtInSpeakerBassGain = addsSpeakerBass ? speakerBass.appliedGain : nil
        telemetry.spectralResynthesisActive = v2 ? spectralReconstruction?.active : nil
        telemetry.sourceMomentaryLUFS = v2 ? sourceLoudness.lufs : nil
        telemetry.outputMomentaryLUFS = v2 ? outputLoudness.lufs : nil
        telemetry.harmonicOversampling = usedOversampling
        telemetry.detailApplied = canDetail && detailGain > 0.000_01 && targetWet > 0
        telemetry.harmonicStatus = targetWet == 0 ? .bypass : detailBlock ?? (telemetry.detailApplied ? .active : evidenceStatus)
        telemetry.dynamicsApplied = dynamic
        telemetry.bassApplied = baseBass > 0
        telemetry.transientApplied = transients
        telemetry.widthApplied = canWiden && abs(widthGain) > 0.000_01
    }

    private mutating func processSpace(_ left: UnsafeMutablePointer<Float>, stride: Int,
                                       _ right: UnsafeMutablePointer<Float>?, rightStride: Int,
                                       frames: Int, policy: SpatialRenderPolicy) {
        let calibration = policy.cancellation
        let headphones = policy.headphones
        let speaker = policy.builtInSpeakerSpace
        let yaw = headphones ? policy.freshYaw(now: DispatchTime.now().uptimeNanoseconds) : nil
        guard let right, headphones || calibration != nil || speaker
                || binaural.isRendering || crossTalk.isRendering || speakerSpace.isRendering else {
            telemetry.spatialProcessingActive = false
            telemetry.spatialTrackingActive = false
            telemetry.builtInSpeakerSpaceActive = false
            return
        }
        binaural.setYaw(yaw)
        for frame in 0..<frames {
            let l = frame * stride, r = frame * rightStride
            var stereo = SIMD2(left[l], right[r])
            if headphones || binaural.isRendering {
                stereo = binaural.run(stereo[0], stereo[1], enabled: headphones, strength: 0.78, room: policy.room)
            }
            if calibration != nil || crossTalk.isRendering {
                stereo = crossTalk.run(stereo[0], stereo[1], calibration: calibration)
            }
            if speaker || speakerSpace.isRendering {
                stereo = speakerSpace.run(stereo[0], stereo[1], enabled: speaker)
            }
            left[l] = stereo[0]; right[r] = stereo[1]
        }
        telemetry.spatialProcessingActive = binaural.isRendering || crossTalk.isRendering || speakerSpace.isRendering
        telemetry.spatialTrackingActive = headphones && yaw != nil
        telemetry.builtInSpeakerSpaceActive = speakerSpace.isRendering
        telemetry.builtInSpeakerSpaceFrames = speakerSpace.renderedFrames
        telemetry.spatialRenderedFrames = binaural.renderedFrames
        telemetry.crossTalkFrames = crossTalk.frames
    }

    private mutating func resetV2() {
        detailedBands.reset(); spectralReconstruction?.reset(); perceptual.reset(); v2Active = false
        virtualBass.reset(); waveformRepair.reset()
        sourceLoudness.reset(); candidateLoudness.reset(); outputLoudness.reset()
        telemetry.adaptiveBandCount = nil; telemetry.spectralResynthesisActive = nil
        telemetry.neuralMetrics = nil
        telemetry.neuralInferenceCount = nil; telemetry.neuralEstimatedMaxCorrectionDB = nil
        telemetry.neuralBackendName = nil; telemetry.neuralBackendFailures = nil
        telemetry.virtualBassFrames = nil; telemetry.virtualBassPeak = nil
        telemetry.waveformRepairModelVersion = nil
        telemetry.waveformRepairFrames = nil; telemetry.waveformRepairPeak = nil
        telemetry.waveformRepairStrength = nil
        telemetry.sourceMomentaryLUFS = nil; telemetry.outputMomentaryLUFS = nil
    }

    private mutating func clearSpectrum() {
        spectrum?.reset(); spectrumActive = false
        spectralGuide = 0; spectralCubicTarget = 0; spectralCubicMix = 0
        repairTonalConcentration = nil
        telemetry.bandwidthHz = nil; telemetry.enhancedBandwidthHz = nil
        telemetry.sourceHighBandShare = nil; telemetry.enhancedHighBandShare = nil
        telemetry.spectralRepairWeight = nil; telemetry.spectralWindowFrames = nil
        telemetry.spectralAnalysisMicroseconds = nil
        telemetry.spectralSeedShare = nil; telemetry.spectralBandDelta = nil
        evidenceStatus = .waiting
    }

    private mutating func reset(revision: UInt64) {
        clearSpectrum()
        left.reset(); right.reset()
        refinement.reset(); refining = false
        resetV2()
        binaural.reset(); crossTalk.reset()
        speakerSpace.reset()
        speakerBass.reset()
        speakerBassTarget = 0
        stats = Statistics()
        wet = 0; match = 1; desiredMatch = 1; limiter = 1; fast = 0; slow = 0
        bassGain = 0; bodyGain = 0; presenceGain = 0; detailGain = 0; widthGain = 0
        desiredBass = 0; desiredBody = 0; desiredPresence = 0; desiredDetail = 0
        smoothedCorrelation = 0; hasCorrelation = false; analysisElapsed = 0
        bassFast = 0; bassSlow = 0; presenceFast = 0; presenceSlow = 0
        telemetry = .init(limit: .prepared, sampleRate: rate, channels: channels, isInterleaved: telemetry.isInterleaved)
        lastReset = revision
    }

    private mutating func updateAnalysis(allowDetail: Bool, speakerVolume: Float?, bassBudget: Float) {
        let count = Float(stats.frames)
        // Match the original 4096/44100-window time constants, rather than changing
        // the sound simply because analysis runs more often or callback sizes differ.
        let elapsed = Double(stats.frames) / rate
        func smoothing(_ original: Double) -> Float {
            Float(1 - pow(1 - original, elapsed / (4096.0 / 44100.0)))
        }
        let sourceEnergy = max(0, (stats.source + stats.right) / (2 * count))
        let rms = sqrt(sourceEnergy)
        let bands = stats.bands / count
        let highRatio = bands[3] / max(sourceEnergy, 0.000_001)
        let presenceRatio = bands[2] / max(sourceEnergy, 0.000_001)
        speakerBassTarget = speakerVolume.map { volume in
            SpeakerBassContour.target(volume: volume, rms: rms, bassShare: bands[0] / max(sourceEnergy, 0.000_001),
                presenceShare: presenceRatio, strength: lastSettings.bass, sharedBudget: bassBudget * 0.65)
        } ?? 0
        let correlation = stats.cross / max(sqrt(stats.source * stats.right), 0.000_001)
        // The first valid stereo observation must not spend several windows
        // converging from a fabricated zero. Reject instantaneous phase opposition too.
        let boundedCorrelation = max(-1, min(1, correlation))
        if channels == 2 && rms > 0.006 {
            if hasCorrelation {
                smoothedCorrelation += (boundedCorrelation - smoothedCorrelation) * smoothing(0.2)
            } else {
                smoothedCorrelation = boundedCorrelation
                hasCorrelation = true
            }
        }
        let phaseCompatible = channels == 1 || (hasCorrelation && boundedCorrelation >= -0.15 && smoothedCorrelation >= -0.15)
        // The old filter-ratio gate and actual FFT evidence are independent
        // indicators. FFT can recognize a weak target band without pretending
        // that the occupied upper frequency is the codec's exact cutoff.
        let legacyEvidence = presenceRatio > 0.035 && highRatio < 0.012 && highRatio > 0.000_004
        let spectralEvidence = (telemetry.spectralSeedShare ?? 0) > 0.06
            && (telemetry.sourceHighBandShare ?? 1) < 0.035 && spectralGuide > 0.35
        // Require actual spectral evidence, including the tonal concentration
        // check, instead of letting a broadband filter ratio alone synthesize highs.
        let hasEvidence = spectralGuide > 0.15 && (legacyEvidence || spectralEvidence)
        let confidence: Float = allowDetail && phaseCompatible && rms > 0.015 && hasEvidence ? 1 : 0
        telemetry.confidence = allowDetail
            ? telemetry.confidence + (confidence - telemetry.confidence) * smoothing(0.065) : 0
        if !phaseCompatible { evidenceStatus = .phase }
        else if rms <= 0.015 { evidenceStatus = .quiet }
        else if presenceRatio <= 0.035 && (telemetry.spectralSeedShare ?? 0) <= 0.06 { evidenceStatus = .insufficientSeed }
        else if !hasEvidence { evidenceStatus = .sufficientHighBand }
        else { evidenceStatus = .buildingConfidence }
        // Squaring a quiet band otherwise creates almost inaudible harmonics.
        // Compensate modestly at low RMS, using the measured harmonic evidence.
        // Known low-rate AAC can use a slightly larger residual, but format and
        // bitrate never bypass the selected processing mode.
        let detailScale: Float = lastMode == .maximum && rms > 0.015
            ? min(1.35, max(1, 0.18 / rms)) : 1
        let residual: Float = source.compressedLowRate ? 0.35 : 0.31
        desiredDetail = allowDetail && phaseCompatible && telemetry.confidence > 0.45
            ? min(0.44, telemetry.confidence * residual * detailScale * spectralGuide) : 0
        desiredBass = rms < 0.004 ? 0 : max(0, 1 - max(sqrt(bands[0]) * 3, rms * 0.85))
        desiredBody = rms < 0.009 ? 0 : -min(0.16, max(0, bands[1] / max(sourceEnergy, 0.000_001) - 0.10) * 0.4)
        desiredPresence = rms < 0.009 ? 0 : min(0.13, max(-0.12, (0.11 - presenceRatio) * 0.6 - highRatio * 0.45))
        telemetry.sourceRMS = rms
        telemetry.outputRMS = sqrt(stats.output / count)
        telemetry.samplePeak = stats.peak
        telemetry.limiterGain = stats.minGain
        telemetry.correlation = channels == 2 && rms > 0.006 ? smoothedCorrelation : nil
        telemetry.analysisUpdates &+= 1
        telemetry.analysisFrames &+= UInt64(stats.frames)
        if rms > 0.008, stats.candidate > 0.000_001, telemetry.analysisFrames > UInt64(rate / 2) {
            let rmsRatio = sqrt(sourceEnergy / (stats.candidate / count))
            var ratio = rmsRatio
            // Use momentary K-weighted gain comparison after a complete
            // 400 ms window. Keep an RMS safety corridor so a narrow spectral
            // change cannot produce a large perceived level swing.
            if v2Active, let dry = sourceLoudness.energy, let candidate = candidateLoudness.energy,
               dry > 0.000_001, candidate > 0.000_001 {
                let perceived = Float(sqrt(dry / candidate))
                ratio = min(rmsRatio * 1.08, max(rmsRatio * 0.92, perceived))
            }
            // A stronger spectral balance can need more than 1.5 dB of downward
            // normalization. Keep the acceptance threshold; correct the gain instead.
            let minimumMatch: Float = lastMode.rank >= 3 ? 0.60 : 0.84
            desiredMatch += (min(1.12, max(minimumMatch, ratio)) - desiredMatch) * smoothing(0.18)
            telemetry.comparisonGain = match
        } else {
            telemetry.comparisonGain = nil
        }
        stats = Statistics()
    }
}
