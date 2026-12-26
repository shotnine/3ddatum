import Foundation

/// Static stress on a solid made of equal small cubes. A guide to where a part is weak, not a certificate:
/// cubes blunt thin walls and rounded corners.
public struct StressStudy: Sendable {
    public var voxel = 0.0
    public var dims = SIMD3<Int>(0, 0, 0)
    public var origin = Vec3.zero
    public var solid: [Bool] = []
    /// Per cube, MPa.
    public var stress: [Float] = []
    /// Per grid corner, mm.
    public var shift: [SIMD3<Float>] = []
    public var maxStress = 0.0, maxShift = 0.0
    public var converged = false
    public var count: Int { solid.lazy.filter { $0 }.count }

    /// `held` and `pushed` are triangle lists (three corners each) on the surface; the force in newtons is spread over the pushed ones.
    public init(_ mesh: TriMesh, held: [Vec3], pushed: [Vec3], force: Vec3, gravity: Vec3 = .zero, material: Material, resolution: Int = 40) throws {
        guard mesh.isClosed else { throw Failure("The body isn't closed") }
        guard !held.isEmpty else { throw Failure("Pick a face that is held in place") }
        guard force.length + gravity.length > 0 else { throw Failure("Set a force") }
        let (a, b) = mesh.bounds
        let lo = Vec3(Double(a.x), Double(a.y), Double(a.z)), size = Vec3(Double(b.x), Double(b.y), Double(b.z)) - lo
        // Whole cubes along the thinnest direction, so a plate keeps its true thickness.
        let rough = size.max() / Double(resolution), h = size.min() / max(1, (size.min() / rough).rounded())
        voxel = h; origin = lo
        dims = SIMD3(max(1, Int((size.x / h).rounded())), max(1, Int((size.y / h).rounded())), max(1, Int((size.z / h).rounded())))
        guard dims.x * dims.y * dims.z < 1_500_000 else { throw Failure("This body is too thin for its length to be studied") }
        solid = Self.fill(mesh, lo, h, dims)
        guard solid.contains(true) else { throw Failure("The body is too thin to study") }

        let nx = dims.x + 1, ny = dims.y + 1, nz = dims.z + 1, nodes = nx * ny * nz, dx = dims
        func node(_ i: Int, _ j: Int, _ k: Int) -> Int { i + nx * (j + ny * k) }
        let corner = [node(0,0,0), node(1,0,0), node(1,1,0), node(0,1,0), node(0,0,1), node(1,0,1), node(1,1,1), node(0,1,1)]
        var elems: [Int32] = [], cells: [Int] = [], used = [Bool](repeating: false, count: nodes)
        for k in 0..<dx.z { for j in 0..<dx.y { for i in 0..<dx.x { let c = i + dx.x * (j + dx.y * k); if solid[c] {
            cells.append(c); elems.append(Int32(node(i, j, k)))
            for q in corner { used[node(i, j, k) + q] = true }
        } } } }
        /// Corners of the solid nearest to points spread over some triangles.
        func near(_ t: [Vec3]) -> [Int: Double] {
            var w: [Int: Double] = [:]
            for q in stride(from: 0, to: t.count - 2, by: 3) {
                let e = t[q + 1] - t[q], f = t[q + 2] - t[q], area = DatumCore.cross(e, f).length / 2
                let n = min(200, max(1, Int(max(e.length, f.length, (f - e).length) / h * 1.5) + 1)), share = area / Double(n * n)
                for u in 0..<n { for v in 0..<n {
                    var x = (Double(u) + 0.5) / Double(n), y = (Double(v) + 0.5) / Double(n)
                    if x + y > 1 { x = 1 - x; y = 1 - y }
                    let g = (t[q] + e * x + f * y - lo) / h
                    var best = Double.infinity, at = -1
                    let c = SIMD3(Int(g.x.rounded()), Int(g.y.rounded()), Int(g.z.rounded()))
                    for k in max(0, c.z - 1)...max(max(0, c.z - 1), min(nz - 1, c.z + 1)) { for j in max(0, c.y - 1)...max(max(0, c.y - 1), min(ny - 1, c.y + 1)) { for i in max(0, c.x - 1)...max(max(0, c.x - 1), min(nx - 1, c.x + 1)) where i < nx && j < ny && k < nz && used[node(i, j, k)] {
                        let d = (Vec3(Double(i), Double(j), Double(k)) - g).length
                        if d < best { best = d; at = node(i, j, k) }
                    } } }
                    if at >= 0 { w[at, default: 0] += share }
                } }
            }
            return w
        }
        let hold = near(held), push = near(pushed)
        guard !hold.isEmpty else { throw Failure("The held face is too small to study") }
        if force.length > 0 { guard !push.isEmpty else { throw Failure("Pick a face that is pushed") } }
        var fixed = [Bool](repeating: false, count: nodes)
        for n in hold.keys { fixed[n] = true }
        var f = [Double](repeating: 0, count: nodes * 3)
        let total = push.values.reduce(0, +)
        for (n, w) in push { for d in 0..<3 { f[3 * n + d] += force[d] * w / total } }
        if gravity.length > 0 {   // m/s², density g/cm³ → N per cube
            let each = gravity * (material.density * 1e-6 * h * h * h / 8)
            for e in elems { for q in corner { for d in 0..<3 { f[3 * (Int(e) + q) + d] += each[d] } } }
        }
        for n in 0..<nodes where fixed[n] { for d in 0..<3 { f[3 * n + d] = 0 } }

        let K = Self.stiffness(material.young, material.poisson, h)
        var diag = [Double](repeating: 0, count: nodes * 3)
        for e in elems { for (c, q) in corner.enumerated() { for d in 0..<3 { diag[3 * (Int(e) + q) + d] += K[(3 * c + d) * 25] } } }
        // Cubes are grouped in slabs by layer; every second slab can be summed at the same time without clashes.
        var slabs: [Range<Int>] = [], s = 0
        let perLayer = nx * ny
        while s < elems.count { let layer = Int(elems[s]) / perLayer; var e = s; while e < elems.count, Int(elems[e]) / perLayer == layer { e += 1 }; slabs.append(s..<e); s = e }
        let layerOf = slabs.map { Int(elems[$0.lowerBound]) / perLayer }
        let groups = [0, 1].map { p in slabs.indices.filter { layerOf[$0] % 2 == p }.map { slabs[$0] } }
        func multiply(_ x: [Double], _ y: inout [Double]) {
            y.withUnsafeMutableBufferPointer { yb in
                nonisolated(unsafe) let y = yb
                y.update(repeating: 0)
                x.withUnsafeBufferPointer { xb in K.withUnsafeBufferPointer { kb in elems.withUnsafeBufferPointer { el in
                    nonisolated(unsafe) let x = xb, K = kb, el = el
                    for g in groups { DispatchQueue.concurrentPerform(iterations: g.count) { gi in
                        withUnsafeTemporaryAllocation(of: Double.self, capacity: 24) { u in
                            for e in g[gi] {
                                let b = Int(el[e])
                                for c in 0..<8 { let n = 3 * (b + corner[c]); u[3*c] = x[n]; u[3*c+1] = x[n+1]; u[3*c+2] = x[n+2] }
                                for c in 0..<8 { let n = 3 * (b + corner[c]); for d in 0..<3 { let row = (3 * c + d) * 24; var t = 0.0; for q in 0..<24 { t += K[row + q] * u[q] }; y[n + d] += t } }
                            }
                        }
                    } }
                } } }
                for n in 0..<nodes where fixed[n] { y[3*n] = 0; y[3*n+1] = 0; y[3*n+2] = 0 }
            }
        }
        // Conjugate gradients with a diagonal preconditioner.
        var u = [Double](repeating: 0, count: nodes * 3), r = f, z = r, Ap = u
        for i in z.indices { z[i] = diag[i] > 0 ? r[i] / diag[i] : 0 }
        var p = z, rz = zip(r, z).reduce(0) { $0 + $1.0 * $1.1 }
        let goal = r.reduce(0) { $0 + $1 * $1 } * 1e-10
        for _ in 0..<4000 {
            multiply(p, &Ap)
            var pAp = 0.0
            for i in p.indices { pAp += p[i] * Ap[i] }
            guard pAp > 0 else { break }
            let al = rz / pAp
            var rr = 0.0, next = 0.0
            for i in u.indices { u[i] += al * p[i]; r[i] -= al * Ap[i]; rr += r[i] * r[i]; z[i] = diag[i] > 0 ? r[i] / diag[i] : 0; next += r[i] * z[i] }
            if rr <= goal { converged = true; break }
            let be = next / rz
            rz = next
            for i in p.indices { p[i] = z[i] + be * p[i] }
        }
        guard u.allSatisfy(\.isFinite) else { throw Failure("The study didn't settle. Is part of the body loose?") }

        // Von Mises stress in the middle of each cube.
        stress = [Float](repeating: 0, count: solid.count)
        let D = Self.elastic(material.young, material.poisson)
        for (i, c) in cells.enumerated() {
            var e = [Double](repeating: 0, count: 6)
            for q in 0..<8 {
                let n = 3 * (Int(elems[i]) + corner[q]), g = Self.signs[q] / (4 * h)
                let v = Vec3(u[n], u[n + 1], u[n + 2])
                e[0] += g.x * v.x; e[1] += g.y * v.y; e[2] += g.z * v.z
                e[3] += g.y * v.x + g.x * v.y; e[4] += g.z * v.y + g.y * v.z; e[5] += g.z * v.x + g.x * v.z
            }
            let t = (0..<6).map { a in (0..<6).reduce(0.0) { $0 + D[a * 6 + $1] * e[$1] } }
            let vm = (0.5 * (pow(t[0] - t[1], 2) + pow(t[1] - t[2], 2) + pow(t[2] - t[0], 2)) + 3 * (t[3] * t[3] + t[4] * t[4] + t[5] * t[5])).squareRoot()
            stress[c] = Float(vm); maxStress = max(maxStress, vm)
        }
        shift = (0..<nodes).map { SIMD3(Float(u[3 * $0]), Float(u[3 * $0 + 1]), Float(u[3 * $0 + 2])) }
        for n in 0..<nodes { maxShift = max(maxShift, Double((shift[n] * shift[n]).sum()).squareRoot()) }
    }

    static let signs = [Vec3(-1,-1,-1), Vec3(1,-1,-1), Vec3(1,1,-1), Vec3(-1,1,-1), Vec3(-1,-1,1), Vec3(1,-1,1), Vec3(1,1,1), Vec3(-1,1,1)]
    static func elastic(_ E: Double, _ v: Double) -> [Double] {
        let k = E / ((1 + v) * (1 - 2 * v)), a = k * (1 - v), b = k * v, g = E / (2 * (1 + v))
        var d = [Double](repeating: 0, count: 36)
        for i in 0..<3 { for j in 0..<3 { d[i * 6 + j] = i == j ? a : b }; d[(i + 3) * 7] = g }
        return d
    }
    /// Stiffness of a cube, with extra bending shapes condensed out so thin parts don't come out too stiff.
    static func stiffness(_ E: Double, _ v: Double, _ h: Double) -> [Double] {
        let D = elastic(E, v), g = 1 / 3.0.squareRoot(), J = h * h * h / 8
        var K = [Double](repeating: 0, count: 33 * 33)
        for a in [-g, g] { for b in [-g, g] { for c in [-g, g] {
            var B = [Double](repeating: 0, count: 6 * 33)
            func fill(_ q: Int, _ d: Vec3) {
                B[3*q] = d.x; B[33 + 3*q + 1] = d.y; B[66 + 3*q + 2] = d.z
                B[99 + 3*q] = d.y; B[99 + 3*q + 1] = d.x; B[132 + 3*q + 1] = d.z; B[132 + 3*q + 2] = d.y; B[165 + 3*q] = d.z; B[165 + 3*q + 2] = d.x
            }
            for q in 0..<8 { let s = signs[q]; fill(q, Vec3(s.x * (1 + s.y * b) * (1 + s.z * c), s.y * (1 + s.x * a) * (1 + s.z * c), s.z * (1 + s.x * a) * (1 + s.y * b)) / (4 * h)) }
            fill(8, Vec3(-2 * a * 2 / h, 0, 0)); fill(9, Vec3(0, -2 * b * 2 / h, 0)); fill(10, Vec3(0, 0, -2 * c * 2 / h))
            for i in 0..<33 { for j in 0..<33 {
                var t = 0.0
                for m in 0..<6 where B[m * 33 + i] != 0 { for n in 0..<6 { t += B[m * 33 + i] * D[m * 6 + n] * B[n * 33 + j] } }
                K[i * 33 + j] += t * J
            } }
        } } }
        for p in stride(from: 32, through: 24, by: -1) { let d = K[p * 33 + p]; for i in 0..<p { let f = K[i * 33 + p] / d; for j in 0..<p { K[i * 33 + j] -= f * K[p * 33 + j] } } }
        return (0..<576).map { K[($0 / 24) * 33 + $0 % 24] }
    }
    /// Which cubes have their middle inside the mesh, by counting crossings along vertical lines.
    static func fill(_ m: TriMesh, _ lo: Vec3, _ h: Double, _ n: SIMD3<Int>) -> [Bool] {
        var hits = [[Double]](repeating: [], count: n.x * n.y)
        // A tiny sideways nudge keeps the lines off shared edges.
        let nudge = Vec2(h * 1.234e-4, h * 2.345e-4)
        for t in stride(from: 0, to: m.triangles.count, by: 3) {
            let p = (0..<3).map { k -> Vec3 in let q = m.positions[Int(m.triangles[t + k])]; return (Vec3(Double(q.x), Double(q.y), Double(q.z)) - lo) }
            let u = Vec2(p[0].x, p[0].y), v = Vec2(p[1].x, p[1].y), w = Vec2(p[2].x, p[2].y), area = DatumCore.cross(v - u, w - u)
            if abs(area) < 1e-14 { continue }
            let a = pointwiseMin(u, pointwiseMin(v, w)) / h - 0.5, b = pointwiseMax(u, pointwiseMax(v, w)) / h - 0.5
            let i0 = max(0, Int(a.x) - 1), i1 = min(n.x - 1, Int(b.x) + 1), j0 = max(0, Int(a.y) - 1), j1 = min(n.y - 1, Int(b.y) + 1)
            guard i0 <= i1, j0 <= j1 else { continue }
            for j in j0...j1 { for i in i0...i1 {
                let q = Vec2(Double(i) + 0.5, Double(j) + 0.5) * h + nudge
                let x = DatumCore.cross(v - q, w - q) / area, y = DatumCore.cross(w - q, u - q) / area, z = 1 - x - y
                if x >= 0, y >= 0, z >= 0 { hits[j * n.x + i].append(x * p[0].z + y * p[1].z + z * p[2].z) }
            } }
        }
        var out = [Bool](repeating: false, count: n.x * n.y * n.z)
        for c in hits.indices where hits[c].count > 1 {
            let z = hits[c].sorted()
            for q in stride(from: 0, to: z.count - 1, by: 2) { for k in 0..<n.z { let m = (Double(k) + 0.5) * h; if m > z[q], m < z[q + 1] { out[c + n.x * n.y * k] = true } } }
        }
        return out
    }

    /// Stress near a point of the surface.
    public func stress(at p: Vec3) -> Double {
        let g = (p - origin) / voxel
        let c = SIMD3(Int(g.x.rounded(.down)), Int(g.y.rounded(.down)), Int(g.z.rounded(.down)))
        var s = 0.0, w = 0.0
        for k in -1...1 { for j in -1...1 { for i in -1...1 {
            let q = SIMD3(c.x + i, c.y + j, c.z + k)
            guard q.x >= 0, q.y >= 0, q.z >= 0, q.x < dims.x, q.y < dims.y, q.z < dims.z else { continue }
            let n = q.x + dims.x * (q.y + dims.y * q.z)
            guard solid[n] else { continue }
            let d = (Vec3(Double(q.x), Double(q.y), Double(q.z)) + 0.5 - g).length, f = max(0, 1.6 - d)
            s += Double(stress[n]) * f; w += f
        } } }
        return w > 0 ? s / w : 0
    }
    public func shift(at p: Vec3) -> SIMD3<Float> {
        let g = (p - origin) / voxel
        let i = min(dims.x, max(0, Int(g.x.rounded()))), j = min(dims.y, max(0, Int(g.y.rounded()))), k = min(dims.z, max(0, Int(g.z.rounded())))
        return shift[i + (dims.x + 1) * (j + (dims.y + 1) * k)]
    }
}
