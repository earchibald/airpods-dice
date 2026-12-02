import Foundation
import simd

/// Everything a throw takes from the motion sensors.
public struct ThrowParameters: Codable, Sendable, Equatable {
    /// Hash of every raw reading in the shake.
    public var seed: UInt64
    /// 0 (barely moved) … 1 (as hard as it gets).
    public var strength: Double
    /// Unit vector on the table (x, z) the shake was pushing towards, or zero
    /// when the motion had no clear horizontal direction.
    public var direction: SIMD2<Double>
    /// Sensed rotation in the table frame, rad/s.
    public var spin: Vec3
    /// Seconds between the first energetic reading and release.
    public var duration: Double
    public var sampleCount: Int

    public init(seed: UInt64, strength: Double, direction: SIMD2<Double>, spin: Vec3, duration: Double, sampleCount: Int) {
        self.seed = seed
        self.strength = strength
        self.direction = direction
        self.spin = spin
        self.duration = duration
        self.sampleCount = sampleCount
    }
}

public struct DieResult: Codable, Sendable, Equatable {
    public let kind: DieKind
    public let value: Int
    /// Raw face read from each body (two for a d100).
    public let faces: [Int]

    public init(kind: DieKind, value: Int, faces: [Int]) {
        self.kind = kind
        self.value = value
        self.faces = faces
    }
}

public enum Tray {
    /// Most bodies a single roll may contain.
    public static let maxBodies = 10

    /// How large the player may make the dice, as a multiple of standard.
    public static let diceScaleRange = 0.6...1.6

    /// The grid the dice are thrown from, and how far it keeps from the walls.
    static let spacing = 0.040
    static let margin = 0.020

    /// Small pools get a small tray so the dice read large.
    private static func standardWidth(forBodies count: Int) -> Double {
        switch count {
        case ...1: 0.084
        case 2: 0.10
        case ...4: 0.13
        case ...7: 0.16
        default: 0.19
        }
    }

    /// The narrowest tray `count` bodies can be thrown in without starting
    /// inside one another.
    private static func narrowestWidth(forBodies count: Int, aspect: Double) -> Double {
        let count = max(1, count)
        return (1...count).map { columns -> Double in
            let rows = (count + columns - 1) / columns
            // Mirrors the column count `Roll.makeWorld` derives from a width.
            let across = columns == 1 ? 0.05 : 0.037 + spacing * Double(columns)
            let along = (2 * margin + spacing * Double(rows - 1)) / max(1, aspect)
            return max(across, along)
        }.min()!
    }

    /// Tray width in metres for a view whose height is `aspect` times its
    /// width.
    ///
    /// The dice are always life-size, so their physics never changes. Making
    /// them `diceScale` times larger on screen means a tray that much
    /// narrower, seen from that much closer, down to the narrowest the pool
    /// can be thrown in.
    public static func width(forBodies count: Int, diceScale: Double = 1, aspect: Double = 1.4) -> Double {
        let scale = min(diceScaleRange.upperBound, max(diceScaleRange.lowerBound, diceScale))
        return max(standardWidth(forBodies: count) / scale, narrowestWidth(forBodies: count, aspect: aspect))
    }

    /// The largest scale that still changes anything for this pool.
    public static func largestDiceScale(forBodies count: Int, aspect: Double) -> Double {
        let fit = standardWidth(forBodies: count) / narrowestWidth(forBodies: count, aspect: aspect)
        return min(diceScaleRange.upperBound, max(diceScaleRange.lowerBound, fit))
    }

    /// Half extents (x, z) of the bed for a view whose height is `aspect` times
    /// its width.
    public static func half(forBodies count: Int, diceScale: Double = 1, aspect: Double) -> SIMD2<Double> {
        let w = width(forBodies: count, diceScale: diceScale, aspect: aspect)
        return SIMD2(w / 2, w * aspect / 2)
    }
}

public enum Roll {
    public static func specs(for dice: [DieKind], tunings: [DieKind: DieTuning]) -> [DieSpec] {
        dice.enumerated().flatMap { index, kind in
            kind.bodies.map { DieSpec(body: $0, tuning: tunings[kind] ?? .standard(for: kind), group: index) }
        }
    }

    /// Turns a sensed throw into the starting state of the simulation. Pure:
    /// the same parameters always produce the same world.
    public static func makeWorld(
        dice: [DieKind],
        tunings: [DieKind: DieTuning] = [:],
        throwing params: ThrowParameters,
        surface: SurfaceParams,
        half: SIMD2<Double>
    ) -> World {
        var rng = SeededRNG(seed: params.seed)
        let specs = specs(for: dice, tunings: tunings)

        var direction = params.direction
        if simd_length(direction) < 0.2 {
            let a = rng.unit() * 2 * .pi
            direction = SIMD2(cos(a), sin(a))
        }
        direction = simd_normalize(direction)
        let heading = atan2(direction.y, direction.x)
        let strength = min(1, max(0, params.strength))

        let spacing = Tray.spacing
        let margin = Tray.margin
        let count = specs.count
        let columns = max(1, min(count, Int((2 * half.x - 0.036) / spacing)))
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        let reach = SIMD2(
            max(0, half.x - margin - Double(columns - 1) * spacing / 2),
            max(0, half.y - margin - Double(rows - 1) * spacing / 2))
        // Start on the near side so the dice travel across the bed.
        let centre = SIMD2(-direction.x * reach.x * 0.6, -direction.y * reach.y * 0.6)

        var bodies: [RigidBody] = []
        for (i, spec) in specs.enumerated() {
            let column = i % columns, row = i / columns
            var x = centre.x + (Double(column) - Double(columns - 1) / 2) * spacing + rng.symmetric() * 0.003
            var z = centre.y + (Double(row) - Double(rows - 1) / 2) * spacing + rng.symmetric() * 0.003
            x = min(half.x - margin, max(-half.x + margin, x))
            z = min(half.y - margin, max(-half.y + margin, z))
            let y = 0.055 + rng.unit() * 0.03

            // The shake delivers an impulse, so a heavy die leaves slower.
            let massRatio = World.referenceMass / (spec.tuning.weight / 1000)
            let speed = (0.5 + 1.5 * strength) * pow(massRatio, 0.35) * rng.range(0.85, 1.15)
            let angle = heading + rng.symmetric() * 0.35
            let lift = min(1.0, (0.35 + 0.6 * strength) * pow(massRatio, 0.35) * rng.range(0.5, 1.05))
            let velocity = Vec3(cos(angle) * speed, lift, sin(angle) * speed)

            var axis = rng.unitVector()
            if simd_length(params.spin) > 0.2 { axis += 0.6 * simd_normalize(params.spin) }
            axis = simd_length(axis) > 1e-6 ? simd_normalize(axis) : Vec3(1, 0, 0)
            let spin = (16 + 44 * strength) * pow(massRatio, 0.2) * rng.range(0.7, 1.3)

            bodies.append(RigidBody(
                spec: spec,
                position: Vec3(x, y, z),
                orientation: rng.rotation(),
                velocity: velocity,
                angularVelocity: axis * spin))
        }
        return World(bodies: bodies, surface: surface, half: half, seed: rng.next())
    }

    /// Reads the settled world back into one result per die in the pool.
    public static func results(dice: [DieKind], world: World) -> [DieResult] {
        var out: [DieResult] = []
        var index = 0
        for kind in dice {
            let faces = kind.bodies.map { _ -> Int in
                defer { index += 1 }
                return world.bodies[index].readout.value
            }
            let value: Int
            switch kind {
            case .d10: value = faces[0] == 0 ? 10 : faces[0]
            case .d100:
                let n = faces[0] * 10 + faces[1]
                value = n == 0 ? 100 : n
            default: value = faces[0]
            }
            out.append(DieResult(kind: kind, value: value, faces: faces))
        }
        return out
    }
}
