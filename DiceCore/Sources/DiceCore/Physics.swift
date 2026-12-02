import Foundation
import simd

public struct RigidBody: Sendable {
    public let shape: DieShape
    public let spec: DieSpec
    /// Kilograms.
    public let mass: Double
    public var position: Vec3
    public var orientation: Quat
    public var velocity: Vec3
    public var angularVelocity: Vec3
    public internal(set) var asleep = false

    let invMass: Double
    let invInertiaBody: simd_double3x3
    var invInertiaWorld = simd_double3x3(1)
    var worldVertices: [Vec3] = []
    var quietTime = 0.0
    var touching = false
    var onFloor = false

    public init(spec: DieSpec, position: Vec3, orientation: Quat, velocity: Vec3, angularVelocity: Vec3) {
        self.spec = spec
        shape = DieShape.shape(for: spec.body)
        mass = spec.tuning.weight / 1000
        invMass = 1 / mass
        invInertiaBody = (shape.inertiaPerMass * mass).inverse
        self.position = position
        self.orientation = simd_normalize(orientation)
        self.velocity = velocity
        self.angularVelocity = angularVelocity
        refresh()
    }

    mutating func refresh() {
        let r = simd_double3x3(orientation)
        invInertiaWorld = r * invInertiaBody * r.transpose
        if worldVertices.count != shape.vertices.count {
            worldVertices = shape.vertices
        }
        for i in shape.vertices.indices {
            worldVertices[i] = r * shape.vertices[i] + position
        }
    }

    mutating func applyImpulse(_ p: Vec3, at r: Vec3) {
        velocity += p * invMass
        angularVelocity += invInertiaWorld * simd_cross(r, p)
    }

    func velocity(at r: Vec3) -> Vec3 { velocity + simd_cross(angularVelocity, r) }

    public var readout: (value: Int, alignment: Double) { shape.readout(orientation: orientation) }
}

public struct ImpactEvent: Sendable {
    public enum Target: Sendable, Equatable { case floor, wall, die }
    public let body: Int
    public let target: Target
    /// Closing speed along the contact normal, m/s.
    public let speed: Double
    /// Mass of the die that hit, kg.
    public let mass: Double
    public let position: Vec3
}

/// Deterministic rigid-body simulation of dice in a walled tray.
///
/// Y is up, the bed is the plane y = 0, and the walls sit at ±`half.x` and
/// ±`half.y` (the latter along Z). There is no hidden randomness: the only
/// stochastic input is the generator seeded from the motion trace.
public struct World: Sendable {
    public static let dt = 1.0 / 480.0
    public static let gravity = 9.81
    public static let referenceMass = 0.005
    public static let ceiling = 0.16
    /// Seconds after which the simulation is stopped no matter what.
    public static let timeLimit = 14.0

    public var bodies: [RigidBody]
    public let surface: SurfaceParams
    public let half: SIMD2<Double>
    public private(set) var time = 0.0
    public private(set) var isSettled = false
    /// How many times a die was tipped off an edge or a neighbour to get a
    /// clean reading.
    public private(set) var nudges = 0
    public private(set) var hitTimeLimit = false
    /// Impacts since the client last cleared this list.
    public var events: [ImpactEvent] = []

    var rng: SeededRNG
    private var accumulator = 0.0

    private struct Plane {
        let normal: Vec3
        let offset: Double
        let target: ImpactEvent.Target
        let isCeiling: Bool
    }

    private struct Contact {
        var a: Int
        var b: Int  // -1 for the static world
        var point: Vec3
        var normal: Vec3  // pushes `a`
        var depth: Double
        var restitutionTarget: Double
        var friction: Double
        var normalImpulse = 0.0
        var tangentImpulse = Vec3.zero
        var onFloor = false
    }

    private let planes: [Plane]

    public init(bodies: [RigidBody], surface: SurfaceParams, half: SIMD2<Double>, seed: UInt64) {
        self.bodies = bodies
        self.surface = surface
        self.half = half
        rng = SeededRNG(seed: seed)
        planes = [
            Plane(normal: Vec3(0, 1, 0), offset: 0, target: .floor, isCeiling: false),
            Plane(normal: Vec3(-1, 0, 0), offset: -half.x, target: .wall, isCeiling: false),
            Plane(normal: Vec3(1, 0, 0), offset: -half.x, target: .wall, isCeiling: false),
            Plane(normal: Vec3(0, 0, -1), offset: -half.y, target: .wall, isCeiling: false),
            Plane(normal: Vec3(0, 0, 1), offset: -half.y, target: .wall, isCeiling: false),
            Plane(normal: Vec3(0, -1, 0), offset: -World.ceiling, target: .wall, isCeiling: true),
        ]
    }

    // MARK: Driving

    /// Advances by wall-clock time in fixed steps.
    public mutating func advance(by elapsed: Double, maxSteps: Int = 64) {
        accumulator += min(elapsed, 0.1)
        var steps = 0
        while accumulator >= World.dt && steps < maxSteps && !isSettled {
            step()
            accumulator -= World.dt
            steps += 1
        }
        if steps == maxSteps { accumulator = 0 }
    }

    public mutating func runUntilSettled() {
        while !isSettled { step() }
    }

    // MARK: Step

    private static let bounceThreshold = 0.22
    private static let slop = 0.0002

    public mutating func step() {
        guard !isSettled else { return }
        let dt = World.dt
        time += dt

        // After a while, bleed spin faster so nothing can whirl forever.
        let fatigue = max(0, time - 6)
        for i in bodies.indices where !bodies[i].asleep {
            bodies[i].velocity.y -= World.gravity * dt
            bodies[i].velocity *= 1 - 0.05 * dt
            bodies[i].angularVelocity *= max(0, 1 - (0.08 + 1.5 * fatigue) * dt)
            bodies[i].touching = false
            bodies[i].onFloor = false
        }

        var contacts: [Contact] = []
        collectPlaneContacts(&contacts)
        collectBodyContacts(&contacts)
        solve(&contacts)

        for c in contacts where c.normalImpulse > 0 {
            bodies[c.a].touching = true
            if c.onFloor { bodies[c.a].onFloor = true }
            if c.b >= 0 { bodies[c.b].touching = true }
        }

        applyRollingResistance(dt)

        for i in bodies.indices where !bodies[i].asleep {
            bodies[i].position += bodies[i].velocity * dt
            let w = bodies[i].angularVelocity
            let q = bodies[i].orientation
            let dq = Quat(ix: w.x, iy: w.y, iz: w.z, r: 0) * q
            bodies[i].orientation = simd_normalize(Quat(vector: q.vector + 0.5 * dt * dq.vector))
        }

        correctPositions(contacts)
        updateSleep(dt)
    }

    private func soften(_ mass: Double) -> Double {
        // Heavier dice sink further into soft beds.
        min(1.3, max(0.4, pow(World.referenceMass / mass, 0.5 * surface.softness)))
    }

    /// Corners closer to a plane than this are watched as potential contacts.
    private static let contactMargin = 0.004

    private mutating func collectPlaneContacts(_ contacts: inout [Contact]) {
        let dt = World.dt
        for bi in bodies.indices where !bodies[bi].asleep {
            let body = bodies[bi]
            for plane in planes {
                let centre = simd_dot(plane.normal, body.position) - plane.offset
                if centre > body.shape.boundingRadius + World.contactMargin { continue }

                // Contacts are speculative: a corner that will reach the plane
                // during this step is dealt with now, so it never sinks in and
                // never has to be pushed back out (which would add energy).
                // The fastest such corner decides whether this is a bounce.
                var closing = 0.0
                var hitPoint = body.position
                var any = false
                for v in body.worldVertices {
                    let gap = simd_dot(plane.normal, v) - plane.offset
                    if gap > World.contactMargin { continue }
                    any = true
                    let vn = simd_dot(body.velocity(at: v - body.position), plane.normal)
                    if gap + vn * dt < 0 && -vn > closing {
                        closing = -vn
                        hitPoint = v
                    }
                }
                if !any { continue }

                let bouncing = closing > World.bounceThreshold
                var normal = plane.normal
                var restitution = 0.0
                let isFloor = plane.target == .floor
                if bouncing {
                    let rough = isFloor ? surface.roughness : (plane.isCeiling ? 0 : surface.wallRoughness)
                    if rough > 0 {
                        // The bed is not perfectly flat: tilt the bounce a
                        // little, by an amount drawn from the motion seed.
                        let t1 = simd_normalize(simd_cross(plane.normal, abs(plane.normal.y) > 0.5 ? Vec3(1, 0, 0) : Vec3(0, 1, 0)))
                        let t2 = simd_cross(plane.normal, t1)
                        normal = simd_normalize(plane.normal + rough * (rng.gaussian() * t1 + rng.gaussian() * t2))
                    }
                    let bounce = body.spec.tuning.bounciness
                    if plane.isCeiling {
                        restitution = 0.2
                    } else if isFloor {
                        restitution = min(0.95, bounce * surface.restitution * soften(body.mass))
                    } else {
                        restitution = min(0.95, bounce * surface.wallRestitution)
                    }
                    events.append(ImpactEvent(body: bi, target: plane.target, speed: closing, mass: body.mass, position: hitPoint))
                }
                let friction = isFloor ? surface.friction : 0.2

                for v in body.worldVertices {
                    let gap = simd_dot(plane.normal, v) - plane.offset
                    if gap > World.contactMargin { continue }
                    let vn = simd_dot(body.velocity(at: v - body.position), normal)
                    let arrives = gap + vn * dt < 0
                    // Either rebound, or be allowed to close exactly the gap
                    // that is left.
                    let target = arrives && vn < -World.bounceThreshold ? -restitution * vn : -max(gap, 0) / dt
                    contacts.append(Contact(
                        a: bi, b: -1, point: v, normal: normal, depth: -gap,
                        restitutionTarget: target, friction: friction, onFloor: isFloor))
                }
            }
        }
    }

    private mutating func collectBodyContacts(_ contacts: inout [Contact]) {
        guard bodies.count > 1 else { return }
        for i in 0..<(bodies.count - 1) {
            for j in (i + 1)..<bodies.count {
                if bodies[i].asleep && bodies[j].asleep { continue }
                let reach = bodies[i].shape.boundingRadius + bodies[j].shape.boundingRadius
                if simd_length_squared(bodies[j].position - bodies[i].position) > reach * reach { continue }
                guard let hit = World.separatingAxis(bodies[i], bodies[j]) else { continue }

                let a = bodies[j], b = bodies[i]
                let vrel = a.velocity(at: hit.point - a.position) - b.velocity(at: hit.point - b.position)
                let vn = simd_dot(vrel, hit.normal)
                if vn < -0.05 {
                    if bodies[i].asleep { wake(i) }
                    if bodies[j].asleep { wake(j) }
                }
                var target = 0.0
                if vn < -World.bounceThreshold {
                    let e = 0.8 * (a.spec.tuning.bounciness * b.spec.tuning.bounciness).squareRoot()
                    target = -e * vn
                    if -vn > 0.15 {
                        events.append(ImpactEvent(body: j, target: .die, speed: -vn, mass: min(a.mass, b.mass), position: hit.point))
                    }
                }
                contacts.append(Contact(
                    a: j, b: i, point: hit.point, normal: hit.normal, depth: hit.depth,
                    restitutionTarget: target, friction: 0.3))
            }
        }
    }

    private mutating func solve(_ contacts: inout [Contact]) {
        guard !contacts.isEmpty else { return }
        for _ in 0..<12 {
            for ci in contacts.indices {
                var c = contacts[ci]
                let ia = c.a, ib = c.b
                let ra = c.point - bodies[ia].position
                let aStatic = bodies[ia].asleep
                let bStatic = ib < 0 || bodies[ib].asleep
                let rb = ib >= 0 ? c.point - bodies[ib].position : Vec3.zero

                func effectiveMass(_ dir: Vec3) -> Double {
                    var k = 0.0
                    if !aStatic {
                        k += bodies[ia].invMass
                        k += simd_dot(simd_cross(bodies[ia].invInertiaWorld * simd_cross(ra, dir), ra), dir)
                    }
                    if !bStatic {
                        k += bodies[ib].invMass
                        k += simd_dot(simd_cross(bodies[ib].invInertiaWorld * simd_cross(rb, dir), rb), dir)
                    }
                    return k
                }
                func relativeVelocity() -> Vec3 {
                    var v = bodies[ia].velocity(at: ra)
                    if ib >= 0 { v -= bodies[ib].velocity(at: rb) }
                    return v
                }

                // Normal impulse.
                let n = c.normal
                let kn = effectiveMass(n)
                if kn > 0 {
                    let vn = simd_dot(relativeVelocity(), n)
                    let updated = max(0, c.normalImpulse + (c.restitutionTarget - vn) / kn)
                    let delta = updated - c.normalImpulse
                    c.normalImpulse = updated
                    if !aStatic { bodies[ia].applyImpulse(n * delta, at: ra) }
                    if !bStatic { bodies[ib].applyImpulse(-n * delta, at: rb) }
                }

                // Coulomb friction.
                let vrel = relativeVelocity()
                let vt = vrel - n * simd_dot(vrel, n)
                let speed = simd_length(vt)
                if speed > 1e-9 {
                    let t = vt / speed
                    let kt = effectiveMass(t)
                    if kt > 0 {
                        var updated = c.tangentImpulse - t * (speed / kt)
                        let limit = c.friction * c.normalImpulse
                        let magnitude = simd_length(updated)
                        if magnitude > limit { updated *= limit / magnitude }
                        let delta = updated - c.tangentImpulse
                        c.tangentImpulse = updated
                        if !aStatic { bodies[ia].applyImpulse(delta, at: ra) }
                        if !bStatic { bodies[ib].applyImpulse(-delta, at: rb) }
                    }
                }
                contacts[ci] = c
            }
        }
    }

    private mutating func applyRollingResistance(_ dt: Double) {
        for i in bodies.indices where !bodies[i].asleep && bodies[i].onFloor {
            let rr = surface.rollingResistance / soften(bodies[i].mass)
            var w = bodies[i].angularVelocity * max(0, 1 - 0.6 * rr * dt)
            let magnitude = simd_length(w)
            let cut = 1.5 * rr * dt
            w = magnitude > cut ? w * (1 - cut / magnitude) : .zero
            bodies[i].angularVelocity = w
        }
    }

    private mutating func correctPositions(_ contacts: [Contact]) {
        for c in contacts where c.b >= 0 {
            let push = max(0, c.depth - World.slop) * 0.5
            if push == 0 { continue }
            let wa = bodies[c.a].asleep ? 0 : bodies[c.a].invMass
            let wb = bodies[c.b].asleep ? 0 : bodies[c.b].invMass
            if wa + wb == 0 { continue }
            bodies[c.a].position += c.normal * (push * wa / (wa + wb))
            bodies[c.b].position -= c.normal * (push * wb / (wa + wb))
        }
        for i in bodies.indices where !bodies[i].asleep {
            bodies[i].refresh()
            for plane in planes {
                var deepest = 0.0
                for v in bodies[i].worldVertices {
                    deepest = max(deepest, plane.offset - simd_dot(plane.normal, v))
                }
                if deepest > World.slop {
                    let shift = plane.normal * ((deepest - World.slop) * 0.8)
                    bodies[i].position += shift
                    for k in bodies[i].worldVertices.indices { bodies[i].worldVertices[k] += shift }
                }
            }
        }
    }

    private mutating func updateSleep(_ dt: Double) {
        var allAsleep = true
        // A die perched on another one rocks on a single point and can take a
        // long time to go fully still, so the bar for "at rest" rises with
        // time. If it dozes off crooked, the cocked-die rule below flicks it.
        let restLimit = 1e-4 * (1 + 4 * max(0, time - 3))
        for i in bodies.indices where !bodies[i].asleep {
            let b = bodies[i]
            let motion = simd_length_squared(b.velocity)
                + b.shape.boundingRadius * b.shape.boundingRadius * simd_length_squared(b.angularVelocity)
            if b.touching && motion < restLimit {
                bodies[i].quietTime += dt
            } else {
                bodies[i].quietTime = 0
            }
            if bodies[i].quietTime > 0.25 {
                bodies[i].asleep = true
                bodies[i].velocity = .zero
                bodies[i].angularVelocity = .zero
            } else {
                allAsleep = false
            }
        }

        if time > World.timeLimit {
            for i in bodies.indices {
                bodies[i].asleep = true
                bodies[i].velocity = .zero
                bodies[i].angularVelocity = .zero
            }
            hitTimeLimit = true
            isSettled = true
            return
        }
        guard allAsleep else { return }

        // A die leaning on a wall or a neighbour has no clear top face; flick
        // it and let it settle again.
        var cocked = false
        for i in bodies.indices where bodies[i].readout.alignment < 0.985 && nudges < 12 {
            cocked = true
            nudges += 1
            wake(i)
            // Hop back towards the middle of the bed, away from whatever it
            // was propped against.
            let p = bodies[i].position
            var inward = Vec3(-p.x, 0, -p.z)
            inward = simd_length(inward) > 1e-4 ? simd_normalize(inward) : .zero
            bodies[i].velocity += inward * 0.3 + Vec3(rng.symmetric() * 0.12, 0.4, rng.symmetric() * 0.12)
            bodies[i].angularVelocity += rng.unitVector() * rng.range(6, 12)
        }
        if !cocked { isSettled = true }
    }

    private mutating func wake(_ i: Int) {
        bodies[i].asleep = false
        bodies[i].quietTime = 0
    }

    // MARK: Die against die

    /// Separating-axis test between two convex bodies. The normal points from
    /// `a` towards `b`.
    static func separatingAxis(_ a: RigidBody, _ b: RigidBody) -> (normal: Vec3, depth: Double, point: Vec3)? {
        let ra = simd_double3x3(a.orientation), rb = simd_double3x3(b.orientation)
        let between = b.position - a.position
        var bestScore = Double.infinity
        var bestDepth = 0.0
        var bestAxis = Vec3.zero

        func test(_ axis: Vec3, edge: Bool) -> Bool {
            var n = axis
            if simd_dot(n, between) < 0 { n = -n }
            var maxA = -Double.infinity, minB = Double.infinity
            for v in a.worldVertices { maxA = max(maxA, simd_dot(v, n)) }
            for v in b.worldVertices { minB = min(minB, simd_dot(v, n)) }
            let overlap = maxA - minB
            if overlap <= 0 { return false }
            // Prefer face axes when it is close: they give steadier contacts.
            let score = edge ? overlap * 1.05 + 1e-5 : overlap
            if score < bestScore {
                bestScore = score
                bestDepth = overlap
                bestAxis = n
            }
            return true
        }

        for n in a.shape.satNormals where !test(ra * n, edge: false) { return nil }
        for n in b.shape.satNormals where !test(rb * n, edge: false) { return nil }
        for ea in a.shape.satEdges {
            let wa = ra * ea
            for eb in b.shape.satEdges {
                let axis = simd_cross(wa, rb * eb)
                let length = simd_length(axis)
                if length < 1e-6 { continue }
                if !test(axis / length, edge: true) { return nil }
            }
        }

        // Contact point from the features that face each other along the axis.
        let n = bestAxis
        let tolerance = 0.0006
        var maxA = -Double.infinity, minB = Double.infinity
        for v in a.worldVertices { maxA = max(maxA, simd_dot(v, n)) }
        for v in b.worldVertices { minB = min(minB, simd_dot(v, n)) }
        let supportA = a.worldVertices.filter { simd_dot($0, n) > maxA - tolerance }
        let supportB = b.worldVertices.filter { simd_dot($0, n) < minB + tolerance }
        func mean(_ pts: [Vec3]) -> Vec3 { pts.reduce(.zero, +) / Double(pts.count) }

        let point: Vec3
        if supportA.count == 1 {
            point = supportA[0] - n * (bestDepth / 2)
        } else if supportB.count == 1 {
            point = supportB[0] + n * (bestDepth / 2)
        } else if supportA.count == 2 && supportB.count == 2 {
            point = closestBetweenSegments(supportA[0], supportA[1], supportB[0], supportB[1])
        } else if supportA.count < supportB.count {
            point = mean(supportA) - n * (bestDepth / 2)
        } else if supportB.count < supportA.count {
            point = mean(supportB) + n * (bestDepth / 2)
        } else {
            point = (mean(supportA) + mean(supportB)) / 2
        }
        return (n, bestDepth, point)
    }

    private static func closestBetweenSegments(_ p1: Vec3, _ q1: Vec3, _ p2: Vec3, _ q2: Vec3) -> Vec3 {
        let d1 = q1 - p1, d2 = q2 - p2, r = p1 - p2
        let a = simd_dot(d1, d1), e = simd_dot(d2, d2), f = simd_dot(d2, r)
        let c = simd_dot(d1, r), b = simd_dot(d1, d2)
        let denom = a * e - b * b
        var s = denom > 1e-18 ? min(1, max(0, (b * f - c * e) / denom)) : 0.5
        var t = e > 1e-18 ? (b * s + f) / e : 0.5
        if t < 0 {
            t = 0
            s = a > 1e-18 ? min(1, max(0, -c / a)) : 0.5
        } else if t > 1 {
            t = 1
            s = a > 1e-18 ? min(1, max(0, (b - c) / a)) : 0.5
        }
        return ((p1 + d1 * s) + (p2 + d2 * t)) / 2
    }
}
