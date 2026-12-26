import Foundation

/// Fuses depth pictures taken from many sides into one surface.
///
/// Space is split into small cubes that store the distance to the nearest surface (a truncated signed distance
/// field). Every depth picture nudges those distances, so sensor noise averages out. Units are metres.
public final class ScanVolume: @unchecked Sendable {
    struct Key: Hashable { var x: Int32, y: Int32, z: Int32 }
    final class Block { var d = [Float](repeating: 1, count: 512), w = [Float](repeating: 0, count: 512), 
        /// Colour, and in the last place how much weight it has: not every distance comes with a colour.
        c = [SIMD4<Float>](repeating: .zero, count: 512) }
    public let voxel: Float
    let band: Float
    var blocks: [Key: Block] = [:]
    /// Points outside this box are ignored.
    public var box: (lo: SIMD3<Float>, hi: SIMD3<Float>)?
    public let maxBlocks: Int
    public private(set) var isFull = false
    public var blockCount: Int { blocks.count }

    public init(voxel: Float, maxBlocks: Int = 60_000) { self.voxel = voxel; band = voxel * 4; self.maxBlocks = maxBlocks }

    public struct Picture: @unchecked Sendable {
        public var width: Int, height: Int
        /// Metres along the camera's axis; 0 where unknown.
        public var depth: [Float]
        /// RGB at the depth picture's size, or empty.
        public var color: [SIMD3<UInt8>]
        public var fx: Float, fy: Float, cx: Float, cy: Float
        /// Camera to world: columns of a rotation, then the position. The camera looks along +z with y down.
        public var r: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), t: SIMD3<Float>
        public init(width: Int, height: Int, depth: [Float], color: [SIMD3<UInt8>] = [], fx: Float, fy: Float, cx: Float, cy: Float, r: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), t: SIMD3<Float>) {
            self.width = width; self.height = height; self.depth = depth; self.color = color; self.fx = fx; self.fy = fy; self.cx = cx; self.cy = cy; self.r = r; self.t = t
        }
    }

    public func add(_ p: Picture, near: Float = 0.1, far: Float = 3) {
        let size = voxel * 8
        // 1. Which cubes does this picture see a surface in?
        var hit = Set<Key>()
        var last: Key?
        for v in stride(from: 0, to: p.height, by: 2) { for u in stride(from: 0, to: p.width, by: 2) {
            let z = p.depth[v * p.width + u]
            guard z > near, z < far else { continue }
            let ray = SIMD3((Float(u) - p.cx) / p.fx, (Float(v) - p.cy) / p.fy, 1)
            for s in [-band, 0, band] {
                let q = ray * (z + s), w = p.r.0 * q.x + p.r.1 * q.y + p.r.2 * q.z + p.t
                if let b = box, any(w .< b.lo) || any(w .> b.hi) { continue }
                let k = (w / size).rounded(.down), key = Key(x: Int32(k.x), y: Int32(k.y), z: Int32(k.z))
                if key != last { hit.insert(key); last = key }
            }
        } }
        var work: [(Key, Block)] = []
        work.reserveCapacity(hit.count)
        for k in hit {
            if let b = blocks[k] { work.append((k, b)) }
            else if blocks.count < maxBlocks { let b = Block(); blocks[k] = b; work.append((k, b)) }
            else { isFull = true }
        }
        // 2. Update every voxel of those cubes from the depth it projects to.
        let chunk = max(1, work.count / 16 + 1), list = work, hasColor = p.color.count == p.depth.count
        DispatchQueue.concurrentPerform(iterations: (list.count + chunk - 1) / chunk) { c in
            for i in (c * chunk)..<min(list.count, (c + 1) * chunk) {
                let (k, b) = list[i]
                let base = SIMD3<Float>(Float(k.x), Float(k.y), Float(k.z)) * size - p.t
                let dx = p.r.0, dy = p.r.1, dz = p.r.2
                p.depth.withUnsafeBufferPointer { depth in
                    for n in 0..<512 {
                        let w = base + SIMD3<Float>(Float(n & 7), Float((n >> 3) & 7), Float(n >> 6)) * voxel
                        let z = (w * dz).sum()
                        guard z > near else { continue }
                        let fu = (w * dx).sum() / z * p.fx + p.cx, fv = (w * dy).sum() / z * p.fy + p.cy
                        let u = Int(fu.rounded()), v = Int(fv.rounded())
                        guard u >= 1, v >= 1, u < p.width - 1, v < p.height - 1 else { continue }
                        let at = v * p.width + u, m = depth[at]
                        guard m > near, m < far else { continue }
                        // Depth jumps at outlines smear; don't trust them.
                        let jump = max(abs(depth[at - 1] - m), abs(depth[at + 1] - m), abs(depth[at - p.width] - m), abs(depth[at + p.width] - m))
                        guard jump < max(band, 0.03 * m) else { continue }
                        let s = m - z
                        guard s > -band else { continue }
                        let d = min(1, s / band), wt = 1 / max(0.05, m * m), old = b.w[n]
                        b.d[n] = (b.d[n] * old + d * wt) / (old + wt)
                        if hasColor, abs(s) < band { let c = p.color[at], h = b.c[n].w; var q = (b.c[n] * h + SIMD4(Float(c.x), Float(c.y), Float(c.z), 0) * wt) / (h + wt); q.w = min(h + wt, 200); b.c[n] = q }
                        b.w[n] = min(old + wt, 200)
                    }
                }
            }
        }
    }

    /// The surface where the distance is zero (surface nets). `minWeight` drops places seen only briefly. Metres.
    public func mesh(minWeight: Float = 2) -> TriMesh {
        struct Cell: Hashable { var x: Int32, y: Int32, z: Int32 }
        var m = TriMesh(), ids: [Cell: UInt32] = [:]
        // Reads one voxel, crossing into the next cube when needed.
        func sample(_ k: Key, _ b: Block, _ x: Int, _ y: Int, _ z: Int) -> (Float, SIMD4<Float>)? {
            var q = b
            if x > 7 || y > 7 || z > 7 {
                guard let o = blocks[Key(x: k.x + (x > 7 ? 1 : 0), y: k.y + (y > 7 ? 1 : 0), z: k.z + (z > 7 ? 1 : 0))] else { return nil }
                q = o
            }
            let i = (x & 7) | (y & 7) << 3 | (z & 7) << 6
            return q.w[i] >= minWeight ? (q.d[i], q.c[i]) : nil
        }
        var faces: [(Cell, Int, Bool)] = []
        for (k, b) in blocks {
            for z in 0..<8 { for y in 0..<8 { for x in 0..<8 {
                var d = [Float](repeating: 0, count: 8), col = SIMD4<Float>.zero, neg = 0, ok = true
                for c in 0..<8 {
                    guard let s = sample(k, b, x + (c & 1), y + (c >> 1 & 1), z + (c >> 2)) else { ok = false; break }
                    d[c] = s.0; if s.1.w > 0 { var q = s.1; q.w = 1; col += q }; if s.0 < 0 { neg += 1 }
                }
                guard ok, neg > 0, neg < 8 else { continue }
                var sum = SIMD3<Float>.zero, n: Float = 0
                for a in 0..<8 { for bit in [1, 2, 4] where a & bit == 0 {
                    let e = a | bit
                    guard (d[a] < 0) != (d[e] < 0) else { continue }
                    let t = d[a] / (d[a] - d[e])
                    var q = SIMD3<Float>(Float(a & 1), Float(a >> 1 & 1), Float(a >> 2))
                    if bit == 1 { q.x = t } else if bit == 2 { q.y = t } else { q.z = t }
                    sum += q; n += 1
                } }
                let cell = Cell(x: k.x * 8 + Int32(x), y: k.y * 8 + Int32(y), z: k.z * 8 + Int32(z))
                ids[cell] = UInt32(m.positions.count)
                m.positions.append((SIMD3<Float>(Float(cell.x), Float(cell.y), Float(cell.z)) + sum / n) * voxel)
                let c = col.w > 0 ? col / col.w : SIMD4(170, 170, 170, 0)
                m.colors.append(SIMD3(UInt8(max(0, min(255, c.x))), UInt8(max(0, min(255, c.y))), UInt8(max(0, min(255, c.z)))))
                for (axis, e) in [1, 2, 4].enumerated() where (d[0] < 0) != (d[e] < 0) { faces.append((cell, axis, d[0] < 0)) }
            } } }
        }
        for (c, axis, inside) in faces {
            func at(_ u: Int32, _ v: Int32) -> UInt32? {
                switch axis {
                case 0: ids[Cell(x: c.x, y: c.y - u, z: c.z - v)]
                case 1: ids[Cell(x: c.x - v, y: c.y, z: c.z - u)]
                default: ids[Cell(x: c.x - u, y: c.y - v, z: c.z)]
                }
            }
            guard let a = at(0, 0), let b = at(1, 0), let e = at(1, 1), let f = at(0, 1) else { continue }
            m.triangles += inside ? [a, b, e, a, e, f] : [a, e, b, a, f, e]
        }
        return m
    }
}
