import DiceCore
import SwiftUI

@main
struct PodDiceApp: App {
    @State private var settings: AppSettings
    @State private var game: Game
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
        Demo.apply(to: settings)
        _settings = State(initialValue: settings)
        _game = State(initialValue: Game(settings: settings))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(settings)
                .environment(game)
                .preferredColorScheme(.dark)
                .tint(.brand)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { game.start() } else if phase == .background { game.stop() }
                }
        }
    }
}

/// Launch arguments for screenshots and automated runs, e.g.
/// `-demoPool d20,d6,d6 -demoSurface craps -demoRoll 1 -demoScreen settings`.
/// `-demoSize 1.4` sets the dice size at launch and `-demoResize 0.8` changes
/// it once the demo roll has had time to settle.
@MainActor
enum Demo {
    private static var defaults: UserDefaults { .standard }

    static var screen: String? { defaults.string(forKey: "demoScreen") }
    static var rollAfter: Double? {
        let value = defaults.double(forKey: "demoRoll")
        return value > 0 ? value : nil
    }

    static var resizeTo: Double? {
        let value = defaults.double(forKey: "demoResize")
        return value > 0 ? value : nil
    }

    static func apply(to settings: AppSettings) {
        if let pool = defaults.string(forKey: "demoPool") {
            let dice = pool.split(separator: ",").compactMap { DieKind(rawValue: String($0)) }
            if !dice.isEmpty { settings.pool = dice }
        }
        if let surface = defaults.string(forKey: "demoSurface").flatMap(SurfaceKind.init(rawValue:)) {
            settings.surface = surface
        }
        let size = defaults.double(forKey: "demoSize")
        if size > 0 { settings.diceScale = size }
    }
}
