import Foundation
import Testing
import simd

@testable import DiceCore

// MARK: - Helpers

private let half = Tray.half(forBodies: 1, aspect: 1.4)

private func throwParams(_ seed: UInt64, strength: Double = 0.5) -> ThrowParameters {
    ThrowParameters(seed: seed, strength: strength, direction: .zero, spin: .zero, duration: 0.5, sampleCount: 12)
}

private func settle(_ dice: [DieKind], seed: UInt64, surface: SurfaceKind = .hardwood,
                    strength: Double = 0.5, tunings: [DieKind: DieTuning] = [:]) -> World {
    let bodies = dice.reduce(0) { $0 + $1.bodies.count }
    var world = Roll.makeWorld(
        dice: dice, tunings: tunings, throwing: throwParams(seed, strength: strength),
        surface: surface.preset, half: Tray.half(forBodies: bodies, aspect: 1.4))
    world.runUntilSettled()
    return world
}

/// Feeds a stream through a detector and returns the throws it produced.
private func throwsDetected(in samples: [MotionSample], sensitivity: Double = 0.5) -> [ThrowParameters] {
    var detector = RollDetector(config: .init(sensitivity: sensitivity))
    var out: [ThrowParameters] = []
    for s in samples {
        for case .thrown(let p) in detector.ingest(s) { out.append(p) }
    }
    return out
}

/// What a hard shake does to real AirPods. From `start` on, the fusion's idea
/// of "down" is wrong by `error` radians and creeps back over `recovery`
/// seconds, and from `landing` on the pod lies in a new orientation. What the
/// sensors measured is untouched: only the split of it into gravity and user
/// acceleration is wrong.
private func withLostAttitude(_ samples: [MotionSample], from start: TimeInterval, landing: TimeInterval,
                              error: Double = 1.2, recovery: Double = 3) -> [MotionSample] {
    let turned = Quat(angle: 1.9, axis: simd_normalize(Vec3(0.2, 0.9, -0.4)))
    return samples.map { s in
        guard s.timestamp >= start else { return s }
        var out = s
        if s.timestamp >= landing {
            out.userAcceleration = turned.act(s.userAcceleration)
            out.rotationRate = turned.act(s.rotationRate)
            out.gravity = turned.act(s.gravity)
        }
        let measured = out.measuredAcceleration
        let angle = error * exp(-(s.timestamp - start) / recovery)
        let axis = simd_normalize(simd_cross(out.gravity, Vec3(0.6, -0.5, 0.3)))
        out.gravity = Quat(angle: angle, axis: axis).act(out.gravity)
        out.userAcceleration = measured - out.gravity
        return out
    }
}

// MARK: - Geometry

@Suite struct ShapeTests {
    @Test(arguments: [
        (BodyKind.d4, 4, 4), (.d6, 8, 6), (.d8, 6, 8), (.d10, 12, 10), (.d10tens, 12, 10),
        (.d12, 20, 12), (.d20, 12, 20), (.coin, 72, 50),
    ])
    func counts(kind: BodyKind, vertices: Int, faces: Int) {
        let shape = DieShape.shape(for: kind)
        #expect(shape.vertices.count == vertices)
        #expect(shape.faces.count == faces)
    }

    @Test(arguments: BodyKind.allCases)
    func facesArePlanarOutwardAndClosed(kind: BodyKind) {
        let shape = DieShape.shape(for: kind)
        var edgeUse: [String: Int] = [:]
        for face in shape.faces {
            #expect(simd_dot(face.normal, face.centroid) > 0)
            #expect(abs(simd_dot(face.up, face.normal)) < 1e-9)
            for (k, i) in face.indices.enumerated() {
                #expect(abs(simd_dot(shape.vertices[i] - face.centroid, face.normal)) < 1e-9)
                let j = face.indices[(k + 1) % face.indices.count]
                edgeUse["\(min(i, j))-\(max(i, j))", default: 0] += 1
                // Counter-clockwise from outside.
                let turn = simd_cross(shape.vertices[i] - face.centroid, shape.vertices[j] - face.centroid)
                #expect(simd_dot(turn, face.normal) > 0)
            }
        }
        // Every edge is shared by exactly two faces: the surface is watertight.
        #expect(edgeUse.values.allSatisfy { $0 == 2 })
    }

    @Test(arguments: BodyKind.allCases)
    func centreOfMassIsAtOrigin(kind: BodyKind) {
        let shape = DieShape.shape(for: kind)
        let mean = shape.vertices.reduce(Vec3.zero, +) / Double(shape.vertices.count)
        #expect(simd_length(mean) < 1e-9)
        #expect(shape.volume > 0)
    }

    @Test func cubeInertiaMatchesClosedForm() {
        let shape = DieShape.shape(for: .d6)
        let edge = 0.018
        #expect(abs(shape.volume - edge * edge * edge) < 1e-12)
        let expected = edge * edge / 6
        for i in 0..<3 {
            for j in 0..<3 {
                #expect(abs(shape.inertiaPerMass[i][j] - (i == j ? expected : 0)) < 1e-12)
            }
        }
    }

    @Test func coinInertiaMatchesCylinder() {
        let shape = DieShape.shape(for: .coin)
        let r = DieShape.coinRadius, h = DieShape.coinHalfThickness * 2
        // A chamfered 24-gon is a little less than a cylinder.
        #expect((0.85...1.0).contains(shape.inertiaPerMass[1][1] / (r * r / 2)))
        #expect((0.85...1.0).contains(shape.inertiaPerMass[0][0] / ((3 * r * r + h * h) / 12)))
    }

    @Test(arguments: [(BodyKind.d6, 7), (.d8, 9), (.d12, 13), (.d20, 21), (.d10, 9), (.d10tens, 9)])
    func oppositeFacesSum(kind: BodyKind, sum: Int) {
        let shape = DieShape.shape(for: kind)
        for face in shape.faces {
            let other = shape.faces.first { simd_dot($0.normal, face.normal) < -0.999 }
            #expect(face.value! + other!.value! == sum)
        }
    }

    @Test(arguments: [
        (BodyKind.d4, Array(1...4)), (.d6, Array(1...6)), (.d8, Array(1...8)), (.d10, Array(0...9)),
        (.d12, Array(1...12)), (.d20, Array(1...20)), (.coin, [1, 2]),
    ])
    func readoutsCoverEveryValueOnce(kind: BodyKind, values: [Int]) {
        #expect(DieShape.shape(for: kind).readouts.map(\.value).sorted() == values)
    }

    @Test func readoutPicksTheUpwardFace() {
        let shape = DieShape.shape(for: .d20)
        for r in shape.readouts {
            let q = Quat(from: r.direction, to: Vec3(0, 1, 0))
            let read = shape.readout(orientation: q)
            #expect(read.value == r.value)
            #expect(read.alignment > 0.999999)
        }
    }
}

// MARK: - Physics

@Suite struct PhysicsTests {
    @Test func sameThrowGivesSameRoll() {
        let a = settle([.d20, .d6, .d6], seed: 42)
        let b = settle([.d20, .d6, .d6], seed: 42)
        #expect(a.time == b.time)
        for (x, y) in zip(a.bodies, b.bodies) {
            #expect(x.position == y.position)
            #expect(x.orientation.vector == y.orientation.vector)
        }
    }

    @Test func differentSeedsGiveDifferentRolls() {
        let rolls = (0..<40).map { settle([.d20], seed: $0).bodies[0].readout.value }
        #expect(Set(rolls).count > 10)
    }

    @Test(arguments: SurfaceKind.allCases)
    func everyDieSettlesFlatInsideTheTray(surface: SurfaceKind) {
        var worst = 0.0
        var limited = 0
        for kind in DieKind.allCases {
            for seed in 0..<40 {
                let strength = Double(seed % 5) / 4
                let world = settle([kind], seed: UInt64(seed) &* 7919 &+ 13, surface: surface, strength: strength)
                worst = max(worst, world.time)
                if world.hitTimeLimit { limited += 1 }
                for body in world.bodies {
                    #expect(body.readout.alignment > 0.985, "\(kind) on \(surface) seed \(seed)")
                    #expect(abs(body.position.x) < world.half.x)
                    #expect(abs(body.position.z) < world.half.y)
                    #expect(body.position.y > 0 && body.position.y < 0.03)
                }
            }
        }
        #expect(limited == 0)
        #expect(worst < 12)
    }

    @Test func fullPoolSettlesWithoutOverlap() {
        let pool: [DieKind] = [.d100, .d20, .d12, .d8, .d6, .d6, .d4, .d2]
        for seed in 0..<25 {
            let world = settle(pool, seed: UInt64(seed) &* 104_729, strength: 0.8)
            #expect(!world.hitTimeLimit)
            for i in world.bodies.indices {
                for j in world.bodies.indices where j > i {
                    if let hit = World.separatingAxis(world.bodies[i], world.bodies[j]) {
                        #expect(hit.depth < 0.0012, "bodies \(i) and \(j) overlap by \(hit.depth)")
                    }
                }
            }
        }
    }

    @Test func standardTraysAreUnchangedByTheSizeSetting() {
        let widths = (1...10).map { Tray.width(forBodies: $0) }
        #expect(widths == [0.084, 0.10, 0.13, 0.13, 0.16, 0.16, 0.16, 0.19, 0.19, 0.19])
    }

    @Test func biggerDiceMeanANarrowerTrayThatStillHoldsThePool() {
        for count in 1...Tray.maxBodies {
            for aspect in [1.0, 1.2, 1.4, 2.0] {
                var last = Double.infinity
                for step in 0...20 {
                    let scale = 0.6 + 0.05 * Double(step)
                    let width = Tray.width(forBodies: count, diceScale: scale, aspect: aspect)
                    #expect(width <= last)
                    last = width

                    // Thrown from a grid, so no die starts inside another or a wall.
                    let half = Tray.half(forBodies: count, diceScale: scale, aspect: aspect)
                    let world = Roll.makeWorld(
                        dice: Array(repeating: .d6, count: count), throwing: throwParams(UInt64(step)),
                        surface: SurfaceKind.felt.preset, half: half)
                    for (i, a) in world.bodies.enumerated() {
                        #expect(abs(a.position.x) <= half.x - 0.0199 && abs(a.position.z) <= half.y - 0.0199,
                                "\(count) bodies at \(scale), aspect \(aspect): one starts in a wall")
                        for b in world.bodies[(i + 1)...] {
                            let apart = simd_length(SIMD2(a.position.x - b.position.x, a.position.z - b.position.z))
                            #expect(apart > 0.033, "\(count) bodies at \(scale), aspect \(aspect): \(apart) m apart")
                        }
                    }
                }
                // Past the largest useful size the tray stops shrinking.
                let largest = Tray.largestDiceScale(forBodies: count, aspect: aspect)
                #expect(abs(Tray.width(forBodies: count, diceScale: largest, aspect: aspect)
                    - Tray.width(forBodies: count, diceScale: 1.6, aspect: aspect)) < 1e-9)
            }
        }
    }

    @Test func aFullPoolAtItsLargestSettlesWithoutOverlap() {
        let pool: [DieKind] = [.d100, .d20, .d12, .d8, .d6, .d6, .d4, .d2, .d10]
        let half = Tray.half(forBodies: 10, diceScale: 1.6, aspect: 1.4)
        #expect(half.x < Tray.half(forBodies: 10, aspect: 1.4).x)
        for seed in 0..<25 {
            var world = Roll.makeWorld(
                dice: pool, throwing: throwParams(UInt64(seed) &* 7919, strength: 0.8),
                surface: SurfaceKind.hardwood.preset, half: half)
            world.runUntilSettled()
            #expect(!world.hitTimeLimit)
            for i in world.bodies.indices {
                for j in world.bodies.indices where j > i {
                    if let hit = World.separatingAxis(world.bodies[i], world.bodies[j]) {
                        #expect(hit.depth < 0.0012, "bodies \(i) and \(j) overlap by \(hit.depth)")
                    }
                }
            }
        }
    }

    /// Height of the first rebound after a flat drop from 8 cm.
    private func reboundHeight(surface: SurfaceParams, tuning: DieTuning) -> Double {
        let body = RigidBody(
            spec: DieSpec(body: .d6, tuning: tuning, group: 0),
            position: Vec3(0, 0.08, 0), orientation: Quat(ix: 0, iy: 0, iz: 0, r: 1),
            velocity: .zero, angularVelocity: .zero)
        var flat = surface
        flat.roughness = 0
        var world = World(bodies: [body], surface: flat, half: half, seed: 1)
        var landed = false
        var peak = 0.0
        for _ in 0..<3000 {
            world.step()
            let v = world.bodies[0].velocity.y
            if !landed && v > 0 { landed = true }
            if landed {
                peak = max(peak, world.bodies[0].position.y)
                if v < 0 { break }
            }
        }
        return peak
    }

    @Test func harderBedsBounceHigher() {
        let tuning = DieTuning.standard(for: .d6)
        let heights = [SurfaceKind.velvet, .felt, .hardwood, .glass].map {
            reboundHeight(surface: $0.preset, tuning: tuning)
        }
        #expect(heights == heights.sorted())
        #expect(heights.last! > heights.first! * 1.5)
    }

    @Test func bouncierDiceBounceHigher() {
        let low = reboundHeight(surface: SurfaceKind.hardwood.preset, tuning: DieTuning(weight: 4.5, bounciness: 0.2))
        let high = reboundHeight(surface: SurfaceKind.hardwood.preset, tuning: DieTuning(weight: 4.5, bounciness: 0.9))
        #expect(high > low * 1.3)
    }

    @Test func heavyDiceSinkIntoSoftBedsButNotHardOnes() {
        let light = DieTuning(weight: 2, bounciness: 0.65), heavy = DieTuning(weight: 25, bounciness: 0.65)
        let velvet = SurfaceKind.velvet.preset, marble = SurfaceKind.marble.preset
        #expect(reboundHeight(surface: velvet, tuning: heavy) < reboundHeight(surface: velvet, tuning: light))
        #expect(abs(reboundHeight(surface: marble, tuning: heavy) - reboundHeight(surface: marble, tuning: light)) < 1e-9)
    }

    @Test func heavyDiceLeaveTheHandSlower() {
        let p = throwParams(9, strength: 0.7)
        func speed(_ weight: Double) -> Double {
            let world = Roll.makeWorld(
                dice: [.d6], tunings: [.d6: DieTuning(weight: weight, bounciness: 0.65)],
                throwing: p, surface: SurfaceKind.felt.preset, half: half)
            return simd_length(world.bodies[0].velocity)
        }
        #expect(speed(25) < speed(4.5))
        #expect(speed(4.5) < speed(1.5))
    }

    @Test func softBedsStopDiceSooner() {
        func meanTime(_ surface: SurfaceKind) -> Double {
            (0..<60).map { settle([.d6], seed: $0, surface: surface, strength: 0.7).time }.reduce(0, +) / 60
        }
        #expect(meanTime(.velvet) < meanTime(.hardwood))
        #expect(meanTime(.hardwood) < meanTime(.glass))
    }

    @Test func impactsAreReported() {
        var world = Roll.makeWorld(dice: [.d6], throwing: throwParams(3, strength: 0.8),
                                   surface: SurfaceKind.hardwood.preset, half: half)
        world.runUntilSettled()
        #expect(world.events.contains { $0.target == .floor })
        #expect(world.events.allSatisfy { $0.speed > 0 })
    }
}

// MARK: - Fairness

@Suite struct FairnessTests {
    /// Chi-square critical values at p = 0.001 for sides - 1 degrees of freedom.
    @Test(arguments: [
        (DieKind.d2, 10.83), (.d4, 16.27), (.d6, 20.52), (.d8, 24.32),
        (.d10, 27.88), (.d12, 31.26), (.d20, 43.82),
    ])
    func rollsAreUniform(kind: DieKind, critical: Double) {
        let perSide = 150
        let n = kind.sides * perSide
        var counts = [Int](repeating: 0, count: kind.sides + 1)
        for i in 0..<n {
            let world = settle([kind], seed: UInt64(i) &* 2_654_435_761 &+ 1, surface: .felt,
                               strength: Double(i % 7) / 6)
            counts[Roll.results(dice: [kind], world: world)[0].value] += 1
        }
        #expect(counts[0] == 0)
        let expected = Double(perSide)
        let chi = counts.dropFirst().reduce(0.0) { $0 + pow(Double($1) - expected, 2) / expected }
        #expect(chi < critical, "\(kind) chi-square \(chi), counts \(counts.dropFirst())")
    }

    /// The size setting only changes how much room the die has.
    @Test(arguments: [0.6, 1.6])
    func rollsAreUniformAtAnyDiceSize(scale: Double) {
        let perSide = 150
        let half = Tray.half(forBodies: 1, diceScale: scale, aspect: 1.4)
        var counts = [Int](repeating: 0, count: 7)
        for i in 0..<(6 * perSide) {
            var world = Roll.makeWorld(
                dice: [.d6],
                throwing: throwParams(UInt64(i) &* 2_654_435_761 &+ 7, strength: Double(i % 7) / 6),
                surface: SurfaceKind.felt.preset, half: half)
            world.runUntilSettled()
            #expect(!world.hitTimeLimit)
            counts[Roll.results(dice: [.d6], world: world)[0].value] += 1
        }
        let expected = Double(perSide)
        let chi = counts.dropFirst().reduce(0.0) { $0 + pow(Double($1) - expected, 2) / expected }
        #expect(chi < 20.52, "size \(scale) chi-square \(chi), counts \(counts.dropFirst())")
    }

    @Test func percentileDiceCoverOneToHundred() {
        var seen = Set<Int>()
        var tens = [Int](repeating: 0, count: 10)
        for i in 0..<1500 {
            let world = settle([.d100], seed: UInt64(i) &* 48_271 &+ 5, surface: .leather)
            let r = Roll.results(dice: [.d100], world: world)[0]
            #expect((1...100).contains(r.value))
            #expect(r.value % 100 == (r.faces[0] * 10 + r.faces[1]) % 100)
            seen.insert(r.value)
            tens[r.faces[0]] += 1
        }
        #expect(seen.count > 95)
        let chi = tens.reduce(0.0) { $0 + pow(Double($1) - 150, 2) / 150 }
        #expect(chi < 27.88)
    }

    @Test func tenOnAD10ReadsAsTen() {
        var values = Set<Int>()
        for i in 0..<300 {
            values.insert(Roll.results(dice: [.d10], world: settle([.d10], seed: UInt64(i)))[0].value)
        }
        #expect(values == Set(1...10))
    }
}

// MARK: - Mock AirPods

@Suite struct MockAirPodsTests {
    @Test func streamLooksLikeHeadphoneMotion() {
        var pods = MockAirPods(seed: 1)
        let samples = pods.rest(duration: 20)
        #expect(samples.count == 500)
        let span = samples.last!.timestamp - samples.first!.timestamp
        #expect(abs(Double(samples.count - 1) / span - 25) < 0.1)
        for (a, b) in zip(samples, samples.dropFirst()) {
            #expect(b.timestamp > a.timestamp)
            #expect(abs(b.timestamp - a.timestamp - 0.04) < 0.003)
        }
        for s in samples {
            #expect(abs(simd_length(s.gravity) - 1) < 1e-5)
            #expect(abs(simd_length(s.attitude) - 1) < 1e-5)
            // Single precision, as CoreMotion's fused output effectively is.
            #expect(Double(Float(s.userAcceleration.x)) == s.userAcceleration.x)
        }
    }

    @Test func aRestingHeadIsQuietButNeverSilent() {
        var pods = MockAirPods(seed: 2)
        let samples = pods.rest(duration: 30)
        var meter = MotionEnergy()
        let energies = samples.map { meter.ingest($0) }.dropFirst()
        #expect(energies.max()! < 0.05)
        #expect(energies.min()! > 0)
        #expect(Set(samples.map(\.userAcceleration.x)).count > samples.count * 9 / 10)
    }

    @Test func gestureMagnitudesAreInTheRightBallpark() {
        var pods = MockAirPods(seed: 3)
        func peaks(_ g: MockAirPods.Gesture) -> (rate: Double, accel: Double) {
            let s = pods.gesture(g)
            return (s.map { simd_length($0.rotationRate) }.max()!, s.map { simd_length($0.userAcceleration) }.max()!)
        }
        let nod = peaks(.nod)
        #expect((1.5...3.5).contains(nod.rate))
        #expect((0.15...0.6).contains(nod.accel))
        let shake = peaks(.headShake)
        #expect((3.0...7.0).contains(shake.rate))
        #expect((0.3...1.4).contains(shake.accel))
        let hand = peaks(.handShake)
        #expect(hand.accel > 1.2)
        #expect(hand.rate > 6)
    }

    @Test func deliveryIsBatchedLateAndOrdered() {
        var pods = MockAirPods(seed: 4)
        let samples = pods.rest(duration: 40)
        let delivered = MockAirPods.delivery(of: samples, seed: 4)
        #expect(delivered.count < samples.count)
        #expect(delivered.count > samples.count * 97 / 100)
        var batches: [Int: Int] = [:]
        for (a, b) in zip(delivered, delivered.dropFirst()) {
            #expect(b.arrival >= a.arrival - 0.005)
        }
        for d in delivered {
            let lateness = d.arrival - d.sample.timestamp
            #expect(lateness > 0.02 && lateness < 0.13)
            batches[Int(d.arrival / 0.08), default: 0] += 1
        }
        #expect(batches.values.contains { $0 >= 2 })
    }
}

// MARK: - Detector

@Suite struct DetectorTests {
    @Test(arguments: MockAirPods.Gesture.allCases)
    func oneGestureIsOneThrow(gesture: MockAirPods.Gesture) {
        for seed in 0..<50 {
            var pods = MockAirPods(seed: UInt64(seed))
            let found = throwsDetected(in: pods.roll(gesture) + pods.rest(duration: 2))
            #expect(found.count == 1, "\(gesture) seed \(seed) gave \(found.count)")
        }
    }

    @Test func stillnessNeverRolls() {
        var pods = MockAirPods(seed: 11)
        #expect(throwsDetected(in: pods.rest(duration: 600)).isEmpty)
    }

    @Test func walkingDoesNotRollAtDefaultSensitivity() {
        var pods = MockAirPods(seed: 12)
        #expect(throwsDetected(in: pods.walking(duration: 120)).isEmpty)
    }

    @Test func sensitivityControlsWhatCounts() {
        var pods = MockAirPods(seed: 13)
        let gentle = pods.rest(duration: 0.5) + pods.gesture(.nod, intensity: 0.45) + pods.rest(duration: 1)
        #expect(throwsDetected(in: gentle, sensitivity: 0.5).isEmpty)
        #expect(throwsDetected(in: gentle, sensitivity: 0.95).count == 1)
    }

    @Test func harderGesturesThrowHarder() {
        func mean(_ g: MockAirPods.Gesture) -> Double {
            (0..<40).map { seed -> Double in
                var pods = MockAirPods(seed: UInt64(seed) + 500)
                return throwsDetected(in: pods.roll(g)).first?.strength ?? 0
            }.reduce(0, +) / 40
        }
        let nod = mean(.nod), shake = mean(.headShake), hand = mean(.handShake)
        #expect(nod < shake)
        #expect(shake < hand)
        #expect(hand > 0.95)
        #expect(nod > 0.12)
    }

    @Test func aLostSenseOfDownDoesNotHoldTheDice() {
        for seed in 0..<40 {
            var pods = MockAirPods(seed: UInt64(seed) + 1300)
            let lead = pods.rest(duration: 0.6)
            let shake = pods.gesture(.handShake)
            let lying = pods.rest(duration: 6)
            let landed = lying[0].timestamp
            let stream = lead + withLostAttitude(shake + lying, from: shake[shake.count / 3].timestamp, landing: landed)
            // The split really is wrong for seconds after the pod lands.
            #expect(simd_length(stream[stream.count - 100].userAcceleration) > 0.3)

            for sensitivity in [0.3, 0.5, 0.9] {
                var detector = RollDetector(config: .init(sensitivity: sensitivity))
                var thrownAt: [TimeInterval] = []
                for s in stream {
                    for case .thrown in detector.ingest(s) { thrownAt.append(s.timestamp) }
                }
                #expect(thrownAt.count == 1, "seed \(seed) sensitivity \(sensitivity) gave \(thrownAt.count)")
                if let at = thrownAt.first {
                    #expect(at - landed < 0.5, "seed \(seed) sensitivity \(sensitivity) took \(at - landed) s")
                }
            }
        }
    }

    @Test func lowSensitivityNeedsAHardShake() {
        let none = RollDetector.Config(sensitivity: 0), usual = RollDetector.Config()
        let full = RollDetector.Config(sensitivity: 1)
        #expect(abs(usual.startThreshold - 0.253) < 0.001)
        #expect(abs(full.startThreshold - 0.08) < 0.001)
        #expect(none.startThreshold > 3)
        // Letting go means going calm, however hard the shake had to be.
        #expect(none.releaseThreshold <= 0.4)
        #expect(none.fullStrengthEnergy < 6)
        var last = Double.infinity
        for step in 0...100 {
            let c = RollDetector.Config(sensitivity: Double(step) / 100)
            #expect(c.startThreshold < last)
            #expect(c.releaseThreshold < c.startThreshold)
            #expect(c.fullStrengthEnergy > c.startThreshold)
            last = c.startThreshold
        }
    }

    /// The Roll button plays a gesture scaled up to clear the threshold.
    @Test(arguments: MockAirPods.Gesture.allCases)
    func aScaledGestureIsOneThrowAtAnySensitivity(gesture: MockAirPods.Gesture) {
        for sensitivity in [0, 0.1, 0.25, 0.5] {
            let scale = max(1, RollDetector.Config(sensitivity: sensitivity).startThreshold / 0.25)
            for seed in 0..<20 {
                var pods = MockAirPods(seed: UInt64(seed) + 1700)
                let stream = pods.roll(gesture, intensity: 1.25 * scale) + pods.rest(duration: 2)
                let found = throwsDetected(in: stream, sensitivity: sensitivity)
                #expect(found.count == 1, "\(gesture) seed \(seed) sensitivity \(sensitivity) gave \(found.count)")
            }
        }
    }

    /// A recording from AirPods Pro at 50 Hz: picked up at 0.44 s, rattled in
    /// a hand, tossed at 1.84 s, landed on a table at 2.10 s and rocked there
    /// until about 2.7 s. The fusion lost track of down on the way, so 0.4 g
    /// of "user acceleration" is still reported as the pod lies still.
    @Test func aRealHandShakeAndTossIsOneThrowAfterLanding() throws {
        let url = try #require(Bundle.module.url(
            forResource: "hand-shake-toss", withExtension: "json", subdirectory: "Traces"))
        let trace = try JSONDecoder().decode(MotionTrace.self, from: Data(contentsOf: url))
        let start = try #require(trace.samples.first).timestamp

        for sensitivity in [0, 0.1, 0.25, 0.5] {
            var detector = RollDetector(config: .init(sensitivity: sensitivity))
            var began: [TimeInterval] = [], thrown: [TimeInterval] = []
            for s in trace.samples {
                for event in detector.ingest(s) {
                    switch event {
                    case .began: began.append(s.timestamp - start)
                    case .thrown: thrown.append(s.timestamp - start)
                    case .shaking: break
                    }
                }
            }
            #expect(thrown.count == 1, "sensitivity \(sensitivity) gave \(thrown.count)")
            // Not between two strokes of the shake, and not in the air.
            #expect(thrown.allSatisfy { $0 >= 2.10 }, "sensitivity \(sensitivity) threw at \(thrown)")
            if sensitivity <= 0.1 {
                // Picking the pod up is not a shake.
                #expect(began.allSatisfy { $0 > 1 }, "sensitivity \(sensitivity) began at \(began)")
            }
        }
    }

    @Test func bluetoothDeliveryDoesNotChangeTheCount() {
        for seed in 0..<50 {
            var pods = MockAirPods(seed: UInt64(seed) + 900)
            let stream = pods.roll(.headShake) + pods.rest(duration: 1.5) + pods.roll(.nod) + pods.rest(duration: 1.5)
            let delivered = MockAirPods.delivery(of: stream, seed: UInt64(seed)).map(\.sample)
            #expect(throwsDetected(in: delivered).count == 2, "seed \(seed)")
        }
    }

    @Test func mountingOrientationDoesNotMatter() {
        // The same head motion seen through a sensor glued on at an odd angle.
        let mount = Quat(angle: 1.1, axis: simd_normalize(Vec3(0.3, -0.8, 0.5)))
        for seed in 0..<30 {
            var straight = MockAirPods(seed: UInt64(seed))
            var skewed = MockAirPods(seed: UInt64(seed), mount: mount)
            let a = throwsDetected(in: straight.roll(.nod))
            let b = throwsDetected(in: skewed.roll(.nod))
            #expect(a.count == 1 && b.count == 1)
            #expect(abs(a[0].strength - b[0].strength) < 0.02)
            #expect(abs(simd_length(a[0].spin) - simd_length(b[0].spin)) < 0.02)
        }
    }

    @Test func everyShakeHashesToItsOwnSeed() {
        var seeds = Set<UInt64>()
        for seed in 0..<400 {
            var pods = MockAirPods(seed: UInt64(seed))
            seeds.insert(throwsDetected(in: pods.roll(.nod))[0].seed)
        }
        #expect(seeds.count == 400)
    }

    @Test func oneBitOfSensorNoiseChangesTheRoll() {
        var pods = MockAirPods(seed: 77)
        let original = pods.roll(.headShake)
        var nudged = original
        let i = nudged.count / 2
        nudged[i].userAcceleration.x = Double(Float(nudged[i].userAcceleration.x).nextUp)
        let a = throwsDetected(in: original)[0], b = throwsDetected(in: nudged)[0]
        #expect(a.seed != b.seed)
        // Unrelated seeds: about half the bits differ.
        #expect((a.seed ^ b.seed).nonzeroBitCount > 12)
        let wa = Roll.makeWorld(dice: [.d20], throwing: a, surface: SurfaceKind.felt.preset, half: half)
        let wb = Roll.makeWorld(dice: [.d20], throwing: b, surface: SurfaceKind.felt.preset, half: half)
        #expect(wa.bodies[0].orientation.vector != wb.bodies[0].orientation.vector)
    }

    @Test func shakingReportsProgressThenThrows() {
        var pods = MockAirPods(seed: 5)
        var detector = RollDetector()
        var kinds: [String] = []
        for s in pods.roll(.headShake) {
            for event in detector.ingest(s) {
                switch event {
                case .began: kinds.append("began")
                case .shaking(let level):
                    #expect((0...1).contains(level))
                    if kinds.last != "shaking" { kinds.append("shaking") }
                case .thrown: kinds.append("thrown")
                }
            }
        }
        #expect(kinds == ["began", "shaking", "thrown"])
        #expect(detector.phase == .idle)
    }

    @Test func cooldownIgnoresMotion() {
        var pods = MockAirPods(seed: 6)
        var detector = RollDetector()
        for s in pods.rest(duration: 0.5) { _ = detector.ingest(s) }
        detector.reset(cooldown: 3)
        var events: [RollDetector.Event] = []
        for s in pods.roll(.nod) { events += detector.ingest(s) }
        #expect(events.isEmpty)
        for s in pods.rest(duration: 2) + pods.roll(.nod) { events += detector.ingest(s) }
        #expect(events.contains { if case .thrown = $0 { true } else { false } })
    }
}

// MARK: - End to end

@Suite struct PipelineTests {
    /// Mock AirPods → Bluetooth delivery → detector → throw → physics → result,
    /// which is the exact path a real roll takes in the app.
    @Test func mockAirPodsRollFairDice() {
        var counts = [Int](repeating: 0, count: 7)
        let gestures = MockAirPods.Gesture.allCases
        let n = 900
        for i in 0..<n {
            var pods = MockAirPods(seed: UInt64(i) &* 6_364_136_223_846_793_005 &+ 1)
            let stream = pods.roll(gestures[i % gestures.count])
            let delivered = MockAirPods.delivery(of: stream, seed: UInt64(i)).map(\.sample)
            let found = throwsDetected(in: delivered)
            #expect(found.count == 1)
            guard let p = found.first else { continue }
            var world = Roll.makeWorld(dice: [.d6], throwing: p, surface: SurfaceKind.craps.preset, half: half)
            world.runUntilSettled()
            counts[Roll.results(dice: [.d6], world: world)[0].value] += 1
        }
        let expected = Double(n) / 6
        let chi = counts.dropFirst().reduce(0.0) { $0 + pow(Double($1) - expected, 2) / expected }
        #expect(chi < 20.52, "counts \(counts.dropFirst())")
    }

    @Test func aRecordedTraceReplaysToTheSameRoll() throws {
        var pods = MockAirPods(seed: 2024)
        let trace = MotionTrace(source: "mock", samples: pods.roll(.headShake))
        let decoded = try JSONDecoder().decode(MotionTrace.self, from: JSONEncoder().encode(trace))
        #expect(decoded == trace)
        let a = throwsDetected(in: trace.samples)[0], b = throwsDetected(in: decoded.samples)[0]
        #expect(a == b)
        let pool: [DieKind] = [.d20, .d8]
        var wa = Roll.makeWorld(dice: pool, throwing: a, surface: SurfaceKind.felt.preset, half: half)
        var wb = Roll.makeWorld(dice: pool, throwing: b, surface: SurfaceKind.felt.preset, half: half)
        wa.runUntilSettled()
        wb.runUntilSettled()
        #expect(Roll.results(dice: pool, world: wa) == Roll.results(dice: pool, world: wb))
    }
}

// MARK: - iPhone-rate streams

@Suite struct SampleRateTests {
    /// The same motion sampled twice as often (as the iPhone's own sensors
    /// are) must still be one shake and one throw.
    @Test func doublingTheSampleRateDoesNotSplitAShake() {
        for seed in 0..<40 {
            var pods = MockAirPods(seed: UInt64(seed) + 3000)
            let slow = pods.roll(.headShake) + pods.rest(duration: 1)
            // Insert a midpoint reading between each pair.
            var fast: [MotionSample] = []
            for (a, b) in zip(slow, slow.dropFirst()) {
                fast.append(a)
                fast.append(MotionSample(
                    timestamp: (a.timestamp + b.timestamp) / 2,
                    userAcceleration: (a.userAcceleration + b.userAcceleration) / 2,
                    rotationRate: (a.rotationRate + b.rotationRate) / 2,
                    gravity: simd_normalize(a.gravity + b.gravity),
                    attitude: simd_normalize(a.attitude + b.attitude)))
            }
            #expect(throwsDetected(in: slow).count == 1)
            #expect(throwsDetected(in: fast).count == 1, "seed \(seed)")
        }
    }
}
