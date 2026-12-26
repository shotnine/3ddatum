import Foundation

/// The outer size of a part, written the way a print service asks for it.
public struct Extent: Codable, Hashable, Sendable {
    public var lo: Vec3, hi: Vec3
    public init(lo: Vec3, hi: Vec3) { self.lo = lo; self.hi = hi }
    /// Nothing for a mesh without points.
    public init?(_ m: TriMesh) {
        guard !m.positions.isEmpty else { return nil }
        let (a, b) = m.bounds
        self.init(lo: Vec3(Double(a.x), Double(a.y), Double(a.z)), hi: Vec3(Double(b.x), Double(b.y), Double(b.z)))
    }
    /// Width, depth and height in mm.
    public var size: Vec3 { hi - lo }
    public func joined(_ o: Extent) -> Extent { Extent(lo: pointwiseMin(lo, o.lo), hi: pointwiseMax(hi, o.hi)) }
    public static func around(_ l: [Extent]) -> Extent? { l.dropFirst().reduce(l.first) { $0?.joined($1) } }

    /// Print services work in mm or inches, whatever unit the design uses.
    public static func usesInches(_ u: LengthUnit) -> Bool { u == .inch || u == .ft }
    /// One length without its unit: 0.1 mm or 0.01 in, and one digit more for small ones.
    public static func number(_ mm: Double, inches: Bool) -> String {
        let v = inches ? mm / 25.4 : mm
        var s = String(format: "%.\(inches ? (v < 1 ? 3 : 2) : (v < 10 ? 2 : 1))f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
    private func numbers(_ inches: Bool) -> [String] { [size.x, size.y, size.z].map { Self.number($0, inches: inches) } }
    /// `60 × 40 × 50 mm`
    public func text(inches: Bool) -> String { numbers(inches).joined(separator: " × ") + (inches ? " in" : " mm") }
    /// `60 × 40 × 50 mm (2.36 × 1.57 × 1.97 in)`, the design's own system first.
    public func both(_ u: LengthUnit) -> String { let i = Self.usesInches(u); return "\(text(inches: i)) (\(text(inches: !i)))" }
    /// Ready to paste into a request form.
    public func note(_ name: String, _ u: LengthUnit) -> String { "\(name): \(both(u)), width × depth × height" }
    /// For file names: `60x40x50mm`
    public func tag(_ u: LengthUnit) -> String { let i = Self.usesInches(u); return numbers(i).joined(separator: "x") + (i ? "in" : "mm") }
}
