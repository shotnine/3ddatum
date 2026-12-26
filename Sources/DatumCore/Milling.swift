import Foundation

/// Toolpaths for a 3-axis mill or router, worked out on a height map of the part, so the tool
/// stays out of it. Next to walls it may leave up to one grid step (a sixteenth of the tool) of material.
public struct Milling: Sendable {
    public enum Cutter: String, Codable, CaseIterable, Sendable { case flat, ball }
    public struct Setup: Codable, Hashable, Sendable {
        public var cutter = Cutter.flat
        public var diameter = 3.0, stepDown = 1.0, stepOver = 0.4
        public var feed = 600.0, plunge = 200.0, rpm = 12000.0
        /// Clear height over the stock, stock around the part, and material left by roughing.
        public var safe = 5.0, margin = 2.0, leave = 0.2
        public var rough = true, finish = true
        /// Finishing lines are this far apart.
        public var finishStep = 0.4
        public init() {}
    }
    public struct Move: Sendable { public var p: Vec3; public var rapid: Bool }
    public var moves: [Move] = []
    public var setup: Setup
    public var stock: (lo: Vec3, hi: Vec3) = (.zero, .zero)
    public var seconds = 0.0

    struct Grid {
        var nx: Int, ny: Int, o: Vec2, h: Double, z: [Double]
        func pos(_ i: Int, _ j: Int) -> Vec2 { o + Vec2(Double(i), Double(j)) * h }
    }

    /// The part's top must be along +Z. Coordinates come out with the stock's top centre at zero.
    public init(_ mesh: TriMesh, _ s: Setup) throws {
        setup = s
        guard s.diameter > 0, s.stepDown > 0, s.stepOver > 0.02, s.stepOver <= 1, s.finishStep > 0, s.feed > 0, s.plunge > 0 else { throw Failure("Tool sizes and speeds must be more than zero") }
        let (a, b) = mesh.bounds, r = s.diameter / 2
        let c = Vec3(Double(a.x + b.x) / 2, Double(a.y + b.y) / 2, Double(b.z))
        let half = Vec2(Double(b.x - a.x), Double(b.y - a.y)) / 2, deep = Double(a.z - b.z)
        stock = (Vec3(-half.x - s.margin, -half.y - s.margin, deep), Vec3(half.x + s.margin, half.y + s.margin, 0))
        // The tool may run off the stock by a little more than its radius.
        let ext = half + Vec2(repeating: s.margin + r * 1.2)
        let h = max(min(s.diameter / 16, 0.25), max(ext.x, ext.y) * 2 / 900)
        var g = Grid(nx: Int(ext.x * 2 / h) + 2, ny: Int(ext.y * 2 / h) + 2, o: -ext, h: h, z: [])
        g.z = Self.heights(mesh, c, g, floor: deep)
        let tool = Self.offset(g, r, s.cutter)
        if s.rough {
            var z = -s.stepDown
            while true {
                let level = max(z, deep)
                clear(tool, level, r)
                if level <= deep + 1e-9 { break }
                z -= s.stepDown
            }
        }
        if s.finish { scan(tool, deep) }
        guard !moves.isEmpty else { throw Failure("There is nothing to cut with this tool") }
        var last = Vec3(0, 0, s.safe)
        for m in moves { seconds += (m.p - last).length / (m.rapid ? 3000 : m.p.z < last.z - 1e-6 && (m.p - last).length < 1.01 * abs(m.p.z - last.z) ? s.plunge : s.feed) * 60; last = m.p }
    }

    static func heights(_ m: TriMesh, _ c: Vec3, _ g: Grid, floor: Double) -> [Double] {
        var z = [Double](repeating: floor, count: g.nx * g.ny)
        for t in stride(from: 0, to: m.triangles.count, by: 3) {
            let p = (0..<3).map { k -> Vec3 in let q = m.positions[Int(m.triangles[t + k])]; return Vec3(Double(q.x), Double(q.y), Double(q.z)) - c }
            let u = Vec2(p[0].x, p[0].y), v = Vec2(p[1].x, p[1].y), w = Vec2(p[2].x, p[2].y), area = DatumCore.cross(v - u, w - u)
            if abs(area) < 1e-12 { continue }
            let lo = pointwiseMin(u, pointwiseMin(v, w)), hi = pointwiseMax(u, pointwiseMax(v, w))
            let i0 = max(0, Int(((lo.x - g.o.x) / g.h).rounded(.up))), i1 = min(g.nx - 1, Int((hi.x - g.o.x) / g.h))
            let j0 = max(0, Int(((lo.y - g.o.y) / g.h).rounded(.up))), j1 = min(g.ny - 1, Int((hi.y - g.o.y) / g.h))
            guard i0 <= i1, j0 <= j1 else { continue }
            for j in j0...j1 { for i in i0...i1 {
                let q = g.pos(i, j), a = DatumCore.cross(v - q, w - q) / area, b = DatumCore.cross(w - q, u - q) / area, e = 1 - a - b
                if a >= -1e-9, b >= -1e-9, e >= -1e-9 { z[j * g.nx + i] = max(z[j * g.nx + i], a * p[0].z + b * p[1].z + e * p[2].z) }
            } }
        }
        return z
    }
    /// How low the tool's tip can go at each place without touching the part.
    static func offset(_ g: Grid, _ r: Double, _ c: Cutter) -> Grid {
        let n = Int((r / g.h).rounded(.up))
        var disc: [(Int, Int, Double)] = []
        for j in -n...n { for i in -n...n { let d = Double(i * i + j * j).squareRoot() * g.h; if d < r + g.h { disc.append((i, j, c == .flat ? 0 : (max(0, r * r - d * d)).squareRoot() - r)) } } }
        var out = g
        let src = g.z, nx = g.nx, ny = g.ny
        out.z.withUnsafeMutableBufferPointer { buf in
            nonisolated(unsafe) let b = buf
            DispatchQueue.concurrentPerform(iterations: ny) { j in
                for i in 0..<nx {
                    var top = -Double.infinity
                    for (di, dj, lift) in disc { let x = i + di, y = j + dj; if x >= 0, y >= 0, x < nx, y < ny { top = max(top, src[y * nx + x] + lift) } }
                    b[j * nx + i] = top
                }
            }
        }
        return out
    }

    private mutating func go(_ p: Vec3, rapid: Bool = false) { moves.append(Move(p: p, rapid: rapid)) }
    private mutating func enter(_ p: Vec3) {
        if let l = moves.last?.p { go(Vec3(l.x, l.y, setup.safe), rapid: true) }
        go(Vec3(p.x, p.y, setup.safe), rapid: true); go(p)
    }

    /// Clears everything reachable at one depth with rings that work inwards from the edge of the free area.
    private mutating func clear(_ g: Grid, _ z: Double, _ r: Double) {
        let free = g.z.map { $0 + setup.leave <= z + 1e-9 || $0 <= z + 1e-9 && z <= stock.lo.z + 1e-9 }
        guard free.contains(true) else { return }
        let d = Self.distance(free, g)
        let step = setup.stepOver * setup.diameter, top = d.max() ?? 0
        var rings: [[Vec2]] = [], k = g.h
        while k < top { rings += Self.contours(d, g, k); k += step }
        guard !rings.isEmpty else { return }
        // Nearest ring next keeps the trips short.
        var at = moves.last.map { Vec2($0.p.x, $0.p.y) } ?? g.o
        while !rings.isEmpty {
            var best = (Double.infinity, 0, 0)
            for (i, q) in rings.enumerated() { for j in stride(from: 0, to: q.count, by: max(1, q.count / 40)) { let l = (q[j] - at).length; if l < best.0 { best = (l, i, j) } } }
            let q = rings.remove(at: best.1), start = q[best.2]
            // Stay down for a step to the neighbouring ring when nothing stands between.
            if best.0 < step * 1.6, let l = moves.last, abs(l.p.z - z) < 1e-9, Self.open(free, g, at, start) { go(Vec3(start.x, start.y, z)) } else { enter(Vec3(start.x, start.y, z)) }
            for i in 1..<max(2, q.count) where q.count > 1 { let p = q[(best.2 + i) % q.count]; go(Vec3(p.x, p.y, z)) }
            go(Vec3(start.x, start.y, z)); at = start
        }
        if let l = moves.last?.p { go(Vec3(l.x, l.y, setup.safe), rapid: true) }
    }
    static func open(_ f: [Bool], _ g: Grid, _ a: Vec2, _ b: Vec2) -> Bool {
        let n = max(1, Int((b - a).length / g.h * 2))
        return (0...n).allSatisfy { let p = (a + (b - a) * Double($0) / Double(n) - g.o) / g.h; let i = Int(p.x.rounded()), j = Int(p.y.rounded()); return i >= 0 && j >= 0 && i < g.nx && j < g.ny && f[j * g.nx + i] }
    }
    /// Exact distance from each free place to the nearest one that isn't (Felzenszwalb's two passes).
    static func distance(_ free: [Bool], _ g: Grid) -> [Double] {
        let inf = 1e12
        func pass(_ f: [Double]) -> [Double] {
            let n = f.count
            var v = [Int](repeating: 0, count: n), z = [Double](repeating: 0, count: n + 1), k = 0, out = f
            z[0] = -inf; z[1] = inf
            for q in 1..<max(1, n) {
                func s() -> Double { ((f[q] + Double(q * q)) - (f[v[k]] + Double(v[k] * v[k]))) / Double(2 * q - 2 * v[k]) }
                var x = s()
                while x <= z[k], k > 0 { k -= 1; x = s() }
                if x <= z[k] { v[k] = q } else { k += 1; v[k] = q; z[k] = x }
                z[k + 1] = inf
            }
            k = 0
            for q in 0..<n { while z[k + 1] < Double(q) { k += 1 }; out[q] = Double((q - v[k]) * (q - v[k])) + f[v[k]] }
            return out
        }
        var d = free.map { $0 ? inf : 0 }
        // The map's rim counts as a wall, so rings always close.
        for i in 0..<g.nx { d[i] = 0; d[(g.ny - 1) * g.nx + i] = 0 }
        for j in 0..<g.ny { d[j * g.nx] = 0; d[j * g.nx + g.nx - 1] = 0 }
        for j in 0..<g.ny { d.replaceSubrange((j * g.nx)..<((j + 1) * g.nx), with: pass(Array(d[(j * g.nx)..<((j + 1) * g.nx)]))) }
        for i in 0..<g.nx { let c = pass((0..<g.ny).map { d[$0 * g.nx + i] }); for j in 0..<g.ny { d[j * g.nx + i] = c[j] } }
        return d.map { $0.squareRoot() * g.h }
    }
    /// Closed lines where the map equals `v`.
    static func contours(_ d: [Double], _ g: Grid, _ v: Double) -> [[Vec2]] {
        // Each crossing sits on a grid edge: 2 × cell index, + 1 for vertical edges.
        var next: [Int: Int] = [:]
        func p(_ e: Int) -> Vec2 {
            let c = e / 2, i = c % g.nx, j = c / g.nx, a = d[c], b = d[e % 2 == 0 ? c + 1 : c + g.nx], t = (v - a) / (b - a)
            return g.pos(i, j) + (e % 2 == 0 ? Vec2(t, 0) : Vec2(0, t)) * g.h
        }
        for j in 0..<(g.ny - 1) { for i in 0..<(g.nx - 1) {
            let c = j * g.nx + i
            let m = (d[c] > v ? 1 : 0) | (d[c + 1] > v ? 2 : 0) | (d[c + g.nx + 1] > v ? 4 : 0) | (d[c + g.nx] > v ? 8 : 0)
            if m == 0 || m == 15 { continue }
            let B = 2 * c, R = 2 * (c + 1) + 1, T = 2 * (c + g.nx), L = 2 * c + 1
            // Lines run with the higher side on their left.
            switch m {
            case 1: next[B] = L; case 2: next[R] = B; case 3: next[R] = L; case 4: next[T] = R
            case 5: next[B] = L; next[T] = R
            case 6: next[T] = B; case 7: next[T] = L; case 8: next[L] = T; case 9: next[B] = T
            case 10: next[R] = B; next[L] = T
            case 11: next[R] = T; case 12: next[L] = R; case 13: next[B] = R; default: next[L] = B
            }
        } }
        var out: [[Vec2]] = []
        while let s = next.keys.first {
            var l: [Vec2] = [], e = s
            while let n = next.removeValue(forKey: e) { l.append(p(e)); e = n }
            if l.count > 3 { out.append(thin(l, g.h * 0.08)) }
        }
        return out
    }
    /// Drops points that lie on the straight line between their neighbours.
    static func thin(_ p: [Vec2], _ tol: Double) -> [Vec2] {
        guard p.count > 4 else { return p }
        var keep = [Bool](repeating: false, count: p.count), stack = [(0, p.count / 2), (p.count / 2, p.count - 1)]
        keep[0] = true; keep[p.count / 2] = true; keep[p.count - 1] = true
        while let (a, b) = stack.popLast() {
            guard b > a + 1 else { continue }
            let u = p[b] - p[a], l = u.length
            var top = tol, at = -1
            for i in (a + 1)..<b { let e = l > 1e-12 ? abs(DatumCore.cross(u / l, p[i] - p[a])) : (p[i] - p[a]).length; if e > top { top = e; at = i } }
            if at > 0 { keep[at] = true; stack += [(a, at), (at, b)] }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    /// Back-and-forth lines that follow the surface.
    private mutating func scan(_ g: Grid, _ deep: Double) {
        let every = max(1, Int((setup.finishStep / g.h).rounded()))
        var flip = false, first = true
        for j in stride(from: 1, to: g.ny - 1, by: every) {
            var line = (0..<g.nx).map { i -> Vec3 in let p = g.pos(i, j); return Vec3(p.x, p.y, max(deep, g.z[j * g.nx + i])) }
            if flip { line.reverse() }
            flip.toggle()
            // Straight runs need only their ends.
            var slim = [line[0]]
            for i in 1..<(line.count - 1) { let a = slim[slim.count - 1], b = line[i], c = line[i + 1]; if abs((c.z - b.z) - (b.z - a.z) * abs(c.x - b.x) / max(1e-9, abs(b.x - a.x))) > 1e-6 { slim.append(b) } }
            slim.append(line[line.count - 1])
            // Up a wall the tool rises first and then crosses; down one it crosses first.
            var safe = [slim[0]]
            for b in slim.dropFirst() {
                let a = safe[safe.count - 1]
                if abs(b.z - a.z) > 2 * abs(b.x - a.x) { safe.append(b.z > a.z ? Vec3(a.x, a.y, b.z) : Vec3(b.x, b.y, a.z)) }
                safe.append(b)
            }
            slim = safe
            if first { enter(slim[0]); first = false } else if let l = moves.last?.p { let z = max(l.z, slim[0].z); go(Vec3(l.x, l.y, z)); go(Vec3(slim[0].x, slim[0].y, z)); go(slim[0]) }
            for p in slim.dropFirst() { go(p) }
        }
        if let l = moves.last?.p { go(Vec3(l.x, l.y, setup.safe), rapid: true) }
    }

    /// Plain G-code that GRBL, LinuxCNC, Mach3 and most hobby controllers read.
    public func gcode(name: String) -> String {
        func n(_ v: Double) -> String { String(format: "%.3f", v == 0 ? 0 : v) }
        var s = "(\(name.filter { $0.isASCII && $0 != "(" && $0 != ")" }) - 3D Datum)\n(Tool: \(setup.cutter.rawValue) \(n(setup.diameter)) mm)\n(Zero: centre of the stock, on its top)\n(Stock: \(n(stock.hi.x - stock.lo.x)) x \(n(stock.hi.y - stock.lo.y)) x \(n(-stock.lo.z)) mm)\nG21 G90 G17 G94\nM3 S\(Int(setup.rpm))\nG0 Z\(n(setup.safe))\n"
        var last = Vec3(.infinity, .infinity, setup.safe), mode = "G0", feed = 0.0
        for m in moves {
            var w: [String] = []
            let g = m.rapid ? "G0" : "G1"
            if n(m.p.x) != n(last.x) { w.append("X" + n(m.p.x)) }
            if n(m.p.y) != n(last.y) { w.append("Y" + n(m.p.y)) }
            if n(m.p.z) != n(last.z) { w.append("Z" + n(m.p.z)) }
            if w.isEmpty { continue }
            let f = w.count == 1 && m.p.z < last.z && !m.rapid ? setup.plunge : setup.feed
            if g != mode { w.insert(g, at: 0); mode = g }
            if !m.rapid, f != feed { w.append("F\(Int(f))"); feed = f }
            s += w.joined(separator: " ") + "\n"
            last = m.p
        }
        return s + "M5\nM30\n"
    }
}
