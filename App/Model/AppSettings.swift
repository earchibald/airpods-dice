import DiceCore
import Foundation
import Observation
import UIKit

/// Colour and material of a die.
enum DieFinish: String, Codable, CaseIterable, Identifiable {
    case ivory, ruby, sapphire, emerald, turquoise, obsidian, amethyst, amber, gold, steel

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var body: UIColor {
        switch self {
        case .ivory: UIColor(red: 0.95, green: 0.92, blue: 0.84, alpha: 1)
        case .ruby: UIColor(red: 0.72, green: 0.07, blue: 0.16, alpha: 1)
        case .sapphire: UIColor(red: 0.09, green: 0.27, blue: 0.66, alpha: 1)
        case .emerald: UIColor(red: 0.05, green: 0.47, blue: 0.30, alpha: 1)
        case .turquoise: UIColor(red: 0.04, green: 0.58, blue: 0.66, alpha: 1)
        case .obsidian: UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        case .amethyst: UIColor(red: 0.42, green: 0.24, blue: 0.64, alpha: 1)
        case .amber: UIColor(red: 0.90, green: 0.53, blue: 0.10, alpha: 1)
        case .gold: UIColor(red: 0.86, green: 0.66, blue: 0.24, alpha: 1)
        case .steel: UIColor(red: 0.72, green: 0.74, blue: 0.78, alpha: 1)
        }
    }

    var ink: UIColor {
        switch self {
        case .ivory: UIColor(red: 0.10, green: 0.10, blue: 0.12, alpha: 1)
        case .ruby, .sapphire, .amethyst, .turquoise: UIColor(white: 0.98, alpha: 1)
        case .emerald: UIColor(red: 0.98, green: 0.92, blue: 0.70, alpha: 1)
        case .obsidian: UIColor(red: 0.93, green: 0.78, blue: 0.40, alpha: 1)
        case .amber: UIColor(red: 0.18, green: 0.08, blue: 0.0, alpha: 1)
        case .gold: UIColor(red: 0.26, green: 0.16, blue: 0.02, alpha: 1)
        case .steel: UIColor(red: 0.06, green: 0.08, blue: 0.10, alpha: 1)
        }
    }

    var isMetal: Bool { self == .gold || self == .steel }

    static func standard(for kind: DieKind) -> DieFinish {
        switch kind {
        case .d2: .gold
        case .d4: .amber
        case .d6: .ivory
        case .d8: .sapphire
        case .d10: .amethyst
        case .d12: .turquoise
        case .d20: .ruby
        case .d100: .obsidian
        }
    }
}

enum SourcePreference: String, Codable, CaseIterable, Identifiable {
    case auto, airpods, phone, simulated

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Automatic"
        case .airpods: "AirPods"
        case .phone: "This iPhone"
        case .simulated: "Simulated AirPods"
        }
    }
}

/// Everything the player can change, saved between launches.
@MainActor @Observable
final class AppSettings {
    var pool: [DieKind] { didSet { save() } }
    var surface: SurfaceKind { didSet { save() } }
    var surfaceOverrides: [SurfaceKind: SurfaceParams] { didSet { save() } }
    var tunings: [DieKind: DieTuning] { didSet { save() } }
    var finishes: [DieKind: DieFinish] { didSet { save() } }
    /// How large the dice are drawn, as a multiple of standard.
    var diceScale: Double { didSet { save() } }
    var source: SourcePreference { didSet { save() } }
    var sensitivity: Double { didSet { save() } }
    var rollOnMotion: Bool { didSet { save() } }
    var slowMotion: Bool { didSet { save() } }
    var sound: Bool { didSet { save() } }
    var haptics: Bool { didSet { save() } }

    private struct Stored: Codable {
        var pool: [DieKind] = [.d20]
        var surface = SurfaceKind.felt
        var surfaceOverrides: [String: SurfaceParams] = [:]
        var tunings: [String: DieTuning] = [:]
        var finishes: [String: DieFinish] = [:]
        /// Optional so settings saved before it existed still load.
        var diceScale: Double?
        var source = SourcePreference.auto
        var sensitivity = 0.5
        var rollOnMotion = true
        var slowMotion = true
        var sound = true
        var haptics = true
    }

    private static let key = "settings.v1"
    private let defaults: UserDefaults
    private var loading = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var stored = Stored()
        if let data = defaults.data(forKey: AppSettings.key),
           let decoded = try? JSONDecoder().decode(Stored.self, from: data) {
            stored = decoded
        }
        pool = stored.pool
        surface = stored.surface
        surfaceOverrides = Dictionary(uniqueKeysWithValues: stored.surfaceOverrides.compactMap { k, v in
            SurfaceKind(rawValue: k).map { ($0, v) }
        })
        tunings = Dictionary(uniqueKeysWithValues: stored.tunings.compactMap { k, v in
            DieKind(rawValue: k).map { ($0, v) }
        })
        finishes = Dictionary(uniqueKeysWithValues: stored.finishes.compactMap { k, v in
            DieKind(rawValue: k).map { ($0, v) }
        })
        diceScale = min(Tray.diceScaleRange.upperBound, max(Tray.diceScaleRange.lowerBound, stored.diceScale ?? 1))
        source = stored.source
        sensitivity = stored.sensitivity
        rollOnMotion = stored.rollOnMotion
        slowMotion = stored.slowMotion
        sound = stored.sound
        haptics = stored.haptics
        loading = false
    }

    private func save() {
        guard !loading else { return }
        let stored = Stored(
            pool: pool, surface: surface,
            surfaceOverrides: Dictionary(uniqueKeysWithValues: surfaceOverrides.map { ($0.rawValue, $1) }),
            tunings: Dictionary(uniqueKeysWithValues: tunings.map { ($0.rawValue, $1) }),
            finishes: Dictionary(uniqueKeysWithValues: finishes.map { ($0.rawValue, $1) }),
            diceScale: diceScale,
            source: source, sensitivity: sensitivity, rollOnMotion: rollOnMotion,
            slowMotion: slowMotion, sound: sound, haptics: haptics)
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: AppSettings.key)
        }
    }

    // MARK: Derived

    var surfaceParams: SurfaceParams { params(for: surface) }

    func params(for kind: SurfaceKind) -> SurfaceParams { surfaceOverrides[kind] ?? kind.preset }
    func tuning(for kind: DieKind) -> DieTuning { tunings[kind] ?? .standard(for: kind) }
    func finish(for kind: DieKind) -> DieFinish { finishes[kind] ?? .standard(for: kind) }

    var allTunings: [DieKind: DieTuning] {
        Dictionary(uniqueKeysWithValues: DieKind.allCases.map { ($0, tuning(for: $0)) })
    }

    var bodyCount: Int { pool.reduce(0) { $0 + $1.bodies.count } }

    func canAdd(_ kind: DieKind) -> Bool { bodyCount + kind.bodies.count <= Tray.maxBodies }
}
