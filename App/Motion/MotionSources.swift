import CoreMotion
import DiceCore
import Foundation
import QuartzCore

enum SourceKind: String {
    case airpods, phone, simulated

    var title: String {
        switch self {
        case .airpods: "AirPods"
        case .phone: "iPhone"
        case .simulated: "Simulated AirPods"
        }
    }

    var shortTitle: String { self == .simulated ? "Simulated" : title }

    var symbol: String {
        switch self {
        case .airpods: "airpodspro"
        case .phone: "iphone.gen3.radiowaves.left.and.right"
        case .simulated: "waveform.path"
        }
    }
}

enum SourceStatus: Equatable {
    case inactive
    /// Running, but no readings yet. For AirPods: none connected, in the case,
    /// or out of the ears while Automatic Ear Detection is on.
    case waiting
    case live
    case denied
    case unavailable
}

/// Something that produces a stream of motion readings on the main thread.
@MainActor
protocol MotionSource: AnyObject {
    var kind: SourceKind { get }
    var onSample: ((MotionSample) -> Void)? { get set }
    var onStatus: ((SourceStatus) -> Void)? { get set }
    func start()
    func stop()
}

extension MotionSample {
    init(_ m: CMDeviceMotion) {
        let q = m.attitude.quaternion
        self.init(
            timestamp: m.timestamp,
            userAcceleration: Vec3(m.userAcceleration.x, m.userAcceleration.y, m.userAcceleration.z),
            rotationRate: Vec3(m.rotationRate.x, m.rotationRate.y, m.rotationRate.z),
            gravity: Vec3(m.gravity.x, m.gravity.y, m.gravity.z),
            attitude: SIMD4(q.x, q.y, q.z, q.w))
    }
}

/// Motion from AirPods (Pro, Max, 3rd generation and later) or Beats with the
/// same sensors, through `CMHeadphoneMotionManager`.
@MainActor
final class HeadphoneMotionSource: NSObject, MotionSource, CMHeadphoneMotionManagerDelegate {
    let kind = SourceKind.airpods
    var onSample: ((MotionSample) -> Void)?
    var onStatus: ((SourceStatus) -> Void)?

    private let manager = CMHeadphoneMotionManager()

    static var isSupported: Bool { CMHeadphoneMotionManager().isDeviceMotionAvailable }

    func start() {
        guard manager.isDeviceMotionAvailable else {
            onStatus?(.unavailable)
            return
        }
        if CMHeadphoneMotionManager.authorizationStatus() == .denied {
            onStatus?(.denied)
            return
        }
        manager.delegate = self
        onStatus?(.waiting)
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let motion {
                    self.onStatus?(.live)
                    self.onSample?(MotionSample(motion))
                } else if error != nil, CMHeadphoneMotionManager.authorizationStatus() == .denied {
                    self.onStatus?(.denied)
                }
            }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        onStatus?(.inactive)
    }

    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in self.onStatus?(.live) }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor in self.onStatus?(.waiting) }
    }
}

/// The iPhone's own motion sensors: shake the phone to roll.
@MainActor
final class PhoneMotionSource: MotionSource {
    let kind = SourceKind.phone
    var onSample: ((MotionSample) -> Void)?
    var onStatus: ((SourceStatus) -> Void)?

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable else {
            onStatus?(.unavailable)
            return
        }
        manager.deviceMotionUpdateInterval = 1.0 / 50
        onStatus?(.waiting)
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            MainActor.assumeIsolated {
                guard let self, let motion else { return }
                self.onStatus?(.live)
                self.onSample?(MotionSample(motion))
            }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
        onStatus?(.inactive)
    }
}

/// Plays `MockAirPods` in real time, with the same Bluetooth batching and
/// lateness a real pair shows, so the app behaves the same without hardware.
@MainActor
final class SimulatedMotionSource: MotionSource {
    let kind = SourceKind.simulated
    var onSample: ((MotionSample) -> Void)?
    var onStatus: ((SourceStatus) -> Void)?

    private var pods = MockAirPods(seed: UInt64.random(in: .min ... .max))
    private var queue: [MockAirPods.Delivery] = []
    private var pending: [(MockAirPods.Gesture, Double)] = []
    private var timer: Timer?
    /// Sensor clock minus wall clock.
    private var offset = 0.0
    private var chunk: UInt64 = 0

    func start() {
        offset = pods.clock - CACurrentMediaTime()
        onStatus?(.live)
        timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        queue.removeAll()
        onStatus?(.inactive)
    }

    /// Queues a gesture to be "performed" by the simulated wearer.
    func perform(_ gesture: MockAirPods.Gesture, intensity: Double = 1) {
        pending.append((gesture, intensity))
    }

    private func tick() {
        var now = CACurrentMediaTime() + offset
        if now - pods.clock > 1 {
            // The app was suspended; pick up from the present rather than
            // replaying the gap.
            offset = pods.clock - CACurrentMediaTime()
            now = pods.clock
        }
        // Synthesize a little ahead of the present.
        while pods.clock < now + 0.15 {
            let samples: [MotionSample]
            if pending.isEmpty {
                samples = pods.rest(duration: 0.12)
            } else {
                let (gesture, intensity) = pending.removeFirst()
                samples = pods.gesture(gesture, intensity: intensity)
            }
            chunk &+= 1
            queue.append(contentsOf: MockAirPods.delivery(of: samples, seed: chunk))
        }
        while let first = queue.first, first.arrival <= now {
            queue.removeFirst()
            onSample?(first.sample)
        }
    }
}
