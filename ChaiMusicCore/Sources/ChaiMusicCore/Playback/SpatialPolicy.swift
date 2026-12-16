import Foundation

public enum SpatialAudioMode: String, Codable, CaseIterable, Sendable {
    case off, studio, concert, calibratedSpeakers
}

/// Calibration parameters describe a single fixed stereo listening position.
/// This is a first-order cross-talk approximation, not measured room inversion.
public struct SpeakerCancellationCalibration: Codable, Equatable, Sendable {
    public var delayMilliseconds: Float = 0.35
    public var crossGain: Float = 0.15
    public init() {}
    var valid: Bool {
        delayMilliseconds.isFinite && (0.1...1.0).contains(delayMilliseconds) &&
        crossGain.isFinite && (0.02...0.30).contains(crossGain)
    }
}

struct SpatialPreferences: Codable, Equatable, Sendable {
    var mode: SpatialAudioMode
    var headTracking: Bool
    var calibration: SpeakerCancellationCalibration
    var builtInSpeakerSpace: Bool? = nil
}

struct SpatialRenderPolicy: Sendable {
    var mode: SpatialAudioMode = .off
    var headphonesConfirmed = false
    var speakersConfirmed = false
    var builtInSpeakerSpace = false
    var calibration: SpeakerCancellationCalibration? = nil
    var yaw: Float? = nil
    var yawTime: UInt64 = 0
    var headphones: Bool { headphonesConfirmed && (mode == .studio || mode == .concert) }
    var room: Float { mode == .concert ? 0.85 : 0.18 }
    var cancellation: SpeakerCancellationCalibration? {
        guard mode == .calibratedSpeakers, speakersConfirmed, let calibration, calibration.valid else { return nil }
        return calibration
    }
    func freshYaw(now: UInt64) -> Float? {
        guard headphones, yawTime > 0, now >= yawTime, now - yawTime <= 500_000_000,
              let yaw, yaw.isFinite else { return nil }
        return atan2(sin(yaw), cos(yaw))
    }
}

struct VirtualBassStage {
    private let lowCoeff: Float, dcCoeff: Float, bandCoeff: Float, slew: Float
    private var low: Float = 0, dc: Float = 0, band: Float = 0, wet: Float = 0
    private(set) var frames: UInt64 = 0
    private(set) var peak: Float = 0
    init(rate: Double) {
        func c(_ hz: Double) -> Float { Float(1-exp(-2*Double.pi*hz/rate)) }
        lowCoeff = c(95); dcCoeff = c(100); bandCoeff = c(280)
        slew = Float(1-exp(-1/(rate*0.03)))
    }
    mutating func reset() { low = 0; dc = 0; band = 0; wet = 0; frames = 0; peak = 0 }
    mutating func run(_ bass: Float, amount: Float, room: Float) -> Float {
        guard bass.isFinite, amount.isFinite, room.isFinite else { return 0 }
        let target = max(0,min(1,amount)) * max(0,min(1,room))
        wet += (target-wet)*slew
        low += (bass-low)*lowCoeff
        let squared = low*low
        dc += (squared-dc)*dcCoeff
        band += (squared-dc-band)*bandCoeff
        let residual = max(-0.025,min(0.025,band*wet*0.6))
        if target > 0 { frames &+= 1; peak = max(peak,abs(residual)) }
        return residual
    }
}

/// Fixed-position cross-talk approximation; use only with explicit calibration.
struct CalibratedCrossTalkStage {
    private var left: [Float], right: [Float]
    private var cursor = 0
    private let rate: Float, slew: Float
    private var gain: Float = 0
    var isRendering: Bool { gain > 0 }
    private var delay: Float = 1
    private(set) var frames: UInt64 = 0
    init(rate: Double) {
        self.rate = Float(rate); slew = Float(1-exp(-1/(rate*0.025)))
        left = .init(repeating: 0,count: Int(rate*0.001)+4); right = .init(repeating: 0,count:left.count)
    }
    mutating func reset() {
        for i in left.indices {left[i]=0;right[i]=0};cursor=0;gain=0;delay=1;frames=0
    }
    private func sample(_ values:[Float])->Float {
        let d=max(1,min(Float(values.count-2),delay));let n=Int(d);let f=d-Float(n)
        let i=(cursor+values.count-n)%values.count;let j=(i+values.count-1)%values.count
        return values[i]+(values[j]-values[i])*f
    }
    mutating func run(_ a:Float,_ b:Float,calibration:SpeakerCancellationCalibration?)->SIMD2<Float> {
        guard a.isFinite,b.isFinite else{return .zero}
        let c=calibration.flatMap{$0.valid ? $0 : nil}
        gain += ((c?.crossGain ?? 0)-gain)*slew
        if let c { delay += (c.delayMilliseconds*rate/1000-delay)*slew;frames &+= 1 }
        left[cursor]=a;right[cursor]=b
        defer { cursor=(cursor+1)%left.count }
        if c == nil && gain < 0.00001 { gain=0;return SIMD2(a,b) }
        // Scale sum of absolute filter coefficients, avoiding a gain increase.
        return SIMD2((a-gain*sample(right))/(1+gain),(b-gain*sample(left))/(1+gain))
    }
}
