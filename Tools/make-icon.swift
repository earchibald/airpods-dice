// Renders the app icon. Run: swift Tools/make-icon.swift App/Assets.xcassets/AppIcon.appiconset/icon.png
import AppKit

let size = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
let s = CGFloat(size)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

// Felt-green backdrop.
let bg = CGGradient(colorsSpace: space, colors: [color(0.10, 0.46, 0.28), color(0.02, 0.14, 0.09)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(bg, startCenter: CGPoint(x: s * 0.42, y: s * 0.62), startRadius: 0,
                       endCenter: CGPoint(x: s * 0.5, y: s * 0.5), endRadius: s * 0.78, options: [.drawsAfterEndLocation])

// A d20 seen corner-on: hexagon outline around a central triangle.
let centre = CGPoint(x: s * 0.5, y: s * 0.5)
let radius = s * 0.36
func point(_ k: Int, _ r: CGFloat, offset: CGFloat = .pi / 2) -> CGPoint {
    let a = offset + CGFloat(k) * .pi / 3
    return CGPoint(x: centre.x + cos(a) * r, y: centre.y + sin(a) * r)
}
let hex = (0..<6).map { point($0, radius) }
let tri = [0, 2, 4].map { point($0, radius * 0.56, offset: -.pi / 2) }

ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.03), blur: s * 0.06, color: color(0, 0, 0, 0.55))
ctx.beginPath(); ctx.addLines(between: hex); ctx.closePath()
ctx.setFillColor(color(0.70, 0.07, 0.15)); ctx.fillPath()
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// Facets, lit from the upper left.
let shades: [CGFloat] = [0.16, 0.05, -0.10, -0.20, -0.08, 0.10]
for k in 0..<6 {
    let a = hex[k], b = hex[(k + 1) % 6]
    let inner = tri.min { hypot($0.x - (a.x + b.x) / 2, $0.y - (a.y + b.y) / 2) < hypot($1.x - (a.x + b.x) / 2, $1.y - (a.y + b.y) / 2) }!
    ctx.beginPath(); ctx.addLines(between: [a, b, inner]); ctx.closePath()
    let d = shades[k]
    ctx.setFillColor(d >= 0 ? color(1, 1, 1, d) : color(0, 0, 0, -d)); ctx.fillPath()
}
ctx.beginPath(); ctx.addLines(between: tri); ctx.closePath()
ctx.setFillColor(color(1, 1, 1, 0.10)); ctx.fillPath()

ctx.setStrokeColor(color(1, 0.86, 0.80, 0.55)); ctx.setLineWidth(s * 0.008); ctx.setLineJoin(.round)
ctx.beginPath(); ctx.addLines(between: hex); ctx.closePath(); ctx.strokePath()
ctx.beginPath(); ctx.addLines(between: tri); ctx.closePath(); ctx.strokePath()
for k in 0..<6 {
    let inner = tri.min { hypot($0.x - hex[k].x, $0.y - hex[k].y) < hypot($1.x - hex[k].x, $1.y - hex[k].y) }!
    ctx.beginPath(); ctx.move(to: hex[k]); ctx.addLine(to: inner); ctx.strokePath()
}

// The number.
let font = NSFont.systemFont(ofSize: s * 0.20, weight: .heavy)
let rounded = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: s * 0.20) ?? font
let text = NSAttributedString(string: "20", attributes: [.font: rounded, .foregroundColor: NSColor.white])
let line = CTLineCreateWithAttributedString(text)
let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
ctx.textPosition = CGPoint(x: centre.x - bounds.midX, y: centre.y - bounds.midY - s * 0.012)
CTLineDraw(line, ctx)

// Motion arcs: the roll comes from movement.
ctx.setLineCap(.round)
for (i, r) in [CGFloat(0.43), 0.475].enumerated() {
    ctx.setStrokeColor(color(1, 0.84, 0.36, i == 0 ? 0.95 : 0.55)); ctx.setLineWidth(s * 0.016)
    ctx.beginPath(); ctx.addArc(center: centre, radius: s * r, startAngle: .pi * 0.08, endAngle: .pi * 0.30, clockwise: false); ctx.strokePath()
    ctx.beginPath(); ctx.addArc(center: centre, radius: s * r, startAngle: .pi * 1.08, endAngle: .pi * 1.30, clockwise: false); ctx.strokePath()
}

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
