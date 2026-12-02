import DiceCore
import SceneKit
import UIKit
import simd

/// The 3D tray: bed, rim, lights, camera and one node per physical die.
@MainActor
final class TableScene {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    /// Half extents (x, z) of the bed the dice may occupy.
    private(set) var half = SIMD2<Double>(0.05, 0.07)

    private let bedNode = SCNNode()
    private let rimNode = SCNNode()
    private let diceRoot = SCNNode()
    private let keyLight = SCNNode()

    private(set) var aspect = 1.4
    private var diceScale = 1.0
    private var surface = SurfaceKind.felt
    private var bodies: [BodyKind] = []
    private var nodes: [SCNNode] = []
    private var tableKey = ""

    /// Per-die state for the "in the hand" animation.
    private struct Held {
        var from: SIMD3<Float>
        var slot: SIMD3<Float>
        var axis: SIMD3<Float>
        var phase: SIMD3<Float>
    }
    private var held: [Held] = []
    private var heldTime = 0.0
    /// Where each node is drawn relative to its simulated body, fading to
    /// zero just after release so the hand-off from hand to throw is smooth.
    private var offsets: [SIMD3<Float>] = []

    init() {
        scene.background.contents = UIColor.black
        scene.lightingEnvironment.contents = EnvironmentArt.image
        scene.lightingEnvironment.intensity = 1.1

        let camera = SCNCamera()
        camera.zNear = 0.02
        camera.zFar = 3
        camera.projectionDirection = .horizontal
        cameraNode.camera = camera
        cameraNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        scene.rootNode.addChildNode(cameraNode)

        let key = SCNLight()
        key.type = .directional
        key.intensity = 1100
        key.color = UIColor(red: 1.0, green: 0.96, blue: 0.90, alpha: 1)
        key.castsShadow = true
        key.shadowMode = .forward
        key.shadowColor = UIColor(white: 0, alpha: 0.6)
        key.shadowRadius = 5
        key.shadowSampleCount = 16
        key.shadowMapSize = CGSize(width: 2048, height: 2048)
        key.shadowBias = 4
        keyLight.light = key
        keyLight.position = SCNVector3(-0.32, 1.0, 0.36)
        keyLight.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(keyLight)

        let fill = SCNLight()
        fill.type = .directional
        fill.intensity = 260
        fill.color = UIColor(red: 0.80, green: 0.88, blue: 1.0, alpha: 1)
        let fillNode = SCNNode()
        fillNode.light = fill
        fillNode.position = SCNVector3(0.5, 0.8, -0.4)
        fillNode.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(fillNode)

        // Lifts the steep side faces of pointed dice out of the dark.
        let ambient = SCNLight()
        ambient.type = .ambient
        ambient.intensity = 220
        let ambientNode = SCNNode()
        ambientNode.light = ambient
        scene.rootNode.addChildNode(ambientNode)

        scene.rootNode.addChildNode(bedNode)
        scene.rootNode.addChildNode(rimNode)
        scene.rootNode.addChildNode(diceRoot)
        rebuildTable()
    }

    // MARK: Table

    /// `aspect` is the view's height divided by its width.
    func setAspect(_ value: Double) {
        guard value.isFinite, value > 0.2, abs(value - aspect) > 0.001 else { return }
        aspect = value
        rebuildTable()
        showAtRest()
    }

    func setSurface(_ kind: SurfaceKind) {
        guard kind != surface else { return }
        surface = kind
        rebuildTable()
    }

    /// Returns whether the tray changed: a full tray cannot make its dice
    /// any larger.
    @discardableResult
    func setDiceScale(_ value: Double) -> Bool {
        guard value.isFinite, value != diceScale else { return false }
        diceScale = value
        let before = half
        rebuildTable()
        return half != before
    }

    private func rebuildTable() {
        let width = Tray.width(forBodies: max(1, bodies.count), diceScale: diceScale, aspect: aspect)
        let key = "\(surface.rawValue)-\(width)-\(aspect)"
        guard key != tableKey else { return }
        tableKey = key

        let rim = 0.075 * width
        let rimHeight = 0.18 * width
        let hx = width / 2
        let hz = max(hx, (hx + rim) * aspect - rim)
        half = SIMD2(hx, hz)
        let look = SurfaceArt.look(for: surface, aspect: (hz + rim) / (hx + rim))

        // Camera straight above, framed so the rim just reaches the screen edge.
        let cameraHeight = max(0.36, 3.2 * width)
        cameraNode.position = SCNVector3(0, Float(cameraHeight), 0)
        cameraNode.camera?.fieldOfView = CGFloat(2 * atan((hx + rim) / cameraHeight) * 180 / .pi)
        keyLight.light?.orthographicScale = CGFloat(hz * 2.2)

        let bed = SCNPlane(width: CGFloat(2 * (hx + rim)), height: CGFloat(2 * (hz + rim)))
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = look.diffuse
        material.diffuse.mipFilter = .linear
        material.diffuse.intensity = look.key
        material.roughness.contents = look.roughness
        material.metalness.contents = 0.0
        if let normal = look.normal {
            material.normal.contents = normal
            material.normal.intensity = 0.7
        }
        if look.clearCoat > 0 {
            material.clearCoat.contents = look.clearCoat
            material.clearCoatRoughness.contents = 0.08
        }
        bed.materials = [material]
        bedNode.geometry = bed
        bedNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        bedNode.castsShadow = false

        rimNode.childNodes.forEach { $0.removeFromParentNode() }
        let rimMaterial = SCNMaterial()
        rimMaterial.lightingModel = .physicallyBased
        rimMaterial.diffuse.contents = look.rimColor
        rimMaterial.roughness.contents = look.rimRoughness
        rimMaterial.metalness.contents = look.rimMetalness
        func wall(_ w: Double, _ l: Double, _ x: Double, _ z: Double) {
            let box = SCNBox(width: CGFloat(w), height: CGFloat(rimHeight), length: CGFloat(l), chamferRadius: CGFloat(rim * 0.22))
            box.materials = [rimMaterial]
            let node = SCNNode(geometry: box)
            node.position = SCNVector3(Float(x), Float(rimHeight / 2), Float(z))
            rimNode.addChildNode(node)
        }
        // Walls reach well past the visible edge so no gap shows at the corners.
        let extra = rim * 3
        wall(rim + extra, 2 * (hz + rim + extra), -(hx + (rim + extra) / 2), 0)
        wall(rim + extra, 2 * (hz + rim + extra), hx + (rim + extra) / 2, 0)
        wall(2 * hx, rim + extra, 0, -(hz + (rim + extra) / 2))
        wall(2 * hx, rim + extra, 0, hz + (rim + extra) / 2)
    }

    // MARK: Dice

    func setPool(_ dice: [DieKind], finishes: (DieKind) -> DieFinish) {
        nodes.forEach { $0.removeFromParentNode() }
        nodes.removeAll()
        bodies.removeAll()
        for kind in dice {
            for body in kind.bodies {
                let node = DieArt.node(for: body, finish: finishes(kind))
                diceRoot.addChildNode(node)
                nodes.append(node)
                bodies.append(body)
            }
        }
        offsets = Array(repeating: .zero, count: nodes.count)
        held.removeAll()
        rebuildTable()
        showAtRest()
    }

    /// Grid slots for `count` dice, centred on the bed.
    private func slots(_ count: Int, spacing: Double) -> [SIMD2<Double>] {
        guard count > 0 else { return [] }
        let columns = max(1, min(count, Int((2 * half.x - 0.02) / spacing)))
        let rows = Int((Double(count) / Double(columns)).rounded(.up))
        return (0..<count).map { i in
            let row = i / columns
            let inRow = row == rows - 1 ? count - row * columns : columns
            return SIMD2(
                (Double(i % columns) - Double(inRow - 1) / 2) * spacing,
                (Double(row) - Double(rows - 1) / 2) * spacing)
        }
    }

    /// Lays the pool out neatly, ready to be picked up: best faces up, or
    /// showing `faces` (one per body) to keep a roll that has been read.
    func showAtRest(faces: [Int]? = nil) {
        let places = slots(nodes.count, spacing: 0.040)
        let faces = faces?.count == nodes.count ? faces : nil
        for (i, node) in nodes.enumerated() {
            let pose = DieArt.restPose(bodies[i], value: faces?[i] ?? DieArt.showcaseValue(bodies[i]))
            node.simdPosition = SIMD3(Float(places[i].x), Float(pose.height), Float(places[i].y))
            node.simdOrientation = simd_quatf(vector: SIMD4<Float>(pose.orientation.vector))
        }
        offsets = Array(repeating: .zero, count: nodes.count)
    }

    // MARK: In the hand

    func beginHold() {
        var rng = SystemRandomNumberGenerator()
        let places = slots(nodes.count, spacing: 0.034)
        held = nodes.enumerated().map { i, node in
            func r() -> Float { Float.random(in: -1...1, using: &rng) }
            return Held(
                from: node.simdPosition,
                slot: SIMD3(Float(places[i].x), 0.075 + 0.004 * Float(i % 3), Float(places[i].y)),
                axis: simd_normalize(SIMD3(r(), r(), r()) + SIMD3(0.01, 0, 0)),
                phase: SIMD3(r(), r(), r()) * .pi)
        }
        heldTime = 0
    }

    /// `level` is 0…1: how hard the dice are being shaken right now.
    func updateHeld(dt: Double, level: Double) {
        guard held.count == nodes.count else { return }
        heldTime += dt
        let t = Float(heldTime)
        let lift = min(1, Float(heldTime / 0.16))
        let eased = lift * lift * (3 - 2 * lift)
        let rattle = 0.0015 + 0.011 * Float(level)
        for (i, node) in nodes.enumerated() {
            let h = held[i]
            let jitter = SIMD3(sin(t * 31 + h.phase.x), sin(t * 37 + h.phase.y), sin(t * 27 + h.phase.z)) * rattle
            node.simdPosition = h.from + (h.slot + jitter - h.from) * eased
            let spin = simd_quatf(angle: Float((3 + 30 * level) * dt), axis: h.axis)
            node.simdOrientation = simd_normalize(spin * node.simdOrientation)
        }
    }

    // MARK: Rolling

    func beginThrow(_ world: World) {
        offsets = nodes.enumerated().map { i, node in
            node.simdPosition - SIMD3<Float>(world.bodies[i].position)
        }
        sync(world, dt: 0)
    }

    func sync(_ world: World, dt: Double) {
        guard world.bodies.count == nodes.count else { return }
        let fade = Float(exp(-dt / 0.05))
        for (i, node) in nodes.enumerated() {
            offsets[i] *= fade
            let body = world.bodies[i]
            node.simdPosition = SIMD3<Float>(body.position) + offsets[i]
            node.simdOrientation = simd_quatf(vector: SIMD4<Float>(body.orientation.vector))
        }
    }
}
