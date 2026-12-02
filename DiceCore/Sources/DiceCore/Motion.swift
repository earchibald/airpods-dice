import Foundation
import simd

public typealias Vec3 = SIMD3<Double>
public typealias Quat = simd_quatd

/// One motion reading, shaped after `CMDeviceMotion` as delivered by
/// `CMHeadphoneMotionManager` (AirPods) or `CMMotionManager` (iPhone).
public struct MotionSample: Codable, Sendable, Equatable {
    /// Sensor clock, seconds since boot.
    public var timestamp: TimeInterval
    /// Acceleration the user imparts, in g, device frame (gravity removed).
    public var userAcceleration: Vec3
    /// Angular velocity in rad/s, device frame.
    public var rotationRate: Vec3
    /// Unit gravity vector, device frame.
    public var gravity: Vec3
    /// Attitude quaternion (x, y, z, w).
    public var attitude: SIMD4<Double>

    public init(
        timestamp: TimeInterval,
        userAcceleration: Vec3,
        rotationRate: Vec3,
        gravity: Vec3,
        attitude: SIMD4<Double>
    ) {
        self.timestamp = timestamp
        self.userAcceleration = userAcceleration
        self.rotationRate = rotationRate
        self.gravity = gravity
        self.attitude = attitude
    }

    /// What the accelerometer measured, in g: imparted acceleration and gravity
    /// together. Unlike either part alone, this does not depend on how well
    /// the sensor fusion currently knows which way is down.
    public var measuredAcceleration: Vec3 { userAcceleration + gravity }
}

/// Scalar "how hard is this being moved" measure used by the roll detector,
/// in g-equivalents: linear acceleration plus a weighted rotation term.
///
/// The linear part is `userAcceleration`, except while the sensor is plainly
/// lying still. After a hard shake the fusion's idea of "down" can be far
/// off, and it takes seconds to recover; until it does, a pair of AirPods at
/// rest on a table reports a large, slowly fading `userAcceleration` that is
/// really misplaced gravity. What the accelerometer measured in total, and
/// the gyro, have no such memory: at rest the first is constant and the
/// second is zero, whatever the orientation. When both say "at rest", they
/// are believed over the fusion.
public struct MotionEnergy: Sendable {
    public static let rotationWeight = 0.06
    /// Stretch of sensor time that has to be calm for the sensor to count as
    /// lying still, and how calm: g from the mean, and rad/s. The rotation
    /// limit is what keeps the turning point of a nod, where the readings
    /// also hold steady for a moment, from counting.
    private static let stillWindow = 0.13
    private static let stillSpread = 0.05
    private static let stillRate = 0.25

    private struct Reading: Sendable {
        var timestamp: TimeInterval
        var measured: Vec3
        var rate: Double
    }

    private var recent: [Reading] = []

    public init() {}

    /// Energy of the next reading in a stream. Works in sensor time.
    public mutating func ingest(_ s: MotionSample) -> Double {
        let rate = simd_length(s.rotationRate)
        var linear = simd_length(s.userAcceleration)

        if let last = recent.last, s.timestamp <= last.timestamp || s.timestamp - last.timestamp > 0.5 {
            // The stream stalled or restarted: nothing recent to compare with.
            recent.removeAll()
        }
        recent.append(Reading(timestamp: s.timestamp, measured: s.measuredAcceleration, rate: rate))
        recent.removeAll { s.timestamp - $0.timestamp > MotionEnergy.stillWindow }
        if recent.count >= 3, s.timestamp - recent[0].timestamp >= 0.07 {
            let mean = recent.reduce(Vec3.zero) { $0 + $1.measured } / Double(recent.count)
            let spread = recent.reduce(0) { max($0, simd_length($1.measured - mean)) }
            let turning = recent.reduce(0) { max($0, $1.rate) }
            if spread < MotionEnergy.stillSpread, turning < MotionEnergy.stillRate {
                linear = min(linear, spread)
            }
        }
        return linear + MotionEnergy.rotationWeight * rate
    }
}

// MARK: - Seeded randomness

/// xoshiro256** seeded through SplitMix64. Every random choice in a roll comes
/// from one of these, seeded by the hash of the motion trace, so a roll is a
/// pure function of what the accelerometers reported.
public struct SeededRNG: RandomNumberGenerator, Sendable {
    private var s: (UInt64, UInt64, UInt64, UInt64)

    public init(seed: UInt64) {
        var z = seed
        func split(_ z: inout UInt64) -> UInt64 {
            z &+= 0x9E37_79B9_7F4A_7C15
            var r = z
            r = (r ^ (r >> 30)) &* 0xBF58_476D_1CE4_E5B9
            r = (r ^ (r >> 27)) &* 0x94D0_49BB_1331_11EB
            return r ^ (r >> 31)
        }
        s = (split(&z), split(&z), split(&z), split(&z))
    }

    public mutating func next() -> UInt64 {
        let result = rotl(s.1 &* 5, 7) &* 9
        let t = s.1 << 17
        s.2 ^= s.0
        s.3 ^= s.1
        s.1 ^= s.2
        s.0 ^= s.3
        s.2 ^= t
        s.3 = rotl(s.3, 45)
        return result
    }

    private func rotl(_ x: UInt64, _ k: UInt64) -> UInt64 { (x << k) | (x >> (64 - k)) }

    /// Uniform in [0, 1).
    public mutating func unit() -> Double { Double(next() >> 11) * (1.0 / 9_007_199_254_740_992.0) }
    /// Uniform in [-1, 1).
    public mutating func symmetric() -> Double { unit() * 2 - 1 }
    public mutating func range(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }

    public mutating func gaussian() -> Double {
        let u1 = max(unit(), 1e-12)
        let u2 = unit()
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }

    public mutating func unitVector() -> Vec3 {
        let z = symmetric()
        let a = unit() * 2 * .pi
        let r = max(0, 1 - z * z).squareRoot()
        return Vec3(r * cos(a), z, r * sin(a))
    }

    /// Uniformly distributed rotation (Shoemake).
    public mutating func rotation() -> Quat {
        let u1 = unit(), u2 = unit() * 2 * .pi, u3 = unit() * 2 * .pi
        let a = (1 - u1).squareRoot(), b = u1.squareRoot()
        return Quat(ix: a * sin(u2), iy: a * cos(u2), iz: b * sin(u3), r: b * cos(u3))
    }
}

public enum MotionHash {
    /// Folds the exact bit pattern of every reading into a 64-bit seed. The low
    /// bits of real accelerometer and gyro output are sensor noise, so two
    /// shakes that feel identical still hash to unrelated seeds.
    public static func seed<S: Sequence>(from samples: S) -> UInt64 where S.Element == MotionSample {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        func mix(_ value: Double) {
            var bits = value.bitPattern
            for _ in 0..<8 {
                h ^= bits & 0xFF
                h = h &* 0x0000_0100_0000_01B3
                bits >>= 8
            }
        }
        for s in samples {
            mix(s.timestamp)
            mix(s.userAcceleration.x); mix(s.userAcceleration.y); mix(s.userAcceleration.z)
            mix(s.rotationRate.x); mix(s.rotationRate.y); mix(s.rotationRate.z)
            mix(s.gravity.x); mix(s.gravity.y); mix(s.gravity.z)
            mix(s.attitude.x); mix(s.attitude.y); mix(s.attitude.z); mix(s.attitude.w)
        }
        // Final avalanche so nearby hashes do not give nearby generator states.
        h ^= h >> 33
        h = h &* 0xFF51_AFD7_ED55_8CCD
        h ^= h >> 33
        h = h &* 0xC4CE_B9FE_1A85_EC53
        h ^= h >> 33
        return h
    }
}
