import Foundation
import CKernel

extension Frame {
    var dk: DKPlane { DKPlane(o: (o.x, o.y, o.z), x: (x.x, x.y, x.z), z: (z.x, z.y, z.z)) }
}
func v3(_ t: (Double, Double, Double)) -> Vec3 { Vec3(t.0, t.1, t.2) }
func arr(_ v: Vec3) -> [Double] { [v.x, v.y, v.z] }

/// A body from the modelling kernel. Never changes after it is made.
public final class Shape: @unchecked Sendable {
    let h: OpaquePointer
    init(_ h: OpaquePointer) { self.h = h }
    deinit { dk_free(h) }
    static func take(_ p: OpaquePointer?) throws -> Shape {
        guard let p else { throw Failure(kernelError()) }
        return Shape(p)
    }
    static func kernelError() -> String { let s = String(cString: dk_error()); return s.isEmpty ? "This operation didn't work" : s }

    public enum Part: Int, Codable, Sendable { case body = 0, face, edge, vertex }
    public enum FaceKind: Int, Sendable { case plane, cylinder, cone, sphere, torus, other }
    public enum EdgeKind: Int, Sendable { case line, arc, circle, ellipse, spline }
    public struct FaceInfo: Sendable { public var kind: FaceKind, area: Double, center: Vec3, normal: Vec3, radius: Double, axisO: Vec3, axisD: Vec3 }
    public struct EdgeInfo: Sendable { public var kind: EdgeKind, length: Double, start: Vec3, end: Vec3, mid: Vec3, center: Vec3, dir: Vec3, radius: Double, closed: Bool }
    public struct Mass: Sendable { public var volume: Double, area: Double, center: Vec3, inertia: [Double], lo: Vec3, hi: Vec3 }

    public var faceCount: Int { Int(dk_face_count(h)) }
    public var edgeCount: Int { Int(dk_edge_count(h)) }
    public var vertexCount: Int { Int(dk_vertex_count(h)) }
    public var solidCount: Int { Int(dk_solid_count(h)) }
    public var isValid: Bool { dk_valid(h) }
    public func faceName(_ i: Int) -> String { String(cString: dk_face_name(h, Int32(i))) }
    public func edgeName(_ i: Int) -> String { String(cString: dk_edge_name(h, Int32(i))) }

    public func face(_ i: Int) -> FaceInfo? {
        var f = DKFaceInfo()
        guard dk_face_info(h, Int32(i), &f) else { return nil }
        return FaceInfo(kind: FaceKind(rawValue: Int(f.type)) ?? .other, area: f.area, center: v3(f.center), normal: v3(f.normal), radius: f.radius, axisO: v3(f.axisO), axisD: v3(f.axisD))
    }
    public func edge(_ i: Int) -> EdgeInfo? {
        var e = DKEdgeInfo()
        guard dk_edge_info(h, Int32(i), &e) else { return nil }
        return EdgeInfo(kind: EdgeKind(rawValue: Int(e.type)) ?? .spline, length: e.length, start: v3(e.start), end: v3(e.end), mid: v3(e.mid), center: v3(e.center), dir: v3(e.dir), radius: e.radius, closed: e.closed)
    }
    public func vertex(_ i: Int) -> Vec3? {
        var p = [0.0, 0, 0]
        return dk_vertex(h, Int32(i), &p) ? Vec3(p[0], p[1], p[2]) : nil
    }
    public func mass() -> Mass? {
        var m = DKMass()
        guard dk_mass(h, &m) else { return nil }
        let i = m.inertia
        return Mass(volume: m.volume, area: m.area, center: v3(m.center), inertia: [i.0, i.1, i.2, i.3, i.4, i.5, i.6, i.7, i.8], lo: v3(m.lo), hi: v3(m.hi))
    }
    public func smoothChain(_ edge: Int) -> [Int] {
        var out = [Int32](repeating: 0, count: 256)
        let n = dk_tangent_edges(h, Int32(edge), &out, 256)
        return out.prefix(Int(n)).map(Int.init)
    }
    public func edges(ofFace f: Int) -> [Int] {
        var out = [Int32](repeating: 0, count: 1024)
        let n = dk_face_edges(h, Int32(f), &out, 1024)
        return out.prefix(Int(n)).map(Int.init)
    }
    public static func distance(_ a: Shape, _ ka: Part, _ ia: Int, _ b: Shape, _ kb: Part, _ ib: Int) -> (Double, Vec3, Vec3)? {
        var p = [0.0, 0, 0], q = [0.0, 0, 0]
        let d = dk_distance(a.h, Int32(ka.rawValue), Int32(ia), b.h, Int32(kb.rawValue), Int32(ib), &p, &q)
        return d < 0 ? nil : (d, Vec3(p[0], p[1], p[2]), Vec3(q[0], q[1], q[2]))
    }

    // MARK: Triangles

    public struct Display: Sendable {
        public var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = []
        public var triangles: [UInt32] = [], triangleFace: [Int32] = []
        public var edges: [[SIMD3<Float>]] = []
    }
    public func display(linear: Double, angular: Double = 0.35) throws -> Display {
        guard let p = dk_mesh(h, linear, angular) else { throw Failure(Self.kernelError()) }
        defer { dk_mesh_free(p) }
        let m = p.pointee
        var d = Display()
        let nv = Int(m.nv), nt = Int(m.nt)
        d.positions = (0..<nv).map { SIMD3(m.pos[3 * $0], m.pos[3 * $0 + 1], m.pos[3 * $0 + 2]) }
        d.normals = (0..<nv).map { SIMD3(m.nrm[3 * $0], m.nrm[3 * $0 + 1], m.nrm[3 * $0 + 2]) }
        d.triangles = (0..<(3 * nt)).map { UInt32(m.tri[$0]) }
        d.triangleFace = (0..<nt).map { m.triFace[$0] }
        d.edges = (0..<Int(m.ne)).map { e in (m.edgeStart[e]..<m.edgeStart[e + 1]).map { let i = Int($0) * 3; return SIMD3(m.edgePts[i], m.edgePts[i + 1], m.edgePts[i + 2]) } }
        return d
    }
    public func triMesh(linear: Double, angular: Double = 0.2) throws -> TriMesh {
        let d = try display(linear: linear, angular: angular)
        return TriMesh(positions: d.positions, triangles: d.triangles).welded(1e-4)
    }

    // MARK: Operations

    public func transformed(_ t: Transform, tag: String = "") throws -> Shape { try .take(dk_transform(h, t.m, tag)) }
    public func fillet(_ e: [Int], _ r: Double, tag: String) throws -> Shape { try .take(dk_fillet(h, e.map(Int32.init), Int32(e.count), r, tag)) }
    public func chamfer(_ e: [Int], _ d: Double, tag: String) throws -> Shape { try .take(dk_chamfer(h, e.map(Int32.init), Int32(e.count), d, tag)) }
    public func shell(_ f: [Int], _ t: Double, tag: String) throws -> Shape { try .take(dk_shell(h, f.map(Int32.init), Int32(f.count), t, tag)) }
    public func draft(_ f: [Int], from p: Frame, _ a: Double) throws -> Shape { var q = p.dk; return try .take(dk_draft(h, f.map(Int32.init), Int32(f.count), &q, a)) }
    public func offsetFaces(_ f: [Int], _ d: Double) throws -> Shape { try .take(dk_offset_faces(h, f.map(Int32.init), Int32(f.count), d)) }
    public func deletingFaces(_ f: [Int]) throws -> Shape { try .take(dk_delete_faces(h, f.map(Int32.init), Int32(f.count))) }
    public func split(by p: Frame, tag: String) throws -> Shape { var q = p.dk; return try .take(dk_split(h, &q, tag)) }
    public func solids() throws -> [Shape] {
        let n = solidCount
        return n <= 1 ? [self] : try (0..<n).map { try .take(dk_solid(h, Int32($0))) }
    }
    public enum Op: Int, Codable, CaseIterable, Sendable { case join = 0, cut, intersect }
    public func combine(_ op: Op, _ others: [Shape]) throws -> Shape {
        try .take(others.map { Optional($0.h) }.withUnsafeBufferPointer { b in
            b.baseAddress!.withMemoryRebound(to: OpaquePointer.self, capacity: b.count) { dk_boolean(Int32(op.rawValue), h, $0, Int32(b.count)) }
        })
    }

    public static func box(_ s: Vec3, tag: String) throws -> Shape { try .take(dk_box(s.x, s.y, s.z, tag)) }
    public static func cylinder(_ r1: Double, _ r2: Double, _ h: Double, tag: String) throws -> Shape { try .take(dk_cylinder(r1, r2, h, tag)) }
    public static func sphere(_ r: Double, tag: String) throws -> Shape { try .take(dk_sphere(r, tag)) }
    public static func torus(_ a: Double, _ b: Double, tag: String) throws -> Shape { try .take(dk_torus(a, b, tag)) }
    public static func coil(radius: Double, pitch: Double, height: Double, depth: Double, base: Double, tip: Double, left: Bool, tag: String) throws -> Shape {
        try .take(dk_coil(radius, pitch, height, depth, base, tip, left, tag))
    }

    // MARK: Files

    public static func read(_ path: String, tag: String) throws -> Shape { try .take(dk_read(path, tag)) }
    public static func from(_ m: TriMesh, tag: String) throws -> Shape {
        try .take(dk_from_triangles(m.positions.flatMap { [$0.x, $0.y, $0.z] }, Int32(m.positions.count), m.triangles.map(Int32.init), Int32(m.triangles.count / 3), tag))
    }
    public static func writeSTEP(_ list: [(shape: Shape, name: String, rgb: SIMD3<Float>)], to path: String) throws {
        let names = list.map { strdup($0.name) }
        defer { names.forEach { free($0) } }
        let hs = list.map(\.shape.h), rgb = list.flatMap { [$0.rgb.x, $0.rgb.y, $0.rgb.z] }
        let ns = names.map { UnsafePointer($0!) }
        guard dk_write_step(hs, ns, rgb, Int32(list.count), path) else { throw Failure(kernelError()) }
    }
    public static func writeIGES(_ list: [Shape], to path: String) throws {
        guard dk_write_iges(list.map(\.h), Int32(list.count), path) else { throw Failure(kernelError()) }
    }

    // MARK: Lines

    public struct Line: Sendable { public var kind: Int; public var points: [Vec2] }
    private static func lines(_ p: UnsafeMutablePointer<DKLines>?) throws -> [Line] {
        guard let p else { throw Failure(kernelError()) }
        defer { dk_lines_free(p) }
        let l = p.pointee
        return (0..<Int(l.n)).map { i in Line(kind: Int(l.kind[i]), points: (Int(l.start[i])..<Int(l.start[i + 1])).map { Vec2(l.pts[3 * $0], l.pts[3 * $0 + 1]) }) }
    }
    /// kind 0 sharp, 1 smooth, 2 outline, 3 hidden
    public static func drawing(_ list: [Shape], view: Frame, tolerance: Double) throws -> [Line] {
        var v = view.dk
        return try lines(dk_hidden_lines(list.map(\.h), Int32(list.count), &v, tolerance))
    }
    /// kind 1 when the outline is closed
    public func section(_ f: Frame, tolerance: Double) throws -> [Line] { var v = f.dk; return try Self.lines(dk_section(h, &v, tolerance)) }

    public enum Projected: Sendable { case line(Vec2, Vec2), arc(Vec2, Double, Double, Double), circle(Vec2, Double), spline([Vec2], closed: Bool) }
    public func project(edge: Int, on f: Frame) -> Projected? {
        var c = DKCurve(), v = f.dk
        var pts: UnsafeMutablePointer<DKLines>?
        guard dk_project_edge(h, Int32(edge), &v, &c, &pts) else { return nil }
        let q = c.v
        switch Int(c.kind) {
        case 0: return .line(Vec2(q.0, q.1), Vec2(q.2, q.3))
        case 1: return .arc(Vec2(q.0, q.1), q.2, q.3, q.4)
        case 2: return .circle(Vec2(q.0, q.1), q.2)
        default:
            guard let l = try? Self.lines(pts), var p = l.first?.points else { return nil }
            if q.0 != 0 { p.removeLast() }
            return .spline(p, closed: q.0 != 0)
        }
    }
}

/// The closed areas of a solved sketch, or a flat face used as a profile.
public final class Regions: @unchecked Sendable {
    let h: OpaquePointer
    public struct Item: Sendable { public var area: Double, point: Vec3, curves: [Int] }
    public let items: [Item]
    private init(_ p: OpaquePointer?) throws {
        guard let p else { throw Failure(Shape.kernelError()) }
        h = p
        items = (0..<Int(dk_regions_count(p))).map { i in
            var q = [0.0, 0, 0], ids = [Int32](repeating: 0, count: 4096)
            dk_region_point(p, Int32(i), &q)
            let n = dk_region_curves(p, Int32(i), &ids, 4096)
            return Item(area: dk_region_area(p, Int32(i)), point: Vec3(q[0], q[1], q[2]), curves: ids.prefix(Int(n)).map(Int.init).sorted())
        }
    }
    deinit { dk_regions_free(h) }

    public convenience init(_ s: Sketch, on f: Frame) throws {
        var p = f.dk
        try self.init(Self.withCurves(s, s.curves.filter { !$0.construction }, texts: true) { dk_regions(&p, $0, $1) })
    }
    public convenience init(face: Int, of s: Shape) throws { try self.init(dk_regions_of_face(s.h, Int32(face))) }
    public func body(_ i: Int) throws -> Shape { try .take(dk_region_body(h, Int32(i))) }

    static func withCurves<R>(_ s: Sketch, _ curves: [SketchCurve], texts: Bool = false, _ body: (UnsafePointer<DKCurve>, Int32) -> R) -> R {
        var keep: [UnsafeMutablePointer<Double>] = []
        defer { keep.forEach { $0.deallocate() } }
        func hold(_ p: [Vec2]) -> UnsafePointer<Double> {
            let b = UnsafeMutablePointer<Double>.allocate(capacity: max(1, p.count * 2))
            for (i, q) in p.enumerated() { b[2 * i] = q.x; b[2 * i + 1] = q.y }
            keep.append(b)
            return UnsafePointer(b)
        }
        var out: [DKCurve] = []
        for c in curves {
            var k = DKCurve()
            k.id = Int32(c.id)
            switch c.kind {
            case .line(let a, let b): let p = s.pos(a), q = s.pos(b); k.kind = 0; k.v = (p.x, p.y, q.x, q.y, 0, 0)
            case .arc(let m, let a, let b):
                let o = s.pos(m), (x, y) = s.arcAngles(o, s.pos(a), s.pos(b))
                k.kind = 1; k.v = (o.x, o.y, (s.pos(a) - o).length, x, y, 0)
            case .circle(let m, let r): let o = s.pos(m); k.kind = 2; k.v = (o.x, o.y, r, 0, 0, 0)
            case .ellipse(let m, let t, let r): let o = s.pos(m), d = s.pos(t) - o; k.kind = 3; k.v = (o.x, o.y, d.length, r, d.angle, 0)
            case .spline(let ids, let closed): k.kind = 4; k.v = (closed ? 1 : 0, 0, 0, 0, 0, 0); k.pts = hold(ids.map(s.pos)); k.npts = Int32(ids.count)
            }
            out.append(k)
        }
        if texts {
            for t in s.texts { for seg in t.outline where seg.count >= 2 {
                var k = DKCurve(); k.id = Int32(t.id); k.kind = 5; k.pts = hold(seg.map(t.placed)); k.npts = Int32(seg.count); out.append(k)
            } }
        }
        return out.isEmpty ? body([DKCurve()], 0) : out.withUnsafeBufferPointer { body($0.baseAddress!, Int32($0.count)) }
    }

    public func extrude(_ i: [Int], from: Double, to: Double, taper: Double, tag: String) throws -> Shape { try .take(dk_extrude(h, i.map(Int32.init), Int32(i.count), from, to, taper, tag)) }
    public func revolve(_ i: [Int], about o: Vec3, _ d: Vec3, from: Double, to: Double, tag: String) throws -> Shape {
        try .take(dk_revolve(h, i.map(Int32.init), Int32(i.count), arr(o), arr(d), from, to, tag))
    }
    public func sweep(_ i: [Int], along s: Sketch, _ curves: [SketchCurve], on f: Frame, tag: String) throws -> Shape {
        var p = f.dk
        return try .take(Self.withCurves(s, curves) { dk_sweep(h, i.map(Int32.init), Int32(i.count), &p, $0, $1, tag) })
    }
    public static func loft(_ l: [(Regions, Int)], ruled: Bool, tag: String) throws -> Shape {
        try .take(dk_loft(l.map(\.0.h), l.map { Int32($0.1) }, Int32(l.count), ruled, tag))
    }
}
