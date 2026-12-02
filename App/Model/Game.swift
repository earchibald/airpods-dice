import DiceCore
import Foundation
import Observation
import QuartzCore
import UIKit

struct RollRecord: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var results: [DieResult]
    var surface: SurfaceKind
    var source: String
    var seed: UInt64
    var strength: Double
    var shakeSeconds: Double
    var rollSeconds: Double

    var total: Int { results.reduce(0) { $0 + $1.value } }
}

/// Ties the motion stream, the roll detector, the physics and the scene
/// together.
@MainActor @Observable
final class Game {
    enum Phase { case idle, held, rolling, settled }

    let settings: AppSettings
    @ObservationIgnored let table = TableScene()
    @ObservationIgnored let feedback = Feedback()

    private(set) var phase = Phase.idle
    private(set) var results: [DieResult] = []
    private(set) var history: [RollRecord] = []
    private(set) var sourceKind = SourceKind.simulated
    private(set) var status = SourceStatus.inactive
    /// Smoothed motion energy, in the detector's units.
    private(set) var meter = 0.0
    private(set) var sampleRate = 0.0
    private(set) var lastSample: MotionSample?
    private(set) var lastThrow: ThrowParameters?
    private(set) var lastTrace: MotionTrace?

    var threshold: Double { RollDetector.Config(sensitivity: settings.sensitivity).startThreshold }

    @ObservationIgnored private var source: MotionSource?
    @ObservationIgnored private var detector = RollDetector()
    /// Feeds the meter; the detector keeps its own.
    @ObservationIgnored private var energy = MotionEnergy()
    @ObservationIgnored private var world: World?
    @ObservationIgnored private var rolling: [DieKind] = []
    @ObservationIgnored private var rollSource = ""
    @ObservationIgnored private var recent: [MotionSample] = []
    @ObservationIgnored private var shakeStartIndex = 0
    @ObservationIgnored private var heldLevel = 0.0
    @ObservationIgnored private var manualArmed = false
    @ObservationIgnored private var quietUntil = -Double.infinity
    @ObservationIgnored private var lastTimestamp = 0.0
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var linkTarget: LinkTarget?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0
    @ObservationIgnored private var pendingThrow: DispatchWorkItem?

    private static let historyKey = "history.v1"

    init(settings: AppSettings) {
        self.settings = settings
        if let data = UserDefaults.standard.data(forKey: Game.historyKey),
           let saved = try? JSONDecoder().decode([RollRecord].self, from: data) {
            history = saved
        }
        table.setSurface(settings.surface)
        table.setDiceScale(settings.diceScale)
        table.setPool(settings.pool) { settings.finish(for: $0) }
        applyFeedbackSettings()
    }

    // MARK: Lifecycle

    func start() {
        // Rolling is hands-free, so the screen must not dim or lock mid-game.
        UIApplication.shared.isIdleTimerDisabled = true
        feedback.prepare()
        configureSource()
        guard link == nil else { return }
        let target = LinkTarget { [weak self] dt in self?.frame(dt) }
        let link = CADisplayLink(target: target, selector: #selector(LinkTarget.step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        linkTarget = target
    }

    func stop() {
        UIApplication.shared.isIdleTimerDisabled = false
        source?.stop()
        source = nil
        link?.invalidate()
        link = nil
    }

    func applyFeedbackSettings() {
        feedback.soundOn = settings.sound
        feedback.hapticsOn = settings.haptics
    }

    /// Picks the motion source the settings ask for.
    func configureSource() {
        let wanted: SourceKind
        switch settings.source {
        case .auto: wanted = HeadphoneMotionSource.isSupported ? .airpods : .simulated
        case .airpods: wanted = .airpods
        case .phone: wanted = .phone
        case .simulated: wanted = .simulated
        }
        if let source, source.kind == wanted { return }
        source?.stop()
        let made: MotionSource
        switch wanted {
        case .airpods: made = HeadphoneMotionSource()
        case .phone: made = PhoneMotionSource()
        case .simulated: made = SimulatedMotionSource()
        }
        made.onSample = { [weak self] in self?.ingest($0) }
        made.onStatus = { [weak self] new in
            guard let self, self.status != new else { return }
            self.status = new
            if new != .live {
                self.meter = 0
                self.sampleRate = 0
            }
        }
        sourceKind = wanted
        status = .inactive
        // Each source has its own clock, so nothing timed carries over.
        quietUntil = -.infinity
        lastSample = nil
        recent.removeAll()
        shakeStartIndex = 0
        detector = RollDetector()
        energy = MotionEnergy()
        source = made
        made.start()
    }

    // MARK: Pool and table

    func poolChanged() {
        pendingThrow?.cancel()
        world = nil
        results = []
        phase = .idle
        detector.reset()
        table.setPool(settings.pool) { settings.finish(for: $0) }
    }

    func surfaceChanged() {
        table.setSurface(settings.surface)
    }

    /// Whether the dice are lying on the table, where they can be resized.
    var canResizeDice: Bool { phase == .idle || phase == .settled }

    /// The largest size that still makes this pool any bigger.
    var largestDiceScale: Double {
        Tray.largestDiceScale(forBodies: max(1, settings.bodyCount), aspect: table.aspect)
    }

    func diceScaleChanged() {
        if !canResizeDice {
            // The tray is about to change size under a roll in progress.
            pendingThrow?.cancel()
            world = nil
            results = []
            phase = .idle
            detector.reset()
            table.setDiceScale(settings.diceScale)
            table.showAtRest()
        } else if table.setDiceScale(settings.diceScale) {
            // Dice that have landed are gathered up still showing their roll.
            table.showAtRest(faces: phase == .settled ? results.flatMap(\.faces) : nil)
        }
    }

    // MARK: Motion

    private func ingest(_ sample: MotionSample) {
        if let previous = lastSample {
            let dt = sample.timestamp - previous.timestamp
            if dt > 0.001 && dt < 1 {
                sampleRate = sampleRate == 0 ? 1 / dt : sampleRate * 0.9 + 0.1 / dt
            }
        }
        lastSample = sample
        lastTimestamp = sample.timestamp
        meter = meter * 0.55 + energy.ingest(sample) * 0.45
        recent.append(sample)
        if recent.count > 600 {
            recent.removeFirst(200)
            shakeStartIndex = max(0, shakeStartIndex - 200)
        }

        guard phase != .rolling, sample.timestamp >= quietUntil, !settings.pool.isEmpty else { return }
        guard settings.rollOnMotion || manualArmed || phase == .held else { return }
        detector.config = RollDetector.Config(sensitivity: settings.sensitivity)
        for event in detector.ingest(sample) {
            switch event {
            case .began:
                shakeStartIndex = max(0, recent.count - 26)
                pickUp()
            case .shaking(let level):
                heldLevel = level
            case .thrown(let params):
                manualArmed = false
                let trace = MotionTrace(source: sourceKind.rawValue, samples: Array(recent[shakeStartIndex...]))
                throwDice(params, trace: trace, from: sourceKind.title)
            }
        }
    }

    private func pickUp() {
        guard phase != .held else { return }
        phase = .held
        results = []
        heldLevel = 0.3
        table.beginHold()
        feedback.pickUp()
    }

    /// Rolls without any real motion: a simulated wearer performs a gesture.
    func manualRoll() {
        guard phase == .idle || phase == .settled, !settings.pool.isEmpty else { return }
        let gestures: [MockAirPods.Gesture] = [.nod, .doubleNod, .headShake, .headShake, .headTilt, .handShake]
        let gesture = gestures.randomElement()!
        let intensity = Double.random(in: 1.0...1.5)

        if let simulated = source as? SimulatedMotionSource {
            // Plays out in real time through the same path AirPods use.
            // Scaled so it clears the threshold even at low sensitivity.
            manualArmed = true
            quietUntil = -.infinity
            simulated.perform(gesture, intensity: intensity * max(1, threshold / 0.25))
            return
        }

        // A real source is active, so run a private simulated wearer through
        // a private detector and throw with what it senses.
        var pods = MockAirPods(seed: UInt64.random(in: .min ... .max))
        let stream = pods.roll(gesture, intensity: intensity)
        var scratch = RollDetector(config: .init(sensitivity: 0.6))
        var params: ThrowParameters?
        for s in stream {
            for case .thrown(let p) in scratch.ingest(s) { params = p }
        }
        guard let params else { return }
        pickUp()
        heldLevel = 0.75
        let work = DispatchWorkItem { [weak self] in
            self?.throwDice(params, trace: MotionTrace(source: "simulated", samples: stream), from: "Roll button")
        }
        pendingThrow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func throwDice(_ params: ThrowParameters, trace: MotionTrace, from label: String) {
        guard phase == .held, !settings.pool.isEmpty else { return }
        rolling = settings.pool
        rollSource = label
        lastThrow = params
        lastTrace = trace
        let made = Roll.makeWorld(
            dice: rolling, tunings: settings.allTunings, throwing: params,
            surface: settings.surfaceParams, half: table.half)
        world = made
        table.beginThrow(made)
        phase = .rolling
    }

    // MARK: Frames

    private func frame(_ dt: Double) {
        switch phase {
        case .held:
            table.updateHeld(dt: dt, level: heldLevel)
        case .rolling:
            guard var w = world else { return }
            w.advance(by: dt * (settings.slowMotion ? 0.6 : 1))
            for event in w.events {
                feedback.impact(event, surface: settings.surface, isCoin: w.bodies[event.body].spec.body == .coin)
            }
            w.events.removeAll(keepingCapacity: true)
            table.sync(w, dt: dt)
            world = w
            if w.isSettled { finish(w) }
        case .idle, .settled:
            break
        }
    }

    private func finish(_ world: World) {
        results = Roll.results(dice: rolling, world: world)
        phase = .settled
        feedback.settled()
        detector.reset()
        // Let the head come to rest before the next shake can count.
        quietUntil = lastTimestamp + 0.8
        guard let thrown = lastThrow else { return }
        history.insert(RollRecord(
            date: Date(), results: results, surface: settings.surface, source: rollSource,
            seed: thrown.seed, strength: thrown.strength, shakeSeconds: thrown.duration, rollSeconds: world.time), at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: Game.historyKey)
        }
    }

    func clearHistory() {
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: Game.historyKey)
    }
}

/// `CADisplayLink` needs an Objective-C target.
private final class LinkTarget: NSObject {
    private let onFrame: @MainActor (Double) -> Void
    private var last: CFTimeInterval = 0

    init(_ onFrame: @escaping @MainActor (Double) -> Void) { self.onFrame = onFrame }

    @MainActor @objc func step(_ link: CADisplayLink) {
        let dt = last == 0 ? link.duration : link.timestamp - last
        last = link.timestamp
        onFrame(min(0.05, max(0, dt)))
    }
}
