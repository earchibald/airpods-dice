import Foundation

/// Physical behaviour of the thing the dice land on.
public struct SurfaceParams: Codable, Sendable, Equatable {
    /// Fraction of impact speed the bed returns (0 dead … 1 lively).
    public var restitution: Double
    /// Same, for the tray walls.
    public var wallRestitution: Double
    /// Sliding friction coefficient of the bed.
    public var friction: Double
    /// How quickly the bed bleeds off rolling and spinning.
    public var rollingResistance: Double
    /// Irregularity of the bed: each bounce leaves at a slightly random angle
    /// (radians of tilt, one standard deviation).
    public var roughness: Double
    /// Same, for the walls.
    public var wallRoughness: Double
    /// 0 for rigid, 1 for plush. Heavy dice sink into soft beds: they bounce
    /// less and stop sooner than light ones.
    public var softness: Double

    public init(
        restitution: Double, wallRestitution: Double, friction: Double, rollingResistance: Double,
        roughness: Double, wallRoughness: Double, softness: Double
    ) {
        self.restitution = restitution
        self.wallRestitution = wallRestitution
        self.friction = friction
        self.rollingResistance = rollingResistance
        self.roughness = roughness
        self.wallRoughness = wallRoughness
        self.softness = softness
    }
}

public enum SurfaceKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case hardwood, marble, glass, felt, craps, velvet, leather, neoprene

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .hardwood: "Hardwood table"
        case .marble: "Marble slab"
        case .glass: "Glass top"
        case .felt: "Card-table felt"
        case .craps: "Craps table"
        case .velvet: "Velvet cloth"
        case .leather: "Leather tray"
        case .neoprene: "Neoprene mat"
        }
    }

    public var blurb: String {
        switch self {
        case .hardwood: "Lively and loud. Dice skip and chatter."
        case .marble: "Hard and slick. Long slides, crisp bounces."
        case .glass: "The bounciest and slipperiest bed."
        case .felt: "Soft landing, quick stop."
        case .craps: "Felt bed with rubber pyramid walls that kick dice back at odd angles."
        case .velvet: "Plush. Dice land and stay."
        case .leather: "Padded tray with a firm, quiet bounce."
        case .neoprene: "Grippy rubber. Dice bite and tumble rather than slide."
        }
    }

    public var preset: SurfaceParams {
        switch self {
        case .hardwood:
            SurfaceParams(restitution: 0.82, wallRestitution: 0.75, friction: 0.36, rollingResistance: 0.6,
                          roughness: 0.020, wallRoughness: 0.02, softness: 0)
        case .marble:
            SurfaceParams(restitution: 0.88, wallRestitution: 0.80, friction: 0.24, rollingResistance: 0.4,
                          roughness: 0.008, wallRoughness: 0.01, softness: 0)
        case .glass:
            SurfaceParams(restitution: 0.94, wallRestitution: 0.85, friction: 0.16, rollingResistance: 0.25,
                          roughness: 0.003, wallRoughness: 0.01, softness: 0)
        case .felt:
            SurfaceParams(restitution: 0.50, wallRestitution: 0.60, friction: 0.62, rollingResistance: 3.0,
                          roughness: 0.035, wallRoughness: 0.03, softness: 0.6)
        case .craps:
            SurfaceParams(restitution: 0.55, wallRestitution: 0.92, friction: 0.55, rollingResistance: 2.5,
                          roughness: 0.030, wallRoughness: 0.35, softness: 0.5)
        case .velvet:
            SurfaceParams(restitution: 0.34, wallRestitution: 0.45, friction: 0.78, rollingResistance: 5.0,
                          roughness: 0.050, wallRoughness: 0.04, softness: 1.0)
        case .leather:
            SurfaceParams(restitution: 0.60, wallRestitution: 0.55, friction: 0.50, rollingResistance: 2.0,
                          roughness: 0.025, wallRoughness: 0.03, softness: 0.4)
        case .neoprene:
            SurfaceParams(restitution: 0.66, wallRestitution: 0.60, friction: 0.95, rollingResistance: 4.0,
                          roughness: 0.015, wallRoughness: 0.02, softness: 0.7)
        }
    }
}

/// Per-die physical tuning the player can change.
public struct DieTuning: Codable, Sendable, Equatable {
    /// Mass in grams.
    public var weight: Double
    /// How springy the die's own material is (0 lead … 1 super-ball).
    public var bounciness: Double

    public init(weight: Double, bounciness: Double) {
        self.weight = weight
        self.bounciness = bounciness
    }

    public static let weightRange = 1.0...30.0
    public static let bouncinessRange = 0.05...0.95

    public static func standard(for kind: DieKind) -> DieTuning {
        switch kind {
        case .d2: DieTuning(weight: 6.0, bounciness: 0.55)
        case .d4: DieTuning(weight: 3.0, bounciness: 0.65)
        case .d6: DieTuning(weight: 4.5, bounciness: 0.65)
        case .d8: DieTuning(weight: 3.5, bounciness: 0.65)
        case .d10: DieTuning(weight: 4.0, bounciness: 0.65)
        case .d12: DieTuning(weight: 5.5, bounciness: 0.65)
        case .d20: DieTuning(weight: 6.5, bounciness: 0.65)
        case .d100: DieTuning(weight: 4.0, bounciness: 0.65)
        }
    }
}

/// One physical body to simulate.
public struct DieSpec: Sendable, Equatable {
    public var body: BodyKind
    public var tuning: DieTuning
    /// Index of the logical die this body belongs to (a d100 owns two bodies).
    public var group: Int

    public init(body: BodyKind, tuning: DieTuning, group: Int) {
        self.body = body
        self.tuning = tuning
        self.group = group
    }
}
