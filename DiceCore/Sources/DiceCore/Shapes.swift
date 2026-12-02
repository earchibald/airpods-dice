import Foundation
import simd

/// A die the player can add to the pool.
public enum DieKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case d2, d4, d6, d8, d10, d12, d20, d100

    public var id: String { rawValue }

    public var sides: Int {
        switch self {
        case .d2: 2
        case .d4: 4
        case .d6: 6
        case .d8: 8
        case .d10: 10
        case .d12: 12
        case .d20: 20
        case .d100: 100
        }
    }

    public var label: String { rawValue }

    public var title: String {
        switch self {
        case .d2: "Coin (d2)"
        case .d100: "Percentile (d100)"
        default: rawValue
        }
    }

    /// Physical bodies that make up this die. A d100 is the classic pair of
    /// percentile d10s: one marked 00–90, one marked 0–9.
    public var bodies: [BodyKind] {
        switch self {
        case .d2: [.coin]
        case .d4: [.d4]
        case .d6: [.d6]
        case .d8: [.d8]
        case .d10: [.d10]
        case .d12: [.d12]
        case .d20: [.d20]
        case .d100: [.d10tens, .d10]
        }
    }
}

/// A physical solid that tumbles on the table.
public enum BodyKind: String, Codable, Sendable, CaseIterable {
    case coin, d4, d6, d8, d10, d10tens, d12, d20
}

/// Geometry, numbering and mass distribution of one solid. Units are metres,
/// centred on the centre of mass.
public struct DieShape: Sendable {
    public struct Face: Sendable {
        /// Vertex indices, counter-clockwise seen from outside.
        public let indices: [Int]
        public let normal: Vec3
        public let centroid: Vec3
        /// Number printed on the face; nil where a face carries no single
        /// number (coin rim, d4 faces).
        public let value: Int?
        /// Unit vector in the face plane pointing at the top of the label.
        public let up: Vec3
    }

    /// A body-frame direction that, when it points straight up, means `value`
    /// was rolled.
    public struct Readout: Sendable {
        public let direction: Vec3
        public let value: Int
    }

    public let kind: BodyKind
    public let vertices: [Vec3]
    public let faces: [Face]
    public let readouts: [Readout]
    /// d4 only: the number belonging to each vertex.
    public let vertexValues: [Int]
    /// Face normals and edge directions, unique up to sign, for the
    /// separating-axis test.
    public let satNormals: [Vec3]
    public let satEdges: [Vec3]
    public let boundingRadius: Double
    public let volume: Double
    /// Inertia tensor about the centre of mass divided by mass (m²).
    public let inertiaPerMass: simd_double3x3

    public static func shape(for kind: BodyKind) -> DieShape { cache[kind]! }

    private static let cache: [BodyKind: DieShape] =
        Dictionary(uniqueKeysWithValues: BodyKind.allCases.map { ($0, DieShape(kind: $0)) })

    /// Value shown when this body comes to rest with the given orientation,
    /// and how squarely (1 = perfectly flat) the winning direction points up.
    public func readout(orientation: Quat) -> (value: Int, alignment: Double) {
        var best = -Double.infinity
        var value = 0
        for r in readouts {
            let up = orientation.act(r.direction).y
            if up > best {
                best = up
                value = r.value
            }
        }
        return (value, best)
    }

    // MARK: Construction

    public static let coinSegments = 24
    public static let coinRadius = 0.0135
    public static let coinHalfThickness = 0.0011
    public static let coinChamfer = 0.0009

    private init(kind: BodyKind) {
        self.kind = kind
        let verts = DieShape.makeVertices(kind)
        vertices = verts
        boundingRadius = verts.map { simd_length($0) }.max()!

        let loops = DieShape.hullFaces(verts)
        let normals = loops.map { loop -> Vec3 in
            simd_normalize(simd_cross(verts[loop[1]] - verts[loop[0]], verts[loop[2]] - verts[loop[0]]))
        }
        let centroids = loops.map { loop in loop.reduce(Vec3.zero) { $0 + verts[$1] } / Double(loop.count) }
        let values = DieShape.faceValues(kind, normals: normals)

        var builtFaces: [Face] = []
        for (i, loop) in loops.enumerated() {
            let n = normals[i], c = centroids[i]
            var up: Vec3
            switch kind {
            case .d6:
                up = (verts[loop[0]] + verts[loop[1]]) / 2 - c
            case .d10, .d10tens:
                let apex = loop.max { abs(verts[$0].y) < abs(verts[$1].y) }!
                up = verts[apex] - c
            case .coin:
                up = abs(n.y) > 0.9 ? Vec3(0, 0, -1) : Vec3(0, 1, 0)
            default:
                up = verts[loop[0]] - c
            }
            up = simd_normalize(up - n * simd_dot(up, n))
            builtFaces.append(Face(indices: loop, normal: n, centroid: c, value: values[i], up: up))
        }
        faces = builtFaces

        switch kind {
        case .d4:
            vertexValues = Array(1...4)
            readouts = verts.enumerated().map { Readout(direction: simd_normalize($1), value: $0 + 1) }
        default:
            vertexValues = []
            readouts = builtFaces.compactMap { f in f.value.map { Readout(direction: f.normal, value: $0) } }
        }

        satNormals = DieShape.uniqueUpToSign(normals)
        var edges: [Vec3] = []
        for loop in loops {
            for k in loop.indices {
                edges.append(simd_normalize(verts[loop[(k + 1) % loop.count]] - verts[loop[k]]))
            }
        }
        satEdges = DieShape.uniqueUpToSign(edges)

        // Mass properties by decomposing into tetrahedra from the origin.
        var vol = 0.0
        var cov = simd_double3x3(0)
        func outer(_ a: Vec3, _ b: Vec3) -> simd_double3x3 {
            simd_double3x3(columns: (a * b.x, a * b.y, a * b.z))
        }
        for loop in loops {
            for k in 1..<(loop.count - 1) {
                let a = verts[loop[0]], b = verts[loop[k]], c = verts[loop[k + 1]]
                let v = simd_dot(a, simd_cross(b, c)) / 6
                let s = a + b + c
                vol += v
                cov += (v / 20) * (outer(a, a) + outer(b, b) + outer(c, c) + outer(s, s))
            }
        }
        volume = vol
        let trace = cov[0][0] + cov[1][1] + cov[2][2]
        inertiaPerMass = (1 / vol) * (simd_double3x3(diagonal: Vec3(repeating: trace)) - cov)
    }

    private static func makeVertices(_ kind: BodyKind) -> [Vec3] {
        let phi = (1 + 5.0.squareRoot()) / 2
        func scaled(_ raw: [Vec3], to radius: Double) -> [Vec3] {
            let m = raw.map { simd_length($0) }.max()!
            return raw.map { $0 * (radius / m) }
        }
        func signs(_ v: Vec3) -> [Vec3] {
            var out: [Vec3] = []
            for sx in [1.0, -1.0] {
                for sy in [1.0, -1.0] {
                    for sz in [1.0, -1.0] {
                        let p = Vec3(v.x * sx, v.y * sy, v.z * sz)
                        if !out.contains(where: { simd_length($0 - p) < 1e-9 }) { out.append(p) }
                    }
                }
            }
            return out
        }
        func cyclic(_ v: Vec3) -> [Vec3] {
            signs(v) + signs(Vec3(v.z, v.x, v.y)) + signs(Vec3(v.y, v.z, v.x))
        }

        switch kind {
        case .d4:
            return scaled([Vec3(1, 1, 1), Vec3(1, -1, -1), Vec3(-1, 1, -1), Vec3(-1, -1, 1)], to: 0.0155)
        case .d6:
            return scaled(signs(Vec3(1, 1, 1)), to: 0.018 * 3.0.squareRoot() / 2)
        case .d8:
            return scaled(cyclic(Vec3(1, 0, 0)), to: 0.0150)
        case .d12:
            return scaled(signs(Vec3(1, 1, 1)) + cyclic(Vec3(0, 1 / phi, phi)), to: 0.0158)
        case .d20:
            return scaled(cyclic(Vec3(0, 1, phi)), to: 0.0170)
        case .d10, .d10tens:
            // Pentagonal trapezohedron: two poles and a zig-zag ring of ten.
            // The ring offset follows from requiring each kite to be planar.
            let h = 1.0
            let c36 = cos(Double.pi / 5)
            let c = h * (1 - c36) / (1 + c36)
            var raw = [Vec3(0, h, 0), Vec3(0, -h, 0)]
            for k in 0..<10 {
                let a = Double(k) * .pi / 5
                raw.append(Vec3(cos(a), k % 2 == 0 ? c : -c, sin(a)))
            }
            return scaled(raw, to: 0.0160)
        case .coin:
            // Chamfered rim: the widest ring is a single knife edge at mid
            // height, so a coin cannot stand on its side the way a prism with
            // flat rim facets would.
            var raw: [Vec3] = []
            for (y, r) in [(coinHalfThickness, coinRadius - coinChamfer), (0, coinRadius), (-coinHalfThickness, coinRadius - coinChamfer)] {
                for k in 0..<coinSegments {
                    let a = Double(k) / Double(coinSegments) * 2 * .pi
                    raw.append(Vec3(r * cos(a), y, r * sin(a)))
                }
            }
            return raw
        }
    }

    /// Faces of the convex hull of `verts`, each as a counter-clockwise loop.
    private static func hullFaces(_ verts: [Vec3]) -> [[Int]] {
        let scale = verts.map { simd_length($0) }.max()!
        let eps = scale * 1e-7
        var loops: [[Int]] = []
        var seen: [Vec3] = []
        let n = verts.count
        for i in 0..<n {
            for j in (i + 1)..<n {
                for k in (j + 1)..<n {
                    let raw = simd_cross(verts[j] - verts[i], verts[k] - verts[i])
                    if simd_length(raw) < scale * scale * 1e-9 { continue }
                    var normal = simd_normalize(raw)
                    var offset = simd_dot(normal, verts[i])
                    var above = false, below = false
                    for v in verts {
                        let s = simd_dot(normal, v) - offset
                        if s > eps { above = true } else if s < -eps { below = true }
                        if above && below { break }
                    }
                    if above && below { continue }
                    if above {
                        normal = -normal
                        offset = -offset
                    }
                    if seen.contains(where: { simd_dot($0, normal) > 1 - 1e-9 }) { continue }
                    seen.append(normal)

                    let members = verts.indices.filter { abs(simd_dot(normal, verts[$0]) - offset) < eps }
                    let centre = members.reduce(Vec3.zero) { $0 + verts[$1] } / Double(members.count)
                    let u = simd_normalize(verts[members[0]] - centre)
                    let w = simd_cross(normal, u)
                    let sorted = members.sorted {
                        let a = verts[$0] - centre, b = verts[$1] - centre
                        return atan2(simd_dot(a, w), simd_dot(a, u)) < atan2(simd_dot(b, w), simd_dot(b, u))
                    }
                    loops.append(sorted)
                }
            }
        }
        return loops
    }

    private static func faceValues(_ kind: BodyKind, normals: [Vec3]) -> [Int?] {
        let n = normals.count
        func opposite(_ i: Int) -> Int { normals.firstIndex { simd_dot($0, normals[i]) < -1 + 1e-6 }! }

        switch kind {
        case .d4:
            return Array(repeating: nil, count: n)
        case .coin:
            return normals.map { $0.y > 0.9 ? 1 : ($0.y < -0.9 ? 2 : nil) }
        case .d10, .d10tens:
            // Odd digits around one pole, evens around the other, opposite
            // faces summing to nine.
            var values = [Int?](repeating: nil, count: n)
            let top = normals.indices.filter { normals[$0].y > 0 }
                .sorted { atan2(normals[$0].z, normals[$0].x) < atan2(normals[$1].z, normals[$1].x) }
            for (slot, face) in top.enumerated() {
                let v = [1, 7, 3, 9, 5][slot]
                values[face] = v
                values[opposite(face)] = 9 - v
            }
            return values
        case .d6, .d8, .d12, .d20:
            // Opposite faces sum to n + 1; alternate which side of each pair
            // takes the low number so highs and lows are spread around.
            var values = [Int?](repeating: nil, count: n)
            var pair = 0
            for i in 0..<n where values[i] == nil {
                let j = opposite(i)
                let low = pair + 1, high = n - pair
                values[i] = pair % 2 == 0 ? low : high
                values[j] = pair % 2 == 0 ? high : low
                pair += 1
            }
            return values
        }
    }

    private static func uniqueUpToSign(_ dirs: [Vec3]) -> [Vec3] {
        var out: [Vec3] = []
        for d in dirs where !out.contains(where: { abs(simd_dot($0, d)) > 1 - 1e-7 }) {
            out.append(d)
        }
        return out
    }
}
