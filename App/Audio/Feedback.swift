import AVFoundation
import DiceCore
import QuartzCore
import UIKit

/// Impact sounds, synthesised at launch, and haptic taps.
@MainActor
final class Feedback {
    var soundOn = true
    var hapticsOn = true

    private enum Sound: CaseIterable { case wood, stone, glass, cloth, leather, rubber, dice, coin }

    private struct Voice {
        let player: AVAudioPlayerNode
        let pitch: AVAudioUnitVarispeed
    }

    private let engine = AVAudioEngine()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private var voices: [Voice] = []
    private var buffers: [Sound: AVAudioPCMBuffer] = [:]
    private var nextVoice = 0
    private var lastSound: [Int: CFTimeInterval] = [:]
    private var lastHaptic: CFTimeInterval = 0
    private var ready = false

    private let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private let soft = UIImpactFeedbackGenerator(style: .soft)
    private let light = UIImpactFeedbackGenerator(style: .light)

    init() {
        for sound in Sound.allCases { buffers[sound] = synthesize(sound) }
        for _ in 0..<8 {
            let voice = Voice(player: AVAudioPlayerNode(), pitch: AVAudioUnitVarispeed())
            engine.attach(voice.player)
            engine.attach(voice.pitch)
            engine.connect(voice.player, to: voice.pitch, format: format)
            engine.connect(voice.pitch, to: engine.mainMixerNode, format: format)
            voices.append(voice)
        }
    }

    /// Starts audio. Safe to call again after an interruption.
    func prepare() {
        guard !engine.isRunning else { return }
        do {
            // Ambient: mixes with whatever is already playing and obeys the
            // silent switch.
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            voices.forEach { $0.player.play() }
            ready = true
        } catch {
            ready = false
        }
    }

    func pickUp() {
        if hapticsOn { light.impactOccurred(intensity: 0.7) }
    }

    func settled() {
        if hapticsOn { soft.impactOccurred(intensity: 1) }
    }

    func impact(_ event: ImpactEvent, surface: SurfaceKind, isCoin: Bool) {
        let now = CACurrentMediaTime()
        let loudness = min(1, max(0, (event.speed - 0.1) / 1.5))
        guard loudness > 0.02 else { return }
        let heft = pow(event.mass / World.referenceMass, 0.3)

        if hapticsOn, now - lastHaptic > 0.035 {
            lastHaptic = now
            let soften = event.target == .floor && [.felt, .craps, .velvet, .neoprene].contains(surface)
            (soften ? soft : rigid).impactOccurred(intensity: min(1, 0.25 + loudness * heft))
        }

        guard soundOn, ready, engine.isRunning else { return }
        if let last = lastSound[event.body], now - last < 0.03 { return }
        lastSound[event.body] = now

        let sound: Sound
        switch event.target {
        case .die: sound = .dice
        case .wall: sound = surface == .craps || surface == .neoprene ? .rubber : .wood
        case .floor:
            switch surface {
            case .hardwood: sound = .wood
            case .marble: sound = .stone
            case .glass: sound = .glass
            case .felt, .craps, .velvet: sound = .cloth
            case .leather: sound = .leather
            case .neoprene: sound = .rubber
            }
        }
        play(sound, volume: Float(pow(loudness, 0.8) * min(1.4, heft)), rate: Float(pow(World.referenceMass / event.mass, 0.15)))
        // A coin rings on anything hard.
        if isCoin, event.target != .die, [.wood, .stone, .glass].contains(sound) {
            play(.coin, volume: Float(loudness * 0.6), rate: 1)
        }
    }

    private func play(_ sound: Sound, volume: Float, rate: Float) {
        guard let buffer = buffers[sound] else { return }
        let voice = voices[nextVoice]
        nextVoice = (nextVoice + 1) % voices.count
        voice.pitch.rate = rate * Float.random(in: 0.93...1.07)
        voice.player.volume = min(1, volume)
        voice.player.scheduleBuffer(buffer, at: nil, options: .interrupts)
        if !voice.player.isPlaying { voice.player.play() }
    }

    // MARK: Synthesis

    /// Each impact is a handful of decaying resonances plus a short burst of
    /// noise for the initial click.
    private func synthesize(_ sound: Sound) -> AVAudioPCMBuffer {
        // (frequency Hz, decay seconds, level)
        let modes: [(Double, Double, Double)]
        let noise: (level: Double, decay: Double, lowpass: Double)
        let length: Double
        switch sound {
        case .wood:
            modes = [(430, 0.035, 1.0), (910, 0.028, 0.7), (2150, 0.015, 0.45), (3900, 0.008, 0.25)]
            noise = (0.5, 0.004, 0.6)
            length = 0.16
        case .stone:
            modes = [(1650, 0.018, 1.0), (3100, 0.014, 0.8), (5200, 0.009, 0.5)]
            noise = (0.7, 0.003, 0.9)
            length = 0.10
        case .glass:
            modes = [(2450, 0.045, 1.0), (4150, 0.035, 0.7), (6800, 0.022, 0.5)]
            noise = (0.5, 0.002, 1.0)
            length = 0.20
        case .cloth:
            modes = [(140, 0.045, 1.0), (265, 0.030, 0.55)]
            noise = (0.35, 0.012, 0.08)
            length = 0.18
        case .leather:
            modes = [(210, 0.040, 1.0), (480, 0.025, 0.5)]
            noise = (0.4, 0.008, 0.15)
            length = 0.16
        case .rubber:
            modes = [(170, 0.050, 1.0), (340, 0.030, 0.4)]
            noise = (0.25, 0.010, 0.10)
            length = 0.18
        case .dice:
            modes = [(3050, 0.010, 1.0), (4700, 0.008, 0.7), (7200, 0.005, 0.4)]
            noise = (0.6, 0.002, 1.0)
            length = 0.06
        case .coin:
            modes = [(4200, 0.16, 1.0), (6150, 0.12, 0.6), (9300, 0.08, 0.35)]
            noise = (0.1, 0.002, 1.0)
            length = 0.5
        }

        let rate = format.sampleRate
        let frames = AVAudioFrameCount(length * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let out = buffer.floatChannelData![0]
        var filtered = 0.0
        var peak = 0.0
        var samples = [Double](repeating: 0, count: Int(frames))
        var rng = SeededRNG(seed: UInt64(Sound.allCases.firstIndex(of: sound)!) + 1)
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            var v = 0.0
            for (f, decay, level) in modes {
                v += level * sin(2 * .pi * f * t) * exp(-t / decay)
            }
            filtered += noise.lowpass * (rng.symmetric() - filtered)
            v += noise.level * filtered * exp(-t / noise.decay) * 3
            // Half-millisecond attack so the start does not click.
            v *= min(1, t / 0.0005)
            samples[i] = v
            peak = max(peak, abs(v))
        }
        for i in 0..<Int(frames) { out[i] = Float(samples[i] / max(peak, 1e-9) * 0.8) }
        return buffer
    }
}
