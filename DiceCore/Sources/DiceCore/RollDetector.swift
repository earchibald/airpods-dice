import Foundation
import simd

/// Watches the motion stream for "shake, then let go" and turns each one into
/// a throw.
///
/// Works in sensor time (sample timestamps), so Bluetooth batching and late
/// delivery do not change what it decides. It makes no assumption about how
/// the sensor is mounted: horizontal and vertical are taken from the gravity
/// vector that arrives with every reading.
public struct RollDetector: Sendable {
    public struct Config: Sendable, Equatable {
        /// 0 (needs a hard shake) … 1 (hair trigger).
        public var sensitivity: Double

        public init(sensitivity: Double = 0.5) { self.sensitivity = sensitivity }

        /// Energy that starts a shake: 0.08 at full sensitivity, 0.25 at the
        /// default, a little over 3 at none.
        ///
        /// The top half of the range is for AirPods being worn, where a nod is
        /// a few tenths. The bottom half is for AirPods rattled in a hand,
        /// where merely picking them up reaches 0.7 and a real shake runs from
        /// 1 to 4, so the curve steepens as sensitivity falls.
        public var startThreshold: Double {
            let u = 1 - min(1, max(0, sensitivity))
            return 0.08 * pow(10, u * (0.4 + 1.2 * u))
        }
        /// Energy below which the shake is considered let go. However hard a
        /// shake has to be to start, letting go means going calm: a level that
        /// kept rising with the start threshold would throw the dice between
        /// two strokes of a hand shake.
        public var releaseThreshold: Double { min(startThreshold * 0.5, 0.4) }
        /// Energy that maps to a full-strength throw. Bounded for the same
        /// reason: a hand only shakes so hard.
        public var fullStrengthEnergy: Double { startThreshold + min(startThreshold * 2.5, 2.5) }
    }

    public enum Event: Sendable, Equatable {
        /// Motion crossed the threshold: the dice are picked up.
        case began
        /// Still shaking; `level` is 0…1 for driving the rattle animation.
        case shaking(level: Double)
        /// Motion stopped: the dice are thrown.
        case thrown(ThrowParameters)
    }

    public enum Phase: Sendable { case idle, shaking }

    public var config: Config
    public private(set) var phase = Phase.idle
    /// Smoothed energy of the stream, for meters.
    public private(set) var level = 0.0

    private var energy = MotionEnergy()
    private var history: [MotionSample] = []
    private var window: [MotionSample] = []
    private var peak: MotionSample?
    private var peakEnergy = 0.0
    /// Sensor time at which the energy last dropped below the release level.
    private var quietSince: TimeInterval?
    private var lastTimestamp = -Double.infinity
    private var blockedUntil = -Double.infinity

    private static let historyLength = 25
    /// How long the stream must stay calm before the dice are let go. Timed
    /// rather than counted so 25 Hz AirPods and a 50 Hz iPhone behave alike.
    private static let quietToRelease = 0.075
    private static let longestShake = 8.0

    public init(config: Config = Config()) { self.config = config }

    /// Abandons any shake in progress and ignores motion for `cooldown`
    /// seconds of sensor time.
    public mutating func reset(cooldown: Double = 0) {
        phase = .idle
        window.removeAll()
        peak = nil
        peakEnergy = 0
        quietSince = nil
        if lastTimestamp.isFinite { blockedUntil = lastTimestamp + cooldown }
    }

    public mutating func ingest(_ s: MotionSample) -> [Event] {
        let gap = s.timestamp - lastTimestamp
        lastTimestamp = s.timestamp
        let e = energy.ingest(s)
        level = 0.5 * level + 0.5 * e

        switch phase {
        case .idle:
            history.append(s)
            if history.count > RollDetector.historyLength { history.removeFirst() }
            guard s.timestamp >= blockedUntil, e >= config.startThreshold else { return [] }
            phase = .shaking
            window = [s]
            peak = s
            peakEnergy = e
            quietSince = nil
            return [.began, .shaking(level: shakeLevel)]

        case .shaking:
            window.append(s)
            if e > peakEnergy {
                peak = s
                peakEnergy = e
            }
            if e < config.releaseThreshold {
                if quietSince == nil { quietSince = s.timestamp }
            } else {
                quietSince = nil
            }
            let duration = s.timestamp - window[0].timestamp
            let released = quietSince.map { s.timestamp - $0 >= RollDetector.quietToRelease } ?? false
                || gap > 0.5
                || duration > RollDetector.longestShake
            guard released else { return [.shaking(level: shakeLevel)] }

            let thrown = makeThrow(duration: duration)
            // The quiet readings that ended this shake are also the calm
            // before the next one.
            history = Array(window.suffix(RollDetector.historyLength))
            window.removeAll()
            peak = nil
            peakEnergy = 0
            phase = .idle
            blockedUntil = s.timestamp + 0.4
            return [.thrown(thrown)]
        }
    }

    private var shakeLevel: Double { min(1, level / config.fullStrengthEnergy) }

    private func makeThrow(duration: Double) -> ThrowParameters {
        // The calm before the shake is hashed too: resting sensor noise is
        // free entropy.
        let seed = MotionHash.seed(from: history + window)
        let start = config.startThreshold
        let raw = (peakEnergy - start) / (config.fullStrengthEnergy - start)
        let strength = min(1, max(0.12, 0.12 + 0.88 * raw))

        let p = peak ?? window[0]
        var down = p.gravity
        down = simd_length(down) > 0.5 ? simd_normalize(down) : Vec3(0, 0, -1)
        // Horizontal basis from whichever device axis is least vertical.
        var e1 = Vec3(1, 0, 0) - down * down.x
        if simd_length(e1) < 0.3 { e1 = Vec3(0, 1, 0) - down * down.y }
        e1 = simd_normalize(e1)
        let e2 = simd_cross(down, e1)

        let a = p.userAcceleration
        var direction = SIMD2(simd_dot(a, e1), simd_dot(a, e2))
        direction = simd_length(direction) > 0.03 ? simd_normalize(direction) : .zero
        let w = p.rotationRate
        let spin = Vec3(simd_dot(w, e1), -simd_dot(w, down), simd_dot(w, e2))

        return ThrowParameters(
            seed: seed, strength: strength, direction: direction, spin: spin,
            duration: duration, sampleCount: window.count)
    }
}
