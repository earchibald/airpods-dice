import Foundation
import simd

/// Synthetic AirPods motion, shaped like what `CMHeadphoneMotionManager`
/// delivers so the whole pipeline can run without hardware.
///
/// What is modelled, and where the numbers come from:
/// - 25 Hz sample clock with sub-millisecond jitter (the rate AirPods report).
/// - Readings in the sensor's own frame: `userAcceleration` in g with gravity
///   removed, `rotationRate` in rad/s, a unit `gravity` vector and an attitude
///   quaternion, all at single-float precision.
/// - A head that is never still: breathing, pulse and postural sway, plus
///   white accelerometer and gyro noise.
/// - Gestures as rigid rotation of the head about the neck, with the earbud
///   on a lever arm, so acceleration and rotation rate stay physically
///   consistent with each other. A 20° nod in under half a second comes out
///   near 2.5 rad/s and 0.3 g, which is the scale head motion actually has.
/// - Bluetooth delivery: readings arrive late and in batches, and a few never
///   arrive at all.
///
/// The gesture amplitudes are estimates from head kinematics, not captures
/// from a device. `MotionTrace` exists so a real recording can replace them.
public struct MockAirPods: Sendable {
    public enum Gesture: String, CaseIterable, Sendable, Codable {
        /// One nod: chin down and back.
        case nod
        case doubleNod
        /// "No": a second or so of side-to-side.
        case headShake
        /// Ear towards shoulder and back.
        case headTilt
        /// An earbud rattled in a closed fist.
        case handShake
        /// A finger flick on the stem.
        case tap
    }

    public static let sampleRate = 25.0

    /// Sensor clock (seconds since boot) of the next sample.
    public private(set) var clock: TimeInterval
    private var rng: SeededRNG
    /// Rotation from the head frame (x right, y forward, z up) to the frame
    /// the sensor reports in.
    private let mount: Quat
    private let posture: Vec3
    private let phases: [Double]
    private let gyroBias: Vec3
    /// Right earbud relative to the pivot at the top of the neck, metres.
    private let lever = Vec3(0.07, 0.02, 0.10)

    public init(seed: UInt64, mount: Quat = Quat(ix: 0, iy: 0, iz: 0, r: 1)) {
        var rng = SeededRNG(seed: seed)
        clock = 40_000 + rng.unit() * 20_000
        self.mount = simd_normalize(mount)
        posture = Vec3(rng.symmetric() * 0.12, rng.symmetric() * 0.05, rng.symmetric() * 3)
        phases = (0..<6).map { _ in rng.unit() * 2 * .pi }
        gyroBias = Vec3(rng.symmetric(), rng.symmetric(), rng.symmetric()) * 0.002
        self.rng = rng
    }

    // MARK: Streams

    /// Sitting still.
    public mutating func rest(duration: Double) -> [MotionSample] {
        emit(duration: duration) { _ in (.zero, .zero) }
    }

    /// Walking pace: a 1.9 Hz vertical bounce with the head swaying along.
    public mutating func walking(duration: Double) -> [MotionSample] {
        let p = rng.unit() * 2 * .pi
        return emit(duration: duration) { t in
            let step = 2 * Double.pi * 1.9 * t + p
            let bounce = 0.15 * sin(step) + 0.07 * sin(2 * step + 0.6)
            let sway = 0.035 * sin(step / 2)
            let angles = Vec3(0.015 * sin(step), 0.02 * sin(step / 2 + 0.4), 0.04 * sin(step / 2))
            return (angles, Vec3(sway, 0.02 * sin(step + 1), bounce))
        }
    }

    /// The gesture alone, with no stillness around it.
    public mutating func gesture(_ gesture: Gesture, intensity: Double = 1) -> [MotionSample] {
        let k = intensity * rng.range(0.85, 1.15)
        func bump(_ t: Double, _ length: Double) -> Double {
            t <= 0 || t >= length ? 0 : pow(sin(.pi * t / length), 2)
        }
        switch gesture {
        case .nod:
            let length = 0.45 * rng.range(0.9, 1.1)
            let drift = rng.symmetric() * 0.03
            return emit(duration: length + 0.04) { t in
                let b = bump(t, length)
                return (Vec3(-0.33 * k * b, 0, drift * b), .zero)
            }
        case .doubleNod:
            let length = 0.40 * rng.range(0.9, 1.1)
            let pause = 0.08
            return emit(duration: 2 * length + pause + 0.04) { t in
                let b = bump(t, length) + 0.85 * bump(t - length - pause, length)
                return (Vec3(-0.30 * k * b, 0, 0), .zero)
            }
        case .headShake:
            let length = 1.1 * rng.range(0.85, 1.2)
            let f = rng.range(2.3, 2.9)
            return emit(duration: length + 0.04) { t in
                let envelope = bump(t, length)
                return (Vec3(0, 0.02 * envelope, 0.30 * k * envelope * sin(2 * .pi * f * t)), .zero)
            }
        case .headTilt:
            let length = 0.5 * rng.range(0.9, 1.1)
            let side = rng.unit() < 0.5 ? -1.0 : 1.0
            return emit(duration: length + 0.04) { t in
                (Vec3(0, side * 0.34 * k * bump(t, length), 0), .zero)
            }
        case .handShake:
            let length = rng.range(0.9, 1.5)
            let f = rng.range(4.5, 5.5)
            let axis = rng.unitVector()
            let cross = simd_normalize(simd_cross(axis, Vec3(0.3, 0.5, 0.8)))
            let p = rng.unit() * 2 * .pi
            return emit(duration: length + 0.04) { t in
                let envelope = bump(t, length)
                let swing = sin(2 * .pi * f * t)
                let accel = (axis * (2.2 * swing) + cross * (0.8 * sin(2 * .pi * 1.13 * f * t + p))) * (k * envelope)
                let angles = Vec3(0.45 * swing, 0.3 * sin(2 * .pi * 0.9 * f * t + p), 0.25 * swing) * (k * envelope)
                return (angles, accel)
            }
        case .tap:
            let axis = simd_normalize(Vec3(rng.symmetric(), rng.symmetric() * 0.4, rng.symmetric() * 0.4))
            return emit(duration: 0.16) { t in
                let pulse = bump(t, 0.07)
                return (Vec3(0, 0.01 * pulse, 0.015 * pulse), axis * (0.9 * k * pulse))
            }
        }
    }

    /// A complete roll: stillness, the gesture, then stillness long enough
    /// for the detector to see the release.
    public mutating func roll(_ g: Gesture, intensity: Double = 1) -> [MotionSample] {
        rest(duration: rng.range(0.4, 0.9)) + gesture(g, intensity: intensity) + rest(duration: 0.6)
    }

    // MARK: Delivery

    public struct Delivery: Sendable {
        /// When the app sees the reading, on the same clock as its timestamp.
        public let arrival: TimeInterval
        public let sample: MotionSample
    }

    /// Applies Bluetooth behaviour: readings land in batches a few tens of
    /// milliseconds late, and roughly one in two hundred is lost.
    public static func delivery(of samples: [MotionSample], seed: UInt64) -> [Delivery] {
        var rng = SeededRNG(seed: seed)
        let interval = 0.08
        var out: [Delivery] = []
        for s in samples {
            if rng.unit() < 0.005 { continue }
            let slot = ((s.timestamp + 0.012) / interval).rounded(.up) * interval
            out.append(Delivery(arrival: slot + 0.018 + rng.unit() * 0.004, sample: s))
        }
        return out
    }

    // MARK: Synthesis

    /// `profile` maps time since the start of the segment to head angles
    /// (pitch about x, roll about y, yaw about z, radians) and any extra
    /// translational acceleration (g, head frame).
    private mutating func emit(duration: Double, profile: (Double) -> (angles: Vec3, accel: Vec3)) -> [MotionSample] {
        let count = max(1, Int((duration * MockAirPods.sampleRate).rounded()))
        let start = clock
        var out: [MotionSample] = []
        out.reserveCapacity(count)

        func pose(_ t: Double) -> (angles: Vec3, accel: Vec3) {
            let absolute = start + t
            // Breathing, sway and pulse.
            let idle = Vec3(
                0.004 * sin(2 * .pi * 0.25 * absolute + phases[0]),
                0.002 * sin(2 * .pi * 0.13 * absolute + phases[1]),
                0.003 * sin(2 * .pi * 0.07 * absolute + phases[2]))
            let pulse = Vec3(0, 0.001 * sin(2 * .pi * 1.15 * absolute + phases[4]),
                             0.003 * sin(2 * .pi * 1.15 * absolute + phases[3]))
            let p = profile(t)
            return (posture + idle + p.angles, pulse + p.accel)
        }

        for i in 0..<count {
            let t = Double(i) / MockAirPods.sampleRate
            let h = 0.002
            let now = pose(t), before = pose(t - h), after = pose(t + h)
            let omega = (after.angles - before.angles) / (2 * h)
            let alpha = (after.angles - 2 * now.angles + before.angles) / (h * h)

            // Rigid rotation about the neck: tangential plus centripetal.
            let kinematic = simd_cross(alpha, lever) + simd_cross(omega, simd_cross(omega, lever))
            var accel = kinematic / 9.81 + now.accel
            var rate = omega + gyroBias
            accel += Vec3(rng.gaussian(), rng.gaussian(), rng.gaussian()) * 0.004
            rate += Vec3(rng.gaussian(), rng.gaussian(), rng.gaussian()) * 0.006

            let head = Quat(angle: now.angles.z, axis: Vec3(0, 0, 1))
                * Quat(angle: now.angles.x, axis: Vec3(1, 0, 0))
                * Quat(angle: now.angles.y, axis: Vec3(0, 1, 0))
            let gravity = head.inverse.act(Vec3(0, 0, -1))
            let attitude = head * mount.inverse

            func single(_ v: Vec3) -> Vec3 { Vec3(Double(Float(v.x)), Double(Float(v.y)), Double(Float(v.z))) }
            let q = attitude.vector
            out.append(MotionSample(
                timestamp: start + t + rng.gaussian() * 0.0002,
                userAcceleration: single(mount.act(accel)),
                rotationRate: single(mount.act(rate)),
                gravity: single(mount.act(gravity)),
                attitude: SIMD4(Double(Float(q.x)), Double(Float(q.y)), Double(Float(q.z)), Double(Float(q.w)))))
        }
        clock = start + Double(count) / MockAirPods.sampleRate
        return out
    }
}

/// A recorded or synthesised stretch of motion, for saving a roll and playing
/// it back.
public struct MotionTrace: Codable, Sendable, Equatable {
    public var source: String
    public var samples: [MotionSample]

    public init(source: String, samples: [MotionSample]) {
        self.source = source
        self.samples = samples
    }
}
