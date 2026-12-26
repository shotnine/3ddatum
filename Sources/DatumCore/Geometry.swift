import Foundation

public typealias Vec2 = SIMD2<Double>
public typealias Vec3 = SIMD3<Double>

public func dot(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.x + a.y * b.y }
public func cross(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.y - a.y * b.x }
public func dot(_ a: Vec3, _ b: Vec3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
public func cross(_ a: Vec3, _ b: Vec3) -> Vec3 {
    Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
public extension SIMD2 where Scalar == Double {
    var length: Double { (x * x + y * y).squareRoot() }
    var unit: Vec2 { let l = length; return l > 0 ? self / l : self }
    var left: Vec2 { Vec2(-y, x) }
    var angle: Double { atan2(y, x) }
    static func polar(_ a: Double, _ r: Double = 1) -> Vec2 { Vec2(cos(a) * r, sin(a) * r) }
}
public extension SIMD3 where Scalar == Double {
    var length: Double { dot(self, self).squareRoot() }
    var unit: Vec3 { let l = length; return l > 0 ? self / l : self }
}

/// A plane with its own x and y directions.
public struct Frame: Codable, Hashable, Sendable {
    public var o: Vec3, x: Vec3, z: Vec3
    public var y: Vec3 { cross(z, x) }
    public init(o: Vec3 = .zero, x: Vec3 = Vec3(1, 0, 0), z: Vec3 = Vec3(0, 0, 1)) {
        self.o = o; self.z = z.unit
        let q = x - self.z * dot(x, self.z)
        self.x = q.length > 1e-9 ? q.unit : Frame.anyX(self.z)
    }
    /// A frame that depends only on the plane itself, so sketches stay put when a face is rebuilt.
    public init(point: Vec3, normal: Vec3) {
        let n = normal.unit
        self.init(o: n * dot(point, n), x: Frame.anyX(n), z: n)
    }
    static func anyX(_ n: Vec3) -> Vec3 {
        if abs(n.z) > 0.9999 { return Vec3(1, 0, 0) }
        return cross(Vec3(0, 0, 1), n).unit
    }
    public static let xy = Frame()
    public static let xz = Frame(x: Vec3(1, 0, 0), z: Vec3(0, -1, 0))
    public static let yz = Frame(x: Vec3(0, 1, 0), z: Vec3(1, 0, 0))
    public func to3D(_ p: Vec2) -> Vec3 { o + x * p.x + y * p.y }
    public func to2D(_ p: Vec3) -> Vec2 { Vec2(dot(p - o, x), dot(p - o, y)) }
    public func height(_ p: Vec3) -> Double { dot(p - o, z) }
    public func moved(_ d: Double) -> Frame { Frame(o: o + z * d, x: x, z: z) }
    /// Where a ray meets the plane.
    public func hit(_ from: Vec3, _ dir: Vec3) -> Vec3? {
        let k = dot(dir, z)
        guard abs(k) > 1e-9 else { return nil }
        return from + dir * (dot(o - from, z) / k)
    }
}

/// Rigid moves, mirrors and uniform scaling: a row-major 3 × 4 matrix.
public struct Transform: Codable, Hashable, Sendable {
    public var m: [Double]
    public init(_ m: [Double]) { self.m = m }
    public static let identity = Transform([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0])
    public static func move(_ d: Vec3) -> Transform { Transform([1, 0, 0, d.x, 0, 1, 0, d.y, 0, 0, 1, d.z]) }
    public static func rotate(_ angle: Double, about o: Vec3, _ axis: Vec3) -> Transform {
        let a = axis.unit, c = cos(angle), s = sin(angle), t = 1 - c
        let r = [t*a.x*a.x + c, t*a.x*a.y - s*a.z, t*a.x*a.z + s*a.y,
                 t*a.x*a.y + s*a.z, t*a.y*a.y + c, t*a.y*a.z - s*a.x,
                 t*a.x*a.z - s*a.y, t*a.y*a.z + s*a.x, t*a.z*a.z + c]
        return linear(r, about: o)
    }
    public static func scale(_ k: Double, about o: Vec3) -> Transform { linear([k, 0, 0, 0, k, 0, 0, 0, k], about: o) }
    public static func mirror(_ f: Frame) -> Transform {
        let n = f.z
        return linear([1 - 2*n.x*n.x, -2*n.x*n.y, -2*n.x*n.z, -2*n.x*n.y, 1 - 2*n.y*n.y, -2*n.y*n.z, -2*n.x*n.z, -2*n.y*n.z, 1 - 2*n.z*n.z], about: f.o)
    }
    /// Takes the XY plane to the frame.
    public static func place(_ f: Frame) -> Transform {
        let y = f.y
        return Transform([f.x.x, y.x, f.z.x, f.o.x, f.x.y, y.y, f.z.y, f.o.y, f.x.z, y.z, f.z.z, f.o.z])
    }
    private static func linear(_ r: [Double], about o: Vec3) -> Transform {
        let q = Vec3(r[0]*o.x + r[1]*o.y + r[2]*o.z, r[3]*o.x + r[4]*o.y + r[5]*o.z, r[6]*o.x + r[7]*o.y + r[8]*o.z)
        let d = o - q
        return Transform([r[0], r[1], r[2], d.x, r[3], r[4], r[5], d.y, r[6], r[7], r[8], d.z])
    }
    public func apply(_ p: Vec3) -> Vec3 {
        Vec3(m[0]*p.x + m[1]*p.y + m[2]*p.z + m[3], m[4]*p.x + m[5]*p.y + m[6]*p.z + m[7], m[8]*p.x + m[9]*p.y + m[10]*p.z + m[11])
    }
    public func then(_ b: Transform) -> Transform {
        var r = [Double](repeating: 0, count: 12)
        for i in 0..<3 { for j in 0..<4 {
            r[i*4+j] = b.m[i*4]*m[j] + b.m[i*4+1]*m[4+j] + b.m[i*4+2]*m[8+j] + (j == 3 ? b.m[i*4+3] : 0)
        } }
        return Transform(r)
    }
}

public struct Failure: Error, LocalizedError, Hashable, Sendable {
    public var text: String
    public init(_ t: String) { text = t }
    public var errorDescription: String? { text }
}
