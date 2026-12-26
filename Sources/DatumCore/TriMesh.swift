import Foundation

/// A triangle mesh in millimetres, with optional colours. Used for scans, imports and printing.
public struct TriMesh: Sendable {
    public var positions: [SIMD3<Float>]
    public var triangles: [UInt32]
    /// One per position, or empty.
    public var colors: [SIMD3<UInt8>] = []
    public init(positions: [SIMD3<Float>] = [], triangles: [UInt32] = [], colors: [SIMD3<UInt8>] = []) { self.positions = positions; self.triangles = triangles; self.colors = colors }
    public var triangleCount: Int { triangles.count / 3 }
    public var bounds: (SIMD3<Float>, SIMD3<Float>) {
        var a = SIMD3<Float>(repeating: .infinity), b = -a
        for p in positions { a = pointwiseMin(a, p); b = pointwiseMax(b, p) }
        return positions.isEmpty ? (.zero, .zero) : (a, b)
    }
    static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> { SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
    static func len(_ a: SIMD3<Float>) -> Float { (a * a).sum().squareRoot() }

    public var volume: Double {
        var v = 0.0
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let a = positions[Int(triangles[t])], b = positions[Int(triangles[t + 1])], c = positions[Int(triangles[t + 2])]
            v += Double((a * Self.cross(b, c)).sum()) / 6
        }
        return v
    }
    public var normals: [SIMD3<Float>] {
        var n = [SIMD3<Float>](repeating: .zero, count: positions.count)
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let i = Int(triangles[t]), j = Int(triangles[t + 1]), k = Int(triangles[t + 2])
            let f = Self.cross(positions[j] - positions[i], positions[k] - positions[i])
            n[i] += f; n[j] += f; n[k] += f
        }
        return n.map { let l = Self.len($0); return l > 0 ? $0 / l : SIMD3(0, 0, 1) }
    }
    public func applying(_ t: Transform) -> TriMesh {
        var m = self
        m.positions = positions.map { let q = t.apply(Vec3(Double($0.x), Double($0.y), Double($0.z))); return SIMD3(Float(q.x), Float(q.y), Float(q.z)) }
        return m
    }
    public mutating func append(_ o: TriMesh) {
        let b = UInt32(positions.count)
        if colors.count == positions.count, o.colors.count == o.positions.count { colors += o.colors } else { colors = [] }
        positions += o.positions; triangles += o.triangles.map { $0 + b }
    }

    // MARK: Repair

    /// Joins points closer than `d` and drops triangles that collapse.
    public func welded(_ d: Float) -> TriMesh {
        struct Key: Hashable { var x: Int32, y: Int32, z: Int32 }
        var seen: [Key: UInt32] = [:]
        seen.reserveCapacity(positions.count)
        var out = TriMesh(), map = [UInt32](repeating: 0, count: positions.count)
        let hasColor = colors.count == positions.count
        for (i, p) in positions.enumerated() {
            let g = (p / d).rounded(.down), f = p / d - g
            var hit: UInt32?
            // Look in the neighbouring cell on each side that is close enough to matter.
            for dx in f.x < 0.5 ? [0, -1] : [0, 1] { for dy in f.y < 0.5 ? [0, -1] : [0, 1] { for dz in f.z < 0.5 ? [0, -1] : [0, 1] where hit == nil {
                if let q = seen[Key(x: Int32(clamping: Int(g.x) + dx), y: Int32(clamping: Int(g.y) + dy), z: Int32(clamping: Int(g.z) + dz))], Self.len(out.positions[Int(q)] - p) <= d { hit = q }
            } } }
            if let h = hit { map[i] = h; continue }
            map[i] = UInt32(out.positions.count)
            seen[Key(x: Int32(clamping: Int(g.x)), y: Int32(clamping: Int(g.y)), z: Int32(clamping: Int(g.z)))] = map[i]
            out.positions.append(p)
            if hasColor { out.colors.append(colors[i]) }
        }
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let a = map[Int(triangles[t])], b = map[Int(triangles[t + 1])], c = map[Int(triangles[t + 2])]
            if a != b && b != c && a != c { out.triangles += [a, b, c] }
        }
        return out
    }
    /// Drops points no triangle uses.
    public func compacted() -> TriMesh {
        var map = [UInt32](repeating: .max, count: positions.count), out = TriMesh()
        let hasColor = colors.count == positions.count
        for v in triangles {
            if map[Int(v)] == .max { map[Int(v)] = UInt32(out.positions.count); out.positions.append(positions[Int(v)]); if hasColor { out.colors.append(colors[Int(v)]) } }
            out.triangles.append(map[Int(v)])
        }
        return out
    }
    static func edgeKey(_ a: UInt32, _ b: UInt32) -> UInt64 { a < b ? UInt64(a) << 32 | UInt64(b) : UInt64(b) << 32 | UInt64(a) }

    /// Open edges: ones with a triangle on only one side, in the direction of that triangle.
    func openEdges() -> [(UInt32, UInt32)] {
        var count: [UInt64: Int32] = [:]
        count.reserveCapacity(triangles.count / 2)
        for t in stride(from: 0, to: triangles.count, by: 3) { for k in 0..<3 { count[Self.edgeKey(triangles[t + k], triangles[t + (k + 1) % 3]), default: 0] += 1 } }
        var out: [(UInt32, UInt32)] = []
        for t in stride(from: 0, to: triangles.count, by: 3) { for k in 0..<3 {
            let a = triangles[t + k], b = triangles[t + (k + 1) % 3]
            if count[Self.edgeKey(a, b)] == 1 { out.append((a, b)) }
        } }
        return out
    }
    public var isClosed: Bool { !triangles.isEmpty && openEdges().isEmpty }
    public var holeCount: Int { loops().count }
    func loops() -> [[UInt32]] {
        var next: [UInt32: [UInt32]] = [:]
        for (a, b) in openEdges() { next[a, default: []].append(b) }
        var out: [[UInt32]] = []
        while let s = next.keys.min() {
            var l = [s], at = s
            while let n = next[at]?.popLast() {
                if next[at]!.isEmpty { next[at] = nil }
                if n == s { break }
                // A figure-of-eight is split where it crosses itself.
                if let i = l.firstIndex(of: n) { out.append(Array(l[i...])); l.removeSubrange((i + 1)...); at = n; continue }
                l.append(n); at = n
            }
            next[s]?.isEmpty == true ? next[s] = nil : ()
            if l.count > 2 { out.append(l) } else if next[s] == nil { continue }
        }
        return out
    }
    /// Closes holes with up to `maxEdges` edges by a fan around their middle.
    public func fillingHoles(maxEdges: Int = .max) -> TriMesh {
        var m = self
        let hasColor = colors.count == positions.count
        for l in loops() where l.count <= maxEdges {
            if l.count == 3 { m.triangles += [l[2], l[1], l[0]]; continue }
            let c = l.reduce(SIMD3<Float>.zero) { $0 + positions[Int($1)] } / Float(l.count), i = UInt32(m.positions.count)
            m.positions.append(c)
            if hasColor { let s = l.reduce(SIMD3<Int>.zero) { let q = colors[Int($1)]; return $0 &+ SIMD3(Int(q.x), Int(q.y), Int(q.z)) }; m.colors.append(SIMD3(UInt8(s.x / l.count), UInt8(s.y / l.count), UInt8(s.z / l.count))) }
            for k in l.indices { m.triangles += [l[(k + 1) % l.count], l[k], i] }
        }
        return m
    }
    /// Keeps connected pieces with at least `share` of the biggest piece's triangles.
    public func keepingLargeParts(_ share: Double) -> TriMesh {
        var root = Array(0..<positions.count)
        func find(_ i: Int) -> Int { var i = i; while root[i] != i { root[i] = root[root[i]]; i = root[i] }; return i }
        for t in stride(from: 0, to: triangles.count, by: 3) { let a = find(Int(triangles[t])); root[find(Int(triangles[t + 1]))] = a; root[find(Int(triangles[t + 2]))] = a }
        var size: [Int: Int] = [:]
        for t in stride(from: 0, to: triangles.count, by: 3) { size[find(Int(triangles[t])), default: 0] += 1 }
        let least = Int(Double(size.values.max() ?? 0) * share)
        var m = self
        m.triangles = []
        for t in stride(from: 0, to: triangles.count, by: 3) where size[find(Int(triangles[t]))]! >= max(1, least) { m.triangles += triangles[t..<(t + 3)] }
        return m.compacted()
    }
    /// Taubin smoothing, which doesn't shrink the shape the way plain averaging does.
    public func smoothed(_ rounds: Int) -> TriMesh {
        var m = self
        var start = [Int32](repeating: 0, count: positions.count + 1)
        for v in triangles { start[Int(v) + 1] += 2 }
        for i in 1..<start.count { start[i] += start[i - 1] }
        var fill = start, near = [UInt32](repeating: 0, count: triangles.count * 2)
        for t in stride(from: 0, to: triangles.count, by: 3) { for k in 0..<3 {
            let v = Int(triangles[t + k])
            near[Int(fill[v])] = triangles[t + (k + 1) % 3]; near[Int(fill[v]) + 1] = triangles[t + (k + 2) % 3]; fill[v] += 2
        } }
        var fixed = [Bool](repeating: false, count: positions.count)
        for (a, b) in openEdges() { fixed[Int(a)] = true; fixed[Int(b)] = true }
        for r in 0..<(2 * rounds) {
            let k: Float = r % 2 == 0 ? 0.5 : -0.53, p = m.positions
            for v in p.indices where !fixed[v] && start[v] < start[v + 1] {
                var s = SIMD3<Float>.zero
                for i in start[v]..<start[v + 1] { s += p[Int(near[Int(i)])] }
                m.positions[v] = p[v] + (s / Float(start[v + 1] - start[v]) - p[v]) * k
            }
        }
        return m
    }
    /// Cuts away everything below the plane.
    public func cropped(above f: Frame) -> TriMesh {
        let o = SIMD3<Float>(Float(f.o.x), Float(f.o.y), Float(f.o.z)), n = SIMD3<Float>(Float(f.z.x), Float(f.z.y), Float(f.z.z))
        var m = self
        let h = positions.map { (($0 - o) * n).sum() }
        let hasColor = colors.count == positions.count
        var made: [UInt64: UInt32] = [:]
        func cut(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let k = Self.edgeKey(a, b)
            if let i = made[k] { return i }
            let t = h[Int(a)] / (h[Int(a)] - h[Int(b)]), i = UInt32(m.positions.count)
            m.positions.append(positions[Int(a)] + (positions[Int(b)] - positions[Int(a)]) * t)
            if hasColor { m.colors.append(colors[Int(t < 0.5 ? a : b)]) }
            made[k] = i
            return i
        }
        m.triangles = []
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let v = [triangles[t], triangles[t + 1], triangles[t + 2]]
            let up = v.map { h[Int($0)] >= 0 }, n = up.filter { $0 }.count
            if n == 3 { m.triangles += v }
            else if n == 1 { let i = up.firstIndex(of: true)!, a = v[i], b = v[(i + 1) % 3], c = v[(i + 2) % 3]; m.triangles += [a, cut(a, b), cut(a, c)] }
            else if n == 2 { let i = up.firstIndex(of: false)!, a = v[i], b = v[(i + 1) % 3], c = v[(i + 2) % 3]; let x = cut(b, a), y = cut(c, a); m.triangles += [x, b, c, x, c, y] }
        }
        return m.compacted()
    }

    /// Fewer triangles with little change in shape, by collapsing the least important edges (quadric error).
    public func simplified(to target: Int) -> TriMesh {
        guard triangleCount > target, target > 3 else { return self }
        var pos = positions.map { SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z)) }
        var tri = triangles.map(Int.init), alive = [Bool](repeating: true, count: triangleCount), left = triangleCount
        typealias Q = (Double, Double, Double, Double, Double, Double, Double, Double, Double, Double)
        func plus(_ a: Q, _ b: Q) -> Q { (a.0+b.0, a.1+b.1, a.2+b.2, a.3+b.3, a.4+b.4, a.5+b.5, a.6+b.6, a.7+b.7, a.8+b.8, a.9+b.9) }
        func err(_ q: Q, _ p: SIMD3<Double>) -> Double {
            let a = q.0*p.x*p.x + 2*q.1*p.x*p.y + 2*q.2*p.x*p.z + 2*q.3*p.x
            let b = q.4*p.y*p.y + 2*q.5*p.y*p.z + 2*q.6*p.y
            return a + b + q.7*p.z*p.z + 2*q.8*p.z + q.9
        }
        var quad = [Q](repeating: (0,0,0,0,0,0,0,0,0,0), count: pos.count)
        func plane(_ n: SIMD3<Double>, _ p: SIMD3<Double>, _ w: Double) -> Q {
            let d = -DatumCore.dot(n, p)
            return (n.x*n.x*w, n.x*n.y*w, n.x*n.z*w, n.x*d*w, n.y*n.y*w, n.y*n.z*w, n.y*d*w, n.z*n.z*w, n.z*d*w, d*d*w)
        }
        var around = [[Int32]](repeating: [], count: pos.count)
        for t in 0..<triangleCount {
            let a = tri[3*t], b = tri[3*t+1], c = tri[3*t+2]
            let x = DatumCore.cross(pos[b] - pos[a], pos[c] - pos[a]), l = x.length
            if l > 0 { let q = plane(x / l, pos[a], l); for v in [a, b, c] { quad[v] = plus(quad[v], q) } }
            for v in [a, b, c] { around[v].append(Int32(t)) }
        }
        for (a, b) in openEdges() {   // hold the rim of open scans in place
            let e = pos[Int(b)] - pos[Int(a)]
            guard let t = around[Int(a)].first(where: { t in let q = 3 * Int(t); return tri[q] == Int(b) || tri[q+1] == Int(b) || tri[q+2] == Int(b) }) else { continue }
            let q = 3 * Int(t), n = DatumCore.cross(pos[tri[q+1]] - pos[tri[q]], pos[tri[q+2]] - pos[tri[q]]).unit
            let w = plane(DatumCore.cross(e.unit, n).unit, pos[Int(a)], DatumCore.dot(e, e) * 50)
            quad[Int(a)] = plus(quad[Int(a)], w); quad[Int(b)] = plus(quad[Int(b)], w)
        }
        struct Item { var cost: Double, a: Int32, b: Int32, sa: UInt32, sb: UInt32 }
        var heap: [Item] = [], stamp = [UInt32](repeating: 0, count: pos.count)
        func push(_ i: Item) {
            heap.append(i); var k = heap.count - 1
            while k > 0, heap[(k - 1) / 2].cost > heap[k].cost { heap.swapAt(k, (k - 1) / 2); k = (k - 1) / 2 }
        }
        func pop() -> Item? {
            guard let f = heap.first else { return nil }
            let l = heap.removeLast()
            if !heap.isEmpty {
                heap[0] = l; var k = 0
                while true { var s = k; for c in [2*k+1, 2*k+2] where c < heap.count && heap[c].cost < heap[s].cost { s = c }; if s == k { break }; heap.swapAt(s, k); k = s }
            }
            return f
        }
        func best(_ a: Int, _ b: Int) -> (Double, SIMD3<Double>) {
            let q = plus(quad[a], quad[b])
            // Solve for the point with the least error; fall back to the ends or the middle.
            let d = q.0*(q.4*q.7 - q.5*q.5) - q.1*(q.1*q.7 - q.5*q.2) + q.2*(q.1*q.5 - q.4*q.2)
            var c = [(pos[a] + pos[b]) / 2, pos[a], pos[b]]
            if abs(d) > 1e-10 {
                let r = SIMD3(-q.3, -q.6, -q.8)
                let x = (r.x*(q.4*q.7 - q.5*q.5) - q.1*(r.y*q.7 - q.5*r.z) + q.2*(r.y*q.5 - q.4*r.z)) / d
                let y = (q.0*(r.y*q.7 - r.z*q.5) - r.x*(q.1*q.7 - q.5*q.2) + q.2*(q.1*r.z - r.y*q.2)) / d
                let z = (q.0*(q.4*r.z - q.5*r.y) - q.1*(q.1*r.z - r.y*q.2) + r.x*(q.1*q.5 - q.4*q.2)) / d
                let p = SIMD3(x, y, z)
                if (p - c[0]).length < 2 * (pos[a] - pos[b]).length { c.append(p) }
            }
            return c.map { (max(0, err(q, $0)), $0) }.min { $0.0 < $1.0 }!
        }
        func queue(_ a: Int, _ b: Int) { push(Item(cost: best(a, b).0 + 1e-9 * (pos[a] - pos[b]).length, a: Int32(a), b: Int32(b), sa: stamp[a], sb: stamp[b])) }
        for t in 0..<triangleCount { for k in 0..<3 { let a = tri[3*t+k], b = tri[3*t+(k+1)%3]; if a < b { queue(a, b) } } }
        var col = colors
        while left > target, let i = pop() {
            let a = Int(i.a), b = Int(i.b)
            guard stamp[a] == i.sa, stamp[b] == i.sb else { continue }
            let (_, p) = best(a, b)
            var na = Set<Int>(), nb = Set<Int>(), shared = 0, flips = false
            for (v, o) in [(a, b), (b, a)] {
                for t32 in around[v] where alive[Int(t32)] {
                    let t = 3 * Int(t32), x = [tri[t], tri[t+1], tri[t+2]]
                    for q in x where q != v { if v == a { na.insert(q) } else { nb.insert(q) } }
                    if x.contains(o) { if v == a { shared += 1 }; continue }
                    let n0 = DatumCore.cross(pos[x[1]] - pos[x[0]], pos[x[2]] - pos[x[0]]), m = x.map { $0 == v ? p : pos[$0] }
                    let n1 = DatumCore.cross(m[1] - m[0], m[2] - m[0])
                    if DatumCore.dot(n0, n1) < 0.2 * n0.length * n1.length { flips = true }
                }
            }
            // Two triangles share the edge, so only two common neighbours keep the surface a surface.
            if flips || na.intersection(nb).count > shared { continue }
            pos[a] = p; quad[a] = plus(quad[a], quad[b]); stamp[a] += 1; stamp[b] += 1
            if col.count == positions.count { let x = col[a], y = col[b]; col[a] = SIMD3(UInt8((Int(x.x) + Int(y.x)) / 2), UInt8((Int(x.y) + Int(y.y)) / 2), UInt8((Int(x.z) + Int(y.z)) / 2)) }
            for t32 in around[b] where alive[Int(t32)] {
                let t = Int(t32)
                if (0..<3).contains(where: { tri[3*t+$0] == a }) { alive[t] = false; left -= 1; continue }
                for k in 0..<3 where tri[3*t+k] == b { tri[3*t+k] = a }
                around[a].append(t32)
            }
            around[b] = []
            around[a].removeAll { !alive[Int($0)] }
            for v in na.union(nb) where v != a && v != b { queue(min(a, v), max(a, v)) }
        }
        var out = TriMesh(positions: pos.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) }, colors: col)
        for t in alive.indices where alive[t] { out.triangles += [UInt32(tri[3*t]), UInt32(tri[3*t+1]), UInt32(tri[3*t+2])] }
        return out.compacted()
    }
}

extension TriMesh {
    /// The biggest flat surface, such as the table under a scanned object. Its normal points to where most of the mesh is.
    public func mainPlane(tolerance: Float) -> (frame: Frame, share: Double)? {
        guard triangleCount > 20 else { return nil }
        var area: [Float] = [], mid: [SIMD3<Float>] = [], nor: [SIMD3<Float>] = [], total: Float = 0
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let a = positions[Int(triangles[t])], b = positions[Int(triangles[t + 1])], c = positions[Int(triangles[t + 2])], n = Self.cross(b - a, c - a), l = Self.len(n)
            guard l > 0 else { continue }
            area.append(l / 2); mid.append((a + b + c) / 3); nor.append(n / l); total += l / 2
        }
        let step = max(1, area.count / 4000), some = Array(stride(from: 0, to: area.count, by: step))
        var seed: UInt64 = 42, best: (Float, Int) = (0, -1)
        for _ in 0..<300 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let i = some[Int(seed >> 33) % some.count]
            var s: Float = 0
            for j in some where abs(((mid[j] - mid[i]) * nor[i]).sum()) < tolerance && (nor[j] * nor[i]).sum() > 0.9 { s += area[j] }
            if s > best.0 { best = (s, i) }
        }
        guard best.1 >= 0 else { return nil }
        // Average everything that agrees, twice, to settle on the true plane.
        var o = mid[best.1], n = nor[best.1], share: Float = 0
        for _ in 0..<3 {
            var so = SIMD3<Float>.zero, sn = SIMD3<Float>.zero; share = 0
            for j in area.indices where abs(((mid[j] - o) * n).sum()) < tolerance && (nor[j] * n).sum() > 0.85 { so += mid[j] * area[j]; sn += nor[j] * area[j]; share += area[j] }
            guard share > 0 else { return nil }
            o = so / share; n = sn / Self.len(sn)
        }
        var above = 0
        for m in mid { let h = ((m - o) * n).sum(); if h > tolerance { above += 1 } else if h < -tolerance { above -= 1 } }
        if above < 0 { n = -n }
        return (Frame(o: Vec3(Double(o.x), Double(o.y), Double(o.z)), z: Vec3(Double(n.x), Double(n.y), Double(n.z))), Double(share / total))
    }
}
