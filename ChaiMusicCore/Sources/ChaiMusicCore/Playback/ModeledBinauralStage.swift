import Foundation

/// Analytic HRTF for two virtual speakers at ±30°. A spherical head supplies
/// frequency-dependent shadow and interaural delay, with a short pinna reflection.
/// The direct signal remains present for centre stability. Geometry is modeled.
struct ModeledBinauralStage {
    private var left: [Float], right: [Float]
    private var cursor = 0
    private let rate: Float
    private let reflection1: Int, reflection2: Int
    private var tailL: [Float], tailR: [Float]
    private var tailCursor = 0
    private let tailDelay: Int
    private let slew: Float, lowCoefficient: Float, damping: Float
    private var wet: Float = 0
    private var path = SIMD4<Float>.zero, pathTarget = SIMD4<Float>.zero
    private var roomMix: Float = 0
    private var rear = SIMD2<Float>.zero, rearTarget = SIMD2<Float>.zero
    private var shadow = SIMD4<Float>.zero
    private var tailDamping = SIMD2<Float>.zero
    var isRendering: Bool { wet > 0 }
    private(set) var renderedFrames: UInt64 = 0

    init(rate: Double) {
        precondition(rate.isFinite && (16_000...192_000).contains(rate))
        self.rate = Float(rate)
        reflection1 = Int(rate * 0.012)
        reflection2 = Int(rate * 0.023)
        let length = Int(rate * 0.031) + 8
        left = .init(repeating: 0, count: length)
        right = .init(repeating: 0, count: length)
        tailDelay = max(1, Int(rate * 0.037))
        tailL = .init(repeating: 0, count: tailDelay)
        tailR = .init(repeating: 0, count: tailDelay)
        slew = Float(1 - exp(-1 / (rate * 0.025)))
        lowCoefficient = Float(1 - exp(-2 * Double.pi * 1800 / rate))
        damping = Float(1 - exp(-2 * Double.pi * 3100 / rate))
    }

    mutating func reset() {
        for i in left.indices { left[i] = 0; right[i] = 0 }
        for i in tailL.indices { tailL[i] = 0; tailR[i] = 0 }
        cursor = 0
        tailCursor = 0
        wet = 0
        path = .zero
        pathTarget = .zero
        roomMix = 0
        rear = .zero
        rearTarget = .zero
        shadow = .zero
        tailDamping = .zero
        renderedFrames = 0
    }

    mutating func setYaw(_ radians: Float?) {
        let yaw = radians.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let leftAzimuth = -Float.pi / 6 - yaw
        let rightAzimuth = Float.pi / 6 - yaw
        // Woodworth lateral delay for a spherical head, with separate rear
        // pinna cues. Trigonometric paths stay continuous at the ±π wrap.
        let leftSide = sin(leftAzimuth)
        let rightSide = sin(rightAzimuth)
        let leftSpan = (asin(leftSide) + leftSide) * rate * (0.0875 / 343)
        let rightSpan = (asin(rightSide) + rightSide) * rate * (0.0875 / 343)
        pathTarget = SIMD4(max(0, leftSpan), max(0, rightSpan), max(0, -leftSpan), max(0, -rightSpan))
        rearTarget = SIMD2((1 - cos(leftAzimuth)) * 0.5, (1 - cos(rightAzimuth)) * 0.5)
        if !isRendering { path = pathTarget; rear = rearTarget }
    }

    @inline(__always) private func sample(_ values: [Float], delay: Float) -> Float {
        let integer = Int(delay)
        let fraction = delay - Float(integer)
        let position = cursor - integer
        let i = position >= 0 ? position : position + values.count
        let j = i == 0 ? values.count - 1 : i - 1
        return values[i] + (values[j] - values[i]) * fraction
    }

    mutating func run(_ a: Float, _ b: Float, enabled: Bool, strength: Float, room: Float) -> SIMD2<Float> {
        guard a.isFinite, b.isFinite else { return .zero }
        let target = enabled && strength.isFinite ? min(0.85, max(0, strength)) : 0
        wet += (target - wet) * slew
        if target == 0 && wet < 0.00001 {
            reset()
            return SIMD2(a, b)
        }
        path += (pathTarget - path) * slew
        rear += (rearTarget - rear) * slew
        roomMix += ((room.isFinite ? min(1, max(0, room)) : 0) * 0.11 - roomMix) * slew
        left[cursor] = a
        right[cursor] = b

        // Four propagation paths, ordered by ear then virtual speaker.
        let direct = SIMD4(sample(left, delay: path[0]), sample(right, delay: path[1]),
                           sample(left, delay: path[2]), sample(right, delay: path[3]))
        shadow += (direct - shadow) * lowCoefficient
        let shadowStrength = path * (1 / max(1, rate * 0.00066))
        let air = direct + (shadow - direct) * shadowStrength * 0.72
        let pinnaDelay = (SIMD2<Float>(repeating: 0.00009) + rear * 0.00005) * rate
        let pinnaL = air[0] - sample(left, delay: path[0] + pinnaDelay[0])
        let pinnaR = air[3] - sample(right, delay: path[3] + pinnaDelay[1])
        let earL = air[0] * (0.79 - rear[0] * 0.06) + air[1] * 0.20 + pinnaL * (0.025 + rear[0] * 0.02)
        let earR = air[3] * (0.79 - rear[1] * 0.06) + air[2] * 0.20 + pinnaR * (0.025 + rear[1] * 0.02)

        let earlyL = sample(left, delay: Float(reflection1)) * 0.65 + sample(right, delay: Float(reflection2)) * 0.35
        let earlyR = sample(right, delay: Float(reflection1)) * 0.65 + sample(left, delay: Float(reflection2)) * 0.35
        let late = SIMD2(tailL[tailCursor], tailR[tailCursor])
        tailDamping += (late - tailDamping) * damping
        let feedback = 0.28 + roomMix * 3
        tailL[tailCursor] = earlyL * 0.35 + (tailDamping[0] + tailDamping[1]) * (feedback * 0.5)
        tailR[tailCursor] = earlyR * 0.35 + (tailDamping[0] - tailDamping[1]) * (feedback * 0.5)
        tailCursor += 1
        if tailCursor == tailDelay { tailCursor = 0 }
        cursor += 1
        if cursor == left.count { cursor = 0 }

        let refL = earlyL * 0.65 + late[0] * 0.35
        let refR = earlyR * 0.65 + late[1] * 0.35
        let scene = SIMD2(earL * (1 - roomMix) + refL * roomMix, earR * (1 - roomMix) + refR * roomMix)
        let dry = SIMD2(a, b)
        renderedFrames &+= 1
        return dry + (scene - dry) * wet
    }
}
