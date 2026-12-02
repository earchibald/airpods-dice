import DiceCore
import SceneKit
import UIKit
import simd

/// Builds the renderable mesh and face artwork for each solid.
@MainActor
enum DieArt {
    private static var cache: [String: SCNGeometry] = [:]
    private static let cell: CGFloat = 320
    private static let padding: CGFloat = 12

    static func geometry(for kind: BodyKind, finish: DieFinish) -> SCNGeometry {
        let key = "\(kind.rawValue)-\(finish.rawValue)"
        if let hit = cache[key] { return hit }
        let made = make(kind, finish)
        cache[key] = made
        return made
    }

    static func node(for kind: BodyKind, finish: DieFinish) -> SCNNode {
        let node = SCNNode(geometry: geometry(for: kind, finish: finish))
        node.castsShadow = true
        return node
    }

    /// Orientation that rests the body flat with `value` showing, its label
    /// upright on screen, and how high its centre then sits above the bed.
    static func restPose(_ kind: BodyKind, value: Int) -> (orientation: Quat, height: Double) {
        let shape = DieShape.shape(for: kind)
        let up = Vec3(0, 1, 0)
        let readout = shape.readouts.first { $0.value == value } ?? shape.readouts[0]
        func rotation(from a: Vec3, to b: Vec3, fallbackAxis: Vec3) -> Quat {
            simd_dot(a, b) < -0.9999 ? Quat(angle: .pi, axis: fallbackAxis) : Quat(from: a, to: b)
        }
        var q = rotation(from: readout.direction, to: up, fallbackAxis: Vec3(1, 0, 0))
        if let face = shape.faces.first(where: { simd_dot($0.normal, readout.direction) > 0.999 }) {
            var labelUp = q.act(face.up)
            labelUp.y = 0
            if simd_length(labelUp) > 1e-6 {
                q = rotation(from: simd_normalize(labelUp), to: Vec3(0, 0, -1), fallbackAxis: up) * q
            }
        }
        let lowest = shape.vertices.map { q.act($0).y }.min()!
        return (q, -lowest)
    }

    /// The face a die shows while it sits in the tray waiting to be rolled.
    static func showcaseValue(_ kind: BodyKind) -> Int {
        switch kind {
        case .coin: 1
        case .d4: 4
        case .d6: 6
        case .d8: 8
        case .d10, .d10tens: 0
        case .d12: 12
        case .d20: 20
        }
    }

    // MARK: Mesh

    private static func make(_ kind: BodyKind, _ finish: DieFinish) -> SCNGeometry {
        let shape = DieShape.shape(for: kind)
        let isCoin = kind == .coin

        // Faces that carry artwork each get a cell in the atlas; plain faces
        // (the coin's rim) share one blank cell.
        let artFaces = shape.faces.indices.filter { !isCoin || shape.faces[$0].value != nil }
        let cellCount = artFaces.count + (isCoin ? 1 : 0)
        let columns = Int(ceil(sqrt(Double(cellCount))))
        let rows = Int(ceil(Double(cellCount) / Double(columns)))
        let atlasSize = CGSize(width: CGFloat(columns) * cell, height: CGFloat(rows) * cell)

        // One scale for the whole solid so every face is drawn alike.
        var reach = 0.0
        for i in artFaces {
            let f = shape.faces[i]
            for v in f.indices { reach = max(reach, simd_length(shape.vertices[v] - f.centroid)) }
        }
        let scale = (cell / 2 - padding) / CGFloat(reach)

        func cellCentre(_ slot: Int) -> CGPoint {
            CGPoint(x: (CGFloat(slot % columns) + 0.5) * cell, y: (CGFloat(slot / columns) + 0.5) * cell)
        }
        /// Position of a body-frame point on a face, in atlas pixels.
        func project(_ p: Vec3, on face: DieShape.Face, slot: Int) -> CGPoint {
            let right = simd_cross(face.up, face.normal)
            let d = p - face.centroid
            let c = cellCentre(slot)
            return CGPoint(x: c.x + CGFloat(simd_dot(d, right)) * scale, y: c.y - CGFloat(simd_dot(d, face.up)) * scale)
        }

        var positions: [SCNVector3] = []
        var normals: [SCNVector3] = []
        var uvs: [CGPoint] = []
        let blankSlot = cellCount - 1
        for (fi, face) in shape.faces.enumerated() {
            let slot = artFaces.firstIndex(of: fi)
            let corners = face.indices.map { shape.vertices[$0] }
            let n = SCNVector3(Float(face.normal.x), Float(face.normal.y), Float(face.normal.z))
            for k in 1..<(corners.count - 1) {
                for p in [corners[0], corners[k], corners[k + 1]] {
                    positions.append(SCNVector3(Float(p.x), Float(p.y), Float(p.z)))
                    normals.append(n)
                    let pixel = slot.map { project(p, on: face, slot: $0) } ?? cellCentre(blankSlot)
                    uvs.append(CGPoint(x: pixel.x / atlasSize.width, y: pixel.y / atlasSize.height))
                }
            }
        }
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: positions),
                SCNGeometrySource(normals: normals),
                SCNGeometrySource(textureCoordinates: uvs),
            ],
            elements: [SCNGeometryElement(indices: Array(0..<UInt16(positions.count)), primitiveType: .triangles)])

        // Artwork.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let atlas = UIGraphicsImageRenderer(size: atlasSize, format: format).image { renderer in
            let ctx = renderer.cgContext
            finish.body.setFill()
            ctx.fill(CGRect(origin: .zero, size: atlasSize))
            for (slot, fi) in artFaces.enumerated() {
                let face = shape.faces[fi]
                let outline = face.indices.map { project(shape.vertices[$0], on: face, slot: slot) }
                drawFace(ctx, kind: kind, shape: shape, face: face, outline: outline, centre: cellCentre(slot), finish: finish)
            }
        }

        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = atlas
        material.diffuse.mipFilter = .linear
        material.diffuse.maxAnisotropy = 8
        material.metalness.contents = finish.isMetal ? 1.0 : 0.0
        material.roughness.contents = finish.isMetal ? 0.30 : 0.32
        if !finish.isMetal {
            material.clearCoat.contents = 0.7
            material.clearCoatRoughness.contents = 0.12
        }
        geometry.materials = [material]
        return geometry
    }

    // MARK: Face artwork

    private static func font(_ size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .heavy)
        return UIFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: size)
    }

    private static func drawFace(
        _ ctx: CGContext, kind: BodyKind, shape: DieShape, face: DieShape.Face,
        outline: [CGPoint], centre: CGPoint, finish: DieFinish
    ) {
        let path = UIBezierPath()
        path.move(to: outline[0])
        outline.dropFirst().forEach { path.addLine(to: $0) }
        path.close()

        // Distance from the centre to the nearest edge decides label size.
        var inradius = CGFloat.infinity
        for i in outline.indices {
            let a = outline[i], b = outline[(i + 1) % outline.count]
            let length = hypot(b.x - a.x, b.y - a.y)
            inradius = min(inradius, abs((b.x - a.x) * (a.y - centre.y) - (a.x - centre.x) * (b.y - a.y)) / length)
        }

        // Soft shading: brighter in the middle, darker towards the edges, and
        // a pale line along each edge as if the corners were lightly worn.
        ctx.saveGState()
        ctx.addPath(path.cgPath)
        ctx.clip()
        let colors = [UIColor(white: 1, alpha: 0.10).cgColor, UIColor(white: 0, alpha: 0.16).cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(gradient, startCenter: centre, startRadius: inradius * 0.3,
                                   endCenter: centre, endRadius: inradius * 1.9, options: [.drawsAfterEndLocation])
        }
        ctx.addPath(path.cgPath)
        ctx.setStrokeColor(UIColor(white: 1, alpha: finish == .obsidian ? 0.22 : 0.34).cgColor)
        ctx.setLineWidth(7)
        ctx.setLineJoin(.round)
        ctx.strokePath()
        ctx.restoreGState()

        func label(_ text: String, at point: CGPoint, size: CGFloat, angle: CGFloat = 0, underline: Bool = false) {
            let attributed = NSAttributedString(string: text, attributes: [.font: font(size), .foregroundColor: finish.ink])
            let bounds = attributed.size()
            ctx.saveGState()
            ctx.translateBy(x: point.x, y: point.y)
            ctx.rotate(by: angle)
            // A hairline of shadow reads as engraving.
            let shade = NSAttributedString(string: text, attributes: [
                .font: font(size), .foregroundColor: UIColor(white: 0, alpha: 0.35),
            ])
            shade.draw(at: CGPoint(x: -bounds.width / 2 + size * 0.02, y: -bounds.height / 2 + size * 0.03))
            attributed.draw(at: CGPoint(x: -bounds.width / 2, y: -bounds.height / 2))
            if underline {
                finish.ink.setFill()
                let bar = CGRect(x: -bounds.width * 0.38, y: bounds.height * 0.40, width: bounds.width * 0.76, height: size * 0.09)
                UIBezierPath(roundedRect: bar, cornerRadius: size * 0.045).fill()
            }
            ctx.restoreGState()
        }

        switch kind {
        case .d6:
            guard let value = face.value else { return }
            let step = inradius * 0.52, r = inradius * 0.17
            let spots: [[(CGFloat, CGFloat)]] = [
                [(0, 0)],
                [(-1, -1), (1, 1)],
                [(-1, -1), (0, 0), (1, 1)],
                [(-1, -1), (1, -1), (-1, 1), (1, 1)],
                [(-1, -1), (1, -1), (0, 0), (-1, 1), (1, 1)],
                [(-1, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (1, 1)],
            ]
            for (dx, dy) in spots[value - 1] {
                let c = CGPoint(x: centre.x + dx * step, y: centre.y + dy * step)
                let pip = CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
                ctx.setFillColor(UIColor(white: 0, alpha: 0.30).cgColor)
                ctx.fillEllipse(in: pip.offsetBy(dx: r * 0.10, dy: r * 0.14))
                ctx.setFillColor(finish.ink.cgColor)
                ctx.fillEllipse(in: pip)
                ctx.setFillColor(UIColor(white: 1, alpha: 0.16).cgColor)
                ctx.fillEllipse(in: pip.insetBy(dx: r * 0.45, dy: r * 0.45).offsetBy(dx: -r * 0.2, dy: -r * 0.25))
            }

        case .d4:
            for index in face.indices {
                let corner = outline[face.indices.firstIndex(of: index)!]
                let toCorner = CGPoint(x: corner.x - centre.x, y: corner.y - centre.y)
                let point = CGPoint(x: centre.x + toCorner.x * 0.50, y: centre.y + toCorner.y * 0.50)
                // Rotate so the top of the digit points at its corner.
                let angle = atan2(toCorner.x, -toCorner.y)
                label("\(shape.vertexValues[index])", at: point, size: inradius * 0.80, angle: angle)
            }

        case .coin:
            guard let value = face.value else { return }
            let radius = inradius
            ctx.setStrokeColor(finish.ink.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(radius * 0.035)
            ctx.strokeEllipse(in: CGRect(x: centre.x - radius * 0.86, y: centre.y - radius * 0.86, width: radius * 1.72, height: radius * 1.72))
            // Beading around the rim.
            ctx.setFillColor(finish.ink.withAlphaComponent(0.7).cgColor)
            for k in 0..<48 {
                let a = CGFloat(k) / 48 * 2 * .pi
                let c = CGPoint(x: centre.x + cos(a) * radius * 0.93, y: centre.y + sin(a) * radius * 0.93)
                ctx.fillEllipse(in: CGRect(x: c.x - radius * 0.02, y: c.y - radius * 0.02, width: radius * 0.04, height: radius * 0.04))
            }
            let symbol = value == 1 ? "crown.fill" : "leaf.fill"
            let config = UIImage.SymbolConfiguration(pointSize: radius * 0.85, weight: .bold)
            if let image = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(finish.ink, renderingMode: .alwaysOriginal) {
                let fit = min(radius * 1.15 / image.size.width, radius * 1.0 / image.size.height)
                let size = CGSize(width: image.size.width * fit, height: image.size.height * fit)
                image.draw(in: CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2 - radius * 0.08,
                                      width: size.width, height: size.height))
            }
            label(value == 1 ? "HEADS" : "TAILS", at: CGPoint(x: centre.x, y: centre.y + radius * 0.58), size: radius * 0.17)

        default:
            guard let value = face.value else { return }
            let text = kind == .d10tens ? "\(value)0" : "\(value)"
            var size: CGFloat
            switch kind {
            case .d8: size = inradius * 1.15
            case .d10: size = inradius * 1.25
            case .d10tens: size = inradius * 0.95
            case .d12: size = inradius * 1.0
            default: size = inradius * 1.05
            }
            if text.count > 1 && kind != .d10tens { size *= 0.82 }
            // 6 and 9 are told apart by a bar underneath.
            let ambiguous = (value == 6 || value == 9) && kind != .d10tens
            var point = centre
            if kind == .d10 || kind == .d10tens {
                // Sit the number in the broad part of the kite.
                point.y += inradius * 0.22
            }
            label(text, at: point, size: size, underline: ambiguous)
        }
    }
}

/// A studio-style reflection map: dark room, a few soft light panels.
@MainActor
enum EnvironmentArt {
    static let image: UIImage = {
        let size = CGSize(width: 1024, height: 512)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let ctx = renderer.cgContext
            let colors = [
                UIColor(white: 0.62, alpha: 1).cgColor, UIColor(white: 0.20, alpha: 1).cgColor,
                UIColor(white: 0.05, alpha: 1).cgColor,
            ] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 0.45, 1])!
            ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            // Light panels near the top of the sphere (overhead).
            let panels: [(CGRect, CGFloat)] = [
                (CGRect(x: 90, y: 30, width: 260, height: 110), 1.0),
                (CGRect(x: 520, y: 50, width: 190, height: 80), 0.85),
                (CGRect(x: 800, y: 150, width: 120, height: 60), 0.55),
                (CGRect(x: 380, y: 170, width: 70, height: 40), 0.45),
            ]
            for (rect, level) in panels {
                ctx.setShadow(offset: .zero, blur: 40, color: UIColor(white: 1, alpha: level).cgColor)
                ctx.setFillColor(UIColor(white: 1, alpha: level).cgColor)
                ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 18).cgPath)
                ctx.fillPath()
            }
        }
    }()
}
