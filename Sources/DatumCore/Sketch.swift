import Foundation

public struct SketchPoint: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var p: Vec2
    public var fixed = false
    public init(id: Int, p: Vec2, fixed: Bool = false) { self.id = id; self.p = p; self.fixed = fixed }
}

public struct SketchCurve: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case line(Int, Int)
        case circle(center: Int, r: Double)
        /// Counter-clockwise from `a` to `b`.
        case arc(center: Int, a: Int, b: Int)
        /// `tip` is the end of the first radius; `r` is the other radius.
        case ellipse(center: Int, tip: Int, r: Double)
        case spline([Int], closed: Bool)
    }
    public var id: Int
    public var kind: Kind
    public var construction = false
    /// Set when the curve is projected from a body, which then drives it.
    public var source: Ref?
    public init(id: Int, kind: Kind, construction: Bool = false, source: Ref? = nil) { self.id = id; self.kind = kind; self.construction = construction; self.source = source }
    public var points: [Int] {
        switch kind {
        case .line(let a, let b): [a, b]
        case .circle(let c, _): [c]
        case .arc(let c, let a, let b): [c, a, b]
        case .ellipse(let c, let t, _): [c, t]
        case .spline(let p, _): p
        }
    }
    public var isLine: Bool { if case .line = kind { true } else { false } }
    public var isRound: Bool { switch kind { case .circle, .arc: true; default: false } }
}

public struct SketchText: Codable, Hashable, Identifiable, Sendable {
    public var id: Int
    public var text: String
    public var at: Vec2
    public var height: Double
    public var angle = 0.0
    public var font = "Helvetica-Bold"
    /// Outline segments (2 to 4 poles each), at the origin with height 1. The app fills these in from the font.
    public var outline: [[Vec2]] = []
    public init(id: Int, text: String, at: Vec2, height: Double) { self.id = id; self.text = text; self.at = at; self.height = height }
    public func placed(_ p: Vec2) -> Vec2 {
        let c = cos(angle), s = sin(angle), q = p * height
        return at + Vec2(c * q.x - s * q.y, s * q.x + c * q.y)
    }
}

public struct SketchConstraint: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case horizontal, vertical, parallel, perpendicular, tangent, equal, midpoint, pointOn, concentric, collinear, symmetric
        case distance, distanceX, distanceY, radius, diameter, angle
        public var isDimension: Bool { switch self { case .distance, .distanceX, .distanceY, .radius, .diameter, .angle: true; default: false } }
    }
    public var id: Int
    public var kind: Kind
    public var points: [Int] = []
    public var curves: [Int] = []
    public var expr: String?
    /// Shows its value without controlling it.
    public var driven = false
    public var label: Vec2?
    public init(id: Int, kind: Kind, points: [Int] = [], curves: [Int] = [], expr: String? = nil) { self.id = id; self.kind = kind; self.points = points; self.curves = curves; self.expr = expr }
}

public struct Sketch: Codable, Hashable, Sendable {
    public var points: [SketchPoint] = []
    public var curves: [SketchCurve] = []
    public var constraints: [SketchConstraint] = []
    public var texts: [SketchText] = []
    public var nextID = 1
    /// Point 0 is the origin and never moves.
    public init() { points = [SketchPoint(id: 0, p: .zero, fixed: true)] }

    public func index(_ id: Int) -> Int? { points.firstIndex { $0.id == id } }
    public func pos(_ id: Int) -> Vec2 { index(id).map { points[$0].p } ?? .zero }
    public func curve(_ id: Int) -> SketchCurve? { curves.first { $0.id == id } }
    public mutating func newID() -> Int { nextID += 1; return nextID - 1 }

    @discardableResult public mutating func addPoint(_ p: Vec2, fixed: Bool = false) -> Int {
        let i = newID(); points.append(SketchPoint(id: i, p: p, fixed: fixed)); return i
    }
    @discardableResult public mutating func add(_ k: SketchCurve.Kind, construction: Bool = false, source: Ref? = nil) -> Int {
        let i = newID(); curves.append(SketchCurve(id: i, kind: k, construction: construction, source: source)); return i
    }
    @discardableResult public mutating func constrain(_ k: SketchConstraint.Kind, points: [Int] = [], curves: [Int] = [], _ expr: String? = nil) -> Int {
        let i = newID(); constraints.append(SketchConstraint(id: i, kind: k, points: points, curves: curves, expr: expr)); return i
    }
    @discardableResult public mutating func addRectangle(_ a: Vec2, _ b: Vec2, construction: Bool = false) -> [Int] {
        let p = [a, Vec2(b.x, a.y), b, Vec2(a.x, b.y)].map { addPoint($0) }
        let l = (0..<4).map { add(.line(p[$0], p[($0 + 1) % 4]), construction: construction) }
        constrain(.horizontal, curves: [l[0]]); constrain(.vertical, curves: [l[1]])
        constrain(.horizontal, curves: [l[2]]); constrain(.vertical, curves: [l[3]])
        return l
    }

    /// Makes two points one.
    public mutating func merge(_ a: Int, into b: Int) {
        guard a != b, let ia = index(a), index(b) != nil else { return }
        if points[ia].fixed && !points[index(b)!].fixed { return merge(b, into: a) }
        let f = { (i: Int) in i == a ? b : i }
        for i in curves.indices {
            switch curves[i].kind {
            case .line(let p, let q): curves[i].kind = .line(f(p), f(q))
            case .circle(let c, let r): curves[i].kind = .circle(center: f(c), r: r)
            case .arc(let c, let p, let q): curves[i].kind = .arc(center: f(c), a: f(p), b: f(q))
            case .ellipse(let c, let t, let r): curves[i].kind = .ellipse(center: f(c), tip: f(t), r: r)
            case .spline(let p, let c): curves[i].kind = .spline(p.map(f), closed: c)
            }
        }
        for i in constraints.indices { constraints[i].points = constraints[i].points.map(f) }
        points.remove(at: ia)
        curves.removeAll { if case .line(let p, let q) = $0.kind { p == q } else { false } }
        tidy()
    }

    public mutating func remove(curves ids: Set<Int> = [], points pts: Set<Int> = [], constraints cons: Set<Int> = [], texts ts: Set<Int> = []) {
        let pts = pts.subtracting([0])
        curves.removeAll { ids.contains($0.id) || $0.points.contains { pts.contains($0) } }
        points.removeAll { pts.contains($0.id) }
        constraints.removeAll { cons.contains($0.id) }
        texts.removeAll { ts.contains($0.id) }
        // Points nobody uses go too, but points placed on purpose (never part of a curve) stay.
        let used = Set(curves.flatMap(\.points)), orphans = Set(lastUsed).subtracting(used)
        points.removeAll { orphans.contains($0.id) && $0.id != 0 }
        lastUsed = Array(used)
        tidy()
    }
    private var lastUsed: [Int] = []
    /// Call after adding curves, so `remove` can tell leftover end points from points placed on purpose.
    public mutating func noteUse() { lastUsed = Array(Set(curves.flatMap(\.points))) }

    /// Drops constraints whose parts are gone or that say nothing.
    public mutating func tidy() {
        let p = Set(points.map(\.id)), c = Set(curves.map(\.id))
        constraints.removeAll { k in
            !k.points.allSatisfy(p.contains) || !k.curves.allSatisfy(c.contains)
                || (k.points.count == 2 && k.points[0] == k.points[1]) || (k.curves.count == 2 && k.curves[0] == k.curves[1])
        }
    }

    // MARK: Shape of curves

    public func radius(_ c: SketchCurve) -> Double {
        switch c.kind {
        case .circle(_, let r): r
        case .arc(let m, let a, _): (pos(a) - pos(m)).length
        case .ellipse(let m, let t, _): (pos(t) - pos(m)).length
        default: 0
        }
    }
    public func center(_ c: SketchCurve) -> Vec2? {
        switch c.kind { case .circle(let m, _), .arc(let m, _, _), .ellipse(let m, _, _): pos(m); default: nil }
    }
    public func arcAngles(_ m: Vec2, _ a: Vec2, _ b: Vec2) -> (Double, Double) {
        let s = (a - m).angle
        var e = (b - m).angle
        while e <= s + 1e-9 { e += 2 * .pi }
        return (s, e)
    }
    /// Points along a curve for drawing and picking.
    public func polyline(_ c: SketchCurve, steps: Int = 64) -> [Vec2] {
        switch c.kind {
        case .line(let a, let b): return [pos(a), pos(b)]
        case .circle(let m, let r): let o = pos(m); return (0...steps).map { o + .polar(Double($0) / Double(steps) * 2 * .pi, r) }
        case .arc(let m, let a, let b):
            let o = pos(m), (s, e) = arcAngles(o, pos(a), pos(b)), r = (pos(a) - o).length
            let n = max(4, Int(Double(steps) * (e - s) / (2 * .pi)))
            return (0...n).map { o + .polar(s + (e - s) * Double($0) / Double(n), r) }
        case .ellipse(let m, let t, let r2):
            let o = pos(m), d = pos(t) - o, r1 = d.length, u = d.unit
            return (0...steps).map { let k = Double($0) / Double(steps) * 2 * .pi; return o + u * (cos(k) * r1) + u.left * (sin(k) * r2) }
        case .spline(let ids, let closed): return Self.smooth(ids.map(pos), closed: closed)
        }
    }
    /// A natural cubic through the points with chord-length spacing, close to the kernel's own curve.
    static func smooth(_ p: [Vec2], closed: Bool) -> [Vec2] {
        guard p.count > 2 else { return p }
        let n = p.count
        func at(_ i: Int) -> Vec2 { closed ? p[(i % n + n) % n] : p[min(max(i, 0), n - 1)] }
        var out: [Vec2] = []
        for i in 0..<(closed ? n : n - 1) {
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            let l = max((c - b).length, 1e-9)
            let mb = (c - a) / max((b - a).length + l, 1e-9) * l, mc = (d - b) / max((d - c).length + l, 1e-9) * l
            for k in 0..<12 {
                let t = Double(k) / 12, t2 = t * t, t3 = t2 * t
                let h1 = b * (2*t3 - 3*t2 + 1), h2 = mb * (t3 - 2*t2 + t)
                let h3 = c * (-2*t3 + 3*t2), h4 = mc * (t3 - t2)
                out.append(h1 + h2 + h3 + h4)
            }
        }
        out.append(closed ? p[0] : p[n - 1])
        return out
    }

    /// The current value of a dimension: mm, or degrees for angles.
    public func measure(_ k: SketchConstraint) -> Double {
        let p = k.points.map(pos), c = k.curves.compactMap(curve)
        func ends(_ c: SketchCurve) -> (Vec2, Vec2) { if case .line(let a, let b) = c.kind { (pos(a), pos(b)) } else { (.zero, .zero) } }
        switch k.kind {
        case .distance:
            if p.count == 2 { return (p[0] - p[1]).length }
            if p.count == 1, let l = c.first { let (a, b) = ends(l); return abs(cross((b - a).unit, p[0] - a)) }
            if c.count == 2 { let (a, b) = ends(c[0]), (q, _) = ends(c[1]); return abs(cross((b - a).unit, q - a)) }
            if let l = c.first { let (a, b) = ends(l); return (a - b).length }
        case .distanceX: if p.count == 2 { return abs(p[0].x - p[1].x) }
        case .distanceY: if p.count == 2 { return abs(p[0].y - p[1].y) }
        case .radius: if let q = c.first { return radius(q) }
        case .diameter: if let q = c.first { return radius(q) * 2 }
        case .angle: if c.count == 2 { let (a, b) = ends(c[0]), (q, r) = ends(c[1]); let u = b - a, v = r - q; return abs(atan2(cross(u, v), dot(u, v))) * 180 / .pi }
        default: break
        }
        return 0
    }
}
