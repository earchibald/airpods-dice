import DiceCore
import UIKit
import simd

/// Hash-based value noise for procedural textures.
enum Noise {
    private static func hash(_ x: Int32, _ y: Int32, _ seed: UInt32) -> Float {
        var h = UInt32(bitPattern: x) &* 374_761_393 &+ UInt32(bitPattern: y) &* 668_265_263 &+ seed &* 2_246_822_519
        h = (h ^ (h >> 13)) &* 1_274_126_177
        h ^= h >> 16
        return Float(h & 0xFFFFFF) / Float(0xFFFFFF)
    }

    static func value(_ x: Float, _ y: Float, seed: UInt32 = 0) -> Float {
        let xf = x.rounded(.down), yf = y.rounded(.down)
        let xi = Int32(truncatingIfNeeded: Int(xf)), yi = Int32(truncatingIfNeeded: Int(yf))
        var tx = x - xf, ty = y - yf
        tx = tx * tx * (3 - 2 * tx)
        ty = ty * ty * (3 - 2 * ty)
        let a = hash(xi, yi, seed), b = hash(xi &+ 1, yi, seed)
        let c = hash(xi, yi &+ 1, seed), d = hash(xi &+ 1, yi &+ 1, seed)
        return (a + (b - a) * tx) * (1 - ty) + (c + (d - c) * tx) * ty
    }

    /// Fractal noise in 0…1.
    static func fbm(_ x: Float, _ y: Float, octaves: Int = 4, seed: UInt32 = 0) -> Float {
        var sum: Float = 0, amplitude: Float = 0.5, total: Float = 0
        var fx = x, fy = y
        for o in 0..<octaves {
            sum += amplitude * value(fx, fy, seed: seed &+ UInt32(o) &* 17)
            total += amplitude
            amplitude *= 0.5
            fx *= 2.03
            fy *= 2.03
        }
        return sum / total
    }
}

private func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
    a + (b - a) * min(1, max(0, t))
}

/// How a surface looks: bed textures, material numbers and the tray rim.
struct SurfaceLook {
    let diffuse: UIImage
    let normal: UIImage?
    let roughness: CGFloat
    let clearCoat: CGFloat
    let rimColor: UIColor
    let rimRoughness: CGFloat
    let rimMetalness: CGFloat
    /// Lowers the bed's brightness under bright rooms (dark beds keep 1).
    let key: CGFloat
}

@MainActor
enum SurfaceArt {
    private static var cache: [String: SurfaceLook] = [:]

    /// Two colours that stand for the surface in menus.
    static func swatch(_ kind: SurfaceKind) -> (UIColor, UIColor) {
        switch kind {
        case .hardwood: (UIColor(red: 0.62, green: 0.40, blue: 0.20, alpha: 1), UIColor(red: 0.30, green: 0.16, blue: 0.07, alpha: 1))
        case .marble: (UIColor(white: 0.94, alpha: 1), UIColor(white: 0.62, alpha: 1))
        case .glass: (UIColor(red: 0.16, green: 0.28, blue: 0.33, alpha: 1), UIColor(red: 0.04, green: 0.08, blue: 0.10, alpha: 1))
        case .felt: (UIColor(red: 0.11, green: 0.46, blue: 0.27, alpha: 1), UIColor(red: 0.04, green: 0.24, blue: 0.13, alpha: 1))
        case .craps: (UIColor(red: 0.06, green: 0.44, blue: 0.26, alpha: 1), UIColor(red: 0.62, green: 0.08, blue: 0.10, alpha: 1))
        case .velvet: (UIColor(red: 0.50, green: 0.06, blue: 0.14, alpha: 1), UIColor(red: 0.20, green: 0.02, blue: 0.06, alpha: 1))
        case .leather: (UIColor(red: 0.55, green: 0.33, blue: 0.17, alpha: 1), UIColor(red: 0.27, green: 0.14, blue: 0.06, alpha: 1))
        case .neoprene: (UIColor(red: 0.20, green: 0.22, blue: 0.26, alpha: 1), UIColor(red: 0.06, green: 0.07, blue: 0.08, alpha: 1))
        }
    }

    static func look(for kind: SurfaceKind, aspect: Double) -> SurfaceLook {
        let width = 640
        let height = max(64, Int((Double(width) * aspect).rounded()))
        let key = "\(kind.rawValue)-\(height)"
        if let hit = cache[key] { return hit }
        let look = make(kind, width: width, height: height)
        cache[key] = look
        return look
    }

    // MARK: Baking

    /// Evaluates `shade` per pixel. `x` runs 0…1 across the bed and `y` uses
    /// the same scale, so patterns are not stretched.
    private static func bake(
        width: Int, height: Int, bump: Float,
        _ shade: (Float, Float) -> (SIMD3<Float>, Float)
    ) -> (UIImage, UIImage?) {
        var colors = [UInt8](repeating: 255, count: width * height * 4)
        var heights = [Float](repeating: 0, count: bump > 0 ? width * height : 0)
        for py in 0..<height {
            for px in 0..<width {
                let (c, h) = shade(Float(px) / Float(width), Float(py) / Float(width))
                let i = (py * width + px) * 4
                colors[i] = UInt8(min(255, max(0, c.x * 255)))
                colors[i + 1] = UInt8(min(255, max(0, c.y * 255)))
                colors[i + 2] = UInt8(min(255, max(0, c.z * 255)))
                if bump > 0 { heights[py * width + px] = h }
            }
        }
        let diffuse = image(colors, width: width, height: height)
        guard bump > 0 else { return (diffuse, nil) }

        var normals = [UInt8](repeating: 255, count: width * height * 4)
        for py in 0..<height {
            for px in 0..<width {
                let l = heights[py * width + max(0, px - 1)], r = heights[py * width + min(width - 1, px + 1)]
                let u = heights[max(0, py - 1) * width + px], d = heights[min(height - 1, py + 1) * width + px]
                let n = simd_normalize(SIMD3<Float>((l - r) * bump, (u - d) * bump, 1))
                let i = (py * width + px) * 4
                normals[i] = UInt8((n.x * 0.5 + 0.5) * 255)
                normals[i + 1] = UInt8((n.y * 0.5 + 0.5) * 255)
                normals[i + 2] = UInt8((n.z * 0.5 + 0.5) * 255)
            }
        }
        return (diffuse, image(normals, width: width, height: height))
    }

    private static func image(_ bytes: [UInt8], width: Int, height: Int) -> UIImage {
        let data = CFDataCreate(nil, bytes, bytes.count)!
        let provider = CGDataProvider(data: data)!
        let cg = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return UIImage(cgImage: cg)
    }

    private static func overlay(_ base: UIImage, _ draw: (CGContext, CGSize) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: base.size, format: format).image { ctx in
            base.draw(at: .zero)
            draw(ctx.cgContext, base.size)
        }
    }

    // MARK: Surfaces

    private static func make(_ kind: SurfaceKind, width: Int, height: Int) -> SurfaceLook {
        let walnut = UIColor(red: 0.24, green: 0.13, blue: 0.07, alpha: 1)
        switch kind {
        case .hardwood:
            let (diffuse, _) = bake(width: width, height: height, bump: 0) { x, y in
                let planks: Float = 4
                let px = x * planks
                let index = px.rounded(.down)
                let local = px - index
                let offset = Noise.value(index * 7.3, 1.7, seed: 5)
                let gx = x * 6 + offset * 11, gy = y * 0.9 + offset * 7
                let n = Noise.fbm(gx * 4, gy * 0.8, octaves: 5, seed: 1)
                let rings = sin((gx * 9 + n * 6) * 2 * .pi) * 0.5 + 0.5
                let fine = Noise.fbm(x * 180, y * 6, octaves: 2, seed: 9)
                let tone = 0.50 * n + 0.22 * rings + 0.18 * offset + 0.10 * fine
                var c = mix(SIMD3(0.27, 0.14, 0.06), SIMD3(0.66, 0.43, 0.22), tone)
                if local < 0.010 || local > 0.990 { c *= 0.5 }
                return (c, 0)
            }
            return SurfaceLook(diffuse: diffuse, normal: nil, roughness: 0.38, clearCoat: 0.5,
                               rimColor: walnut, rimRoughness: 0.4, rimMetalness: 0, key: 1)

        case .marble:
            let (diffuse, _) = bake(width: width, height: height, bump: 0) { x, y in
                // Veins are bands of a sine across the slab, bent by gentle
                // turbulence. Too much turbulence closes them into loops.
                let t = Noise.fbm(x * 2.2, y * 2.2, octaves: 5, seed: 3)
                let vein = pow(1 - abs(sin((x * 1.1 + y * 0.9 + t * 1.15) * 2 * .pi)), 16)
                let t2 = Noise.fbm(x * 5, y * 5, octaves: 4, seed: 4)
                let fine = pow(1 - abs(sin((x * 2.6 - y * 1.9 + t2 * 0.9) * 2 * .pi)), 26)
                let cloud = Noise.fbm(x * 1.6 + 5, y * 1.6, octaves: 4, seed: 6)
                let base = mix(SIMD3(0.94, 0.93, 0.91), SIMD3(0.78, 0.79, 0.82), cloud * cloud * 1.3)
                return (mix(base, SIMD3(0.40, 0.41, 0.46), vein * 0.6 + fine * 0.28), 0)
            }
            return SurfaceLook(diffuse: diffuse, normal: nil, roughness: 0.14, clearCoat: 0.8,
                               rimColor: UIColor(red: 0.72, green: 0.56, blue: 0.28, alpha: 1),
                               rimRoughness: 0.3, rimMetalness: 1, key: 0.8)

        case .glass:
            let aspect = Float(height) / Float(width)
            let (diffuse, _) = bake(width: width, height: height, bump: 0) { x, y in
                let dx = x - 0.5, dy = (y - aspect / 2) / aspect
                let vignette = 1 - 1.3 * (dx * dx + dy * dy)
                let streak = pow(max(0, sin((x + y * 0.6) * 5)), 24) * 0.07
                let c = SIMD3<Float>(0.05, 0.11, 0.13) * (0.6 + 0.6 * vignette) + SIMD3(repeating: streak)
                return (c, 0)
            }
            return SurfaceLook(diffuse: diffuse, normal: nil, roughness: 0.05, clearCoat: 1,
                               rimColor: UIColor(white: 0.74, alpha: 1), rimRoughness: 0.35, rimMetalness: 1, key: 1)

        case .felt, .craps:
            let tint: SIMD3<Float> = kind == .felt ? SIMD3(0.08, 0.38, 0.21) : SIMD3(0.05, 0.36, 0.20)
            let baked = bake(width: width, height: height, bump: 1.6) { x, y in
                let fibre = Noise.fbm(x * 230, y * 230, octaves: 2, seed: 2)
                let cloud = Noise.fbm(x * 3, y * 3, octaves: 3, seed: 8)
                return (tint * (0.78 + 0.34 * fibre) * (0.88 + 0.24 * cloud), fibre)
            }
            if kind == .felt {
                return SurfaceLook(diffuse: baked.0, normal: baked.1, roughness: 1, clearCoat: 0,
                                   rimColor: UIColor(red: 0.30, green: 0.12, blue: 0.07, alpha: 1),
                                   rimRoughness: 0.35, rimMetalness: 0, key: 1)
            }
            let printed = overlay(baked.0) { ctx, size in drawCrapsLayout(ctx, size) }
            return SurfaceLook(diffuse: printed, normal: baked.1, roughness: 1, clearCoat: 0,
                               rimColor: UIColor(white: 0.06, alpha: 1), rimRoughness: 0.75, rimMetalness: 0, key: 1)

        case .velvet:
            let baked = bake(width: width, height: height, bump: 1.2) { x, y in
                let nap = Noise.fbm(x * 2.6, y * 2.6, octaves: 4, seed: 12)
                let fibre = Noise.fbm(x * 380, y * 380, octaves: 2, seed: 13)
                let c = SIMD3<Float>(0.40, 0.04, 0.11) * (0.50 + 0.95 * nap) * (0.90 + 0.2 * fibre)
                return (c, fibre)
            }
            return SurfaceLook(diffuse: baked.0, normal: baked.1, roughness: 0.9, clearCoat: 0,
                               rimColor: UIColor(red: 0.13, green: 0.08, blue: 0.06, alpha: 1),
                               rimRoughness: 0.4, rimMetalness: 0, key: 1)

        case .leather:
            let baked = bake(width: width, height: height, bump: 2.4) { x, y in
                let cells = 1 - abs(Noise.fbm(x * 70, y * 70, octaves: 3, seed: 21) - 0.5) * 2
                let wear = Noise.fbm(x * 2.5, y * 2.5, octaves: 3, seed: 22)
                let c = SIMD3<Float>(0.46, 0.26, 0.13) * (0.62 + 0.42 * cells) * (0.85 + 0.3 * wear)
                return (c, cells)
            }
            let stitched = overlay(baked.0) { ctx, size in
                let inset = size.width * 0.105
                ctx.setStrokeColor(UIColor(red: 0.93, green: 0.84, blue: 0.66, alpha: 0.9).cgColor)
                ctx.setLineWidth(size.width * 0.006)
                ctx.setLineCap(.round)
                ctx.setLineDash(phase: 0, lengths: [size.width * 0.02, size.width * 0.014])
                ctx.addPath(UIBezierPath(
                    roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset),
                    cornerRadius: size.width * 0.05).cgPath)
                ctx.strokePath()
            }
            return SurfaceLook(diffuse: stitched, normal: baked.1, roughness: 0.55, clearCoat: 0.15,
                               rimColor: UIColor(red: 0.30, green: 0.16, blue: 0.08, alpha: 1),
                               rimRoughness: 0.6, rimMetalness: 0, key: 1)

        case .neoprene:
            let baked = bake(width: width, height: height, bump: 1.4) { x, y in
                let weave = sin(x * .pi * 250) * sin(y * .pi * 250) * 0.5 + 0.5
                let cloud = Noise.fbm(x * 3, y * 3, octaves: 3, seed: 31)
                return (SIMD3<Float>(0.10, 0.11, 0.13) * (0.75 + 0.4 * weave) * (0.85 + 0.3 * cloud), weave)
            }
            let printed = overlay(baked.0) { ctx, size in
                let inset = size.width * 0.11
                let teal = UIColor(red: 0.20, green: 0.80, blue: 0.75, alpha: 0.75)
                ctx.setStrokeColor(teal.cgColor)
                ctx.setLineWidth(size.width * 0.005)
                ctx.addPath(UIBezierPath(
                    roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset),
                    cornerRadius: size.width * 0.03).cgPath)
                ctx.strokePath()
                // Hex grid, faint.
                ctx.setStrokeColor(teal.withAlphaComponent(0.10).cgColor)
                ctx.setLineWidth(size.width * 0.003)
                let r = size.width * 0.07
                var row = 0
                var cy = inset + r
                while cy < size.height - inset {
                    var cx = inset + r + (row % 2 == 0 ? 0 : r * 0.866)
                    while cx < size.width - inset - r * 0.5 {
                        let hex = UIBezierPath()
                        for k in 0..<6 {
                            let a = CGFloat(k) * .pi / 3 + .pi / 6
                            let p = CGPoint(x: cx + cos(a) * r * 0.5, y: cy + sin(a) * r * 0.5)
                            k == 0 ? hex.move(to: p) : hex.addLine(to: p)
                        }
                        hex.close()
                        ctx.addPath(hex.cgPath)
                        cx += r * 1.732
                    }
                    cy += r * 1.5
                    row += 1
                }
                ctx.strokePath()
            }
            return SurfaceLook(diffuse: printed, normal: baked.1, roughness: 0.85, clearCoat: 0,
                               rimColor: UIColor(white: 0.07, alpha: 1), rimRoughness: 0.8, rimMetalness: 0, key: 1)
        }
    }

    /// A simplified craps layout, sized to the bed: pass line, don't pass bar,
    /// field, come and the point boxes.
    private static func drawCrapsLayout(_ ctx: CGContext, _ size: CGSize) {
        let w = size.width, h = size.height
        let white = UIColor(white: 1, alpha: 0.88)
        let yellow = UIColor(red: 1.0, green: 0.84, blue: 0.25, alpha: 0.92)
        let red = UIColor(red: 0.90, green: 0.16, blue: 0.14, alpha: 0.95)
        let line = w * 0.006
        func font(_ s: CGFloat) -> UIFont {
            UIFont(descriptor: UIFont.systemFont(ofSize: s, weight: .heavy).fontDescriptor.withDesign(.serif)!, size: s)
        }
        func text(_ string: String, at centre: CGPoint, size s: CGFloat, color: UIColor, angle: CGFloat = 0) {
            let attributed = NSAttributedString(string: string, attributes: [
                .font: font(s), .foregroundColor: color, .kern: s * 0.08,
            ])
            let bounds = attributed.size()
            ctx.saveGState()
            ctx.translateBy(x: centre.x, y: centre.y)
            ctx.rotate(by: angle)
            attributed.draw(at: CGPoint(x: -bounds.width / 2, y: -bounds.height / 2))
            ctx.restoreGState()
        }
        func stroke(_ rect: CGRect, radius: CGFloat, color: UIColor = white) {
            ctx.setStrokeColor(color.cgColor)
            ctx.setLineWidth(line)
            ctx.addPath(UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath)
            ctx.strokePath()
        }

        let outer = CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: w * 0.10, dy: w * 0.10)
        let band = w * 0.105
        let pass = outer.insetBy(dx: band, dy: band)
        let bar = pass.insetBy(dx: band * 0.55, dy: band * 0.55)
        stroke(outer, radius: w * 0.07)
        stroke(pass, radius: w * 0.045)
        stroke(bar, radius: w * 0.03)

        text("PASS LINE", at: CGPoint(x: outer.midX, y: outer.maxY - band / 2), size: band * 0.52, color: white)
        text("PASS LINE", at: CGPoint(x: outer.minX + band / 2, y: outer.midY), size: band * 0.52, color: white, angle: -.pi / 2)
        text("PASS LINE", at: CGPoint(x: outer.maxX - band / 2, y: outer.midY), size: band * 0.52, color: white, angle: .pi / 2)
        text("DON'T PASS BAR", at: CGPoint(x: pass.midX, y: pass.maxY - band * 0.275), size: band * 0.26, color: white)

        // Point boxes along the top.
        let inner = bar.insetBy(dx: w * 0.02, dy: w * 0.02)
        let points = ["4", "5", "SIX", "8", "NINE", "10"]
        let boxHeight = inner.height * 0.13
        let boxWidth = inner.width / 3
        for (i, label) in points.enumerated() {
            let rect = CGRect(x: inner.minX + CGFloat(i % 3) * boxWidth, y: inner.minY + CGFloat(i / 3) * boxHeight,
                              width: boxWidth, height: boxHeight)
            stroke(rect, radius: 0)
            text(label, at: CGPoint(x: rect.midX, y: rect.midY), size: boxHeight * (label.count > 2 ? 0.36 : 0.52), color: white)
        }

        // Come.
        let come = CGRect(x: inner.minX, y: inner.minY + boxHeight * 2, width: inner.width, height: inner.height * 0.22)
        stroke(come, radius: 0)
        text("COME", at: CGPoint(x: come.midX, y: come.midY), size: come.height * 0.52, color: red)

        // Field.
        let field = CGRect(x: inner.minX, y: come.maxY, width: inner.width, height: inner.height * 0.30)
        stroke(field, radius: 0)
        text("FIELD", at: CGPoint(x: field.midX, y: field.maxY - field.height * 0.22), size: field.height * 0.24, color: white)
        let numbers = ["2", "3", "4", "9", "10", "11", "12"]
        let step = field.width / CGFloat(numbers.count)
        for (i, n) in numbers.enumerated() {
            let c = CGPoint(x: field.minX + step * (CGFloat(i) + 0.5), y: field.minY + field.height * 0.36)
            text(n, at: c, size: step * 0.52, color: yellow)
            if n == "2" || n == "12" {
                ctx.setStrokeColor(yellow.cgColor)
                ctx.setLineWidth(line * 0.8)
                ctx.strokeEllipse(in: CGRect(x: c.x - step * 0.46, y: c.y - step * 0.46, width: step * 0.92, height: step * 0.92))
            }
        }

        // Big 6 / 8 corner and "any seven" strip to fill the lower third.
        let lower = CGRect(x: inner.minX, y: field.maxY, width: inner.width, height: inner.maxY - field.maxY)
        stroke(lower, radius: 0)
        text("SEVEN", at: CGPoint(x: lower.midX, y: lower.midY - lower.height * 0.12), size: lower.height * 0.26, color: red)
        text("4 TO 1", at: CGPoint(x: lower.midX, y: lower.midY + lower.height * 0.22), size: lower.height * 0.13, color: white)
    }
}
