import Foundation

extension Sketch {
    // MARK: Drawing helpers

    @discardableResult public mutating func addPolygon(center: Int, tip: Vec2, sides: Int) -> [Int] {
        let c = pos(center), d = tip - c, n = max(3, min(64, sides))
        let p = (0..<n).map { addPoint(c + .polar(d.angle + 2 * .pi * Double($0) / Double(n), d.length)) }
        let ring = add(.circle(center: center, r: d.length), construction: true)
        let l = (0..<n).map { add(.line(p[$0], p[($0 + 1) % n])) }
        for q in p { constrain(.pointOn, points: [q], curves: [ring]) }
        for k in 1..<n { constrain(.equal, curves: [l[0], l[k]]) }
        return l + [ring]
    }
    @discardableResult public mutating func addSlot(_ a: Int, _ b: Int, r: Double) -> [Int] {
        let u = (pos(b) - pos(a)).unit, n = u.left * r
        let p = [addPoint(pos(a) + n), addPoint(pos(b) + n), addPoint(pos(b) - n), addPoint(pos(a) - n)]
        let top = add(.line(p[0], p[1])), low = add(.line(p[2], p[3])), mid = add(.line(a, b), construction: true)
        let e1 = add(.arc(center: a, a: p[0], b: p[3])), e2 = add(.arc(center: b, a: p[2], b: p[1]))
        for (l, e) in [(top, e1), (top, e2), (low, e1), (low, e2)] { constrain(.tangent, curves: [l, e]) }
        constrain(.equal, curves: [e1, e2])
        return [top, low, mid, e1, e2]
    }
    /// An arc through three points.
    @discardableResult public mutating func addArc(_ a: Int, _ b: Int, through m: Vec2) -> Int? {
        let p = pos(a), q = pos(b), d = 2 * cross(q - p, m - p)
        guard abs(d) > 1e-6 * (q - p).length * (m - p).length else { return nil }
        let u = q - p, v = m - p, c = p + Vec2(v.y * dot(u, u) - u.y * dot(v, v), u.x * dot(v, v) - v.x * dot(u, u)) / d
        let ccw = cross(q - p, m - p) < 0
        return add(.arc(center: addPoint(c), a: ccw ? a : b, b: ccw ? b : a))
    }

    // MARK: Where curves meet

    enum Path { case line(Vec2, Vec2), round(Vec2, Double, Double, Double) }   // round: centre, radius, start, end
    func path(_ c: SketchCurve) -> Path? {
        switch c.kind {
        case .line(let a, let b): return .line(pos(a), pos(b))
        case .circle(let m, let r): return .round(pos(m), r, 0, 2 * .pi)
        case .arc(let m, let a, let b): let (s, e) = arcAngles(pos(m), pos(a), pos(b)); return .round(pos(m), (pos(a) - pos(m)).length, s, e)
        default: return nil
        }
    }
    /// Position along a path from 0 to 1; outside that range is past its ends.
    static func along(_ p: Path, _ q: Vec2) -> Double {
        switch p {
        case .line(let a, let b): return dot(q - a, b - a) / max(dot(b - a, b - a), 1e-18)
        case .round(let c, _, let s, let e):
            var t = (q - c).angle
            while t < s - 1e-9 { t += 2 * .pi }
            while t > s + 2 * .pi - 1e-9 { t -= 2 * .pi }
            return (t - s) / (e - s)
        }
    }
    static func at(_ p: Path, _ t: Double) -> Vec2 {
        switch p { case .line(let a, let b): a + (b - a) * t; case .round(let c, let r, let s, let e): c + .polar(s + (e - s) * t, r) }
    }
    static func meet(_ a: Path, _ b: Path, endless: Bool = false) -> [Vec2] {
        var out: [Vec2] = []
        switch (a, b) {
        case (.line(let p, let q), .line(let r, let s)):
            let k = cross(q - p, s - r)
            if abs(k) > 1e-12 { out = [p + (q - p) * (cross(r - p, s - r) / k)] }
        case (.line(let p, let q), .round(let c, let r, _, _)), (.round(let c, let r, _, _), .line(let p, let q)):
            let u = (q - p).unit, m = p + u * dot(c - p, u), h = r * r - dot(c - m, c - m)
            if h >= 0 { out = [m - u * h.squareRoot(), m + u * h.squareRoot()] } else if h > -1e-9 { out = [m] }
        case (.round(let c, let r, _, _), .round(let d, let s, _, _)):
            let l = (d - c).length
            if l > 1e-9, l <= r + s + 1e-9, l >= abs(r - s) - 1e-9 {
                let x = (l * l + r * r - s * s) / (2 * l), h = max(0, r * r - x * x).squareRoot(), u = (d - c) / l
                out = [c + u * x + u.left * h, c + u * x - u.left * h]
            }
        }
        return endless ? out : out.filter { q in [a, b].allSatisfy { let t = along($0, q); return t > -1e-7 && t < 1 + 1e-7 } }
    }

    /// Cuts off the piece of a curve under `p`, up to the nearest crossings.
    public mutating func trim(_ id: Int, at p: Vec2) throws {
        guard let c = curve(id), let me = path(c), c.source == nil else { throw Failure("Only lines, arcs and circles you drew can be trimmed") }
        var cuts: [(t: Double, by: Int)] = []
        for o in curves where o.id != id && !o.construction { if let q = path(o) { for x in Self.meet(me, q) { cuts.append((Self.along(me, x), o.id)) } } }
        var full = false
        if case .circle = c.kind { full = true }
        if !full { cuts.removeAll { $0.t < 1e-6 || $0.t > 1 - 1e-6 } }
        cuts.sort { $0.t < $1.t }
        cuts = cuts.enumerated().filter { $0.offset == 0 || $0.element.t - cuts[$0.offset - 1].t > 1e-6 }.map(\.element)
        let t = Self.along(me, p), i = curves.firstIndex { $0.id == id }!
        // What the constraints said about the whole curve isn't true of a piece.
        func forget() { constraints.removeAll { $0.curves.contains(id) && ($0.kind == .midpoint || $0.kind == .equal && c.isLine || $0.kind == .distance && $0.curves.count == 1 && $0.points.isEmpty) } }
        func end(_ q: (t: Double, by: Int)) -> Int { let n = addPoint(Self.at(me, q.t)); constrain(.pointOn, points: [n], curves: [q.by]); return n }
        noteUse()
        if full {
            guard cuts.count > 1, case .circle(let m, _) = c.kind else { remove(curves: [id]); return }
            let hi = cuts.first { $0.t > t } ?? cuts[0], lo = cuts.last { $0.t <= t } ?? cuts[cuts.count - 1]
            curves[i].kind = .arc(center: m, a: end(hi), b: end(lo)); noteUse(); return
        }
        let lo = cuts.last { $0.t <= t }, hi = cuts.first { $0.t > t }
        guard lo != nil || hi != nil else { remove(curves: [id]); return }
        forget()
        func make(_ a: Int, _ b: Int) -> SketchCurve.Kind { if case .arc(let m, _, _) = c.kind { .arc(center: m, a: a, b: b) } else { .line(a, b) } }
        let ends = Array(c.points.suffix(2))
        if let l = lo {
            curves[i].kind = make(ends[0], end(l))
            if let h = hi {
                let n = add(make(end(h), ends[1]), construction: c.construction)
                if c.isLine { constrain(.collinear, curves: [id, n]) }
            }
        } else if let h = hi { curves[i].kind = make(end(h), ends[1]) }
        let used = Set(curves.flatMap(\.points)), held = Set(constraints.flatMap(\.points))
        points.removeAll { ends.contains($0.id) && !used.contains($0.id) && !held.contains($0.id) && !$0.fixed }
        noteUse(); tidy()
    }

    /// Stretches the nearer end of a line to the next curve in its way.
    public mutating func extend(_ id: Int, near p: Vec2) throws {
        guard let c = curve(id), case .line(let a, let b) = c.kind, let me = path(c) else { throw Failure("Only lines can be extended") }
        let far = (p - pos(a)).length < (p - pos(b)).length, mover = far ? a : b
        guard curves.filter({ $0.points.contains(mover) }).count == 1, mover != 0 else { throw Failure("This end is already joined to something") }
        var best: (Double, Vec2, Int)?
        for o in curves where o.id != id && !o.construction {
            guard let q = path(o) else { continue }
            for x in Self.meet(me, q, endless: true) where { let t = Self.along(q, x); return t > -1e-7 && t < 1 + 1e-7 }() {
                let t = Self.along(me, x), d = far ? -t : t - 1
                if d > 1e-6, d < best?.0 ?? .infinity { best = (d, x, o.id) }
            }
        }
        guard let q = best else { throw Failure("There is nothing to extend to") }
        points[index(mover)!].p = q.1
        constraints.removeAll { $0.curves == [id] && $0.kind == .distance && $0.points.isEmpty }
        constrain(.pointOn, points: [mover], curves: [q.2])
    }

    /// Rounds the corner where two lines meet.
    @discardableResult public mutating func fillet(corner: Int, _ expr: String, _ env: Evaluator) throws -> Int {
        let r = try env.value(expr), l = curves.filter { $0.isLine && $0.points.contains(corner) && !$0.construction }
        guard l.count == 2 else { throw Failure("Pick a corner where two lines meet") }
        let o = pos(corner), far = l.map { $0.points.first { $0 != corner }! }, u = far.map { (pos($0) - o).unit }
        let half = acos(max(-1, min(1, dot(u[0], u[1])))) / 2
        guard r > 0, half > 0.01, half < .pi / 2 - 0.01 else { throw Failure("These lines can't be rounded") }
        let back = r / tan(half)
        guard back < (pos(far[0]) - o).length - 1e-6, back < (pos(far[1]) - o).length - 1e-6 else { throw Failure("The radius is too large for these lines") }
        let t = u.map { addPoint(o + $0 * back) }, m = addPoint(o + (u[0] + u[1]).unit * (r / sin(half)))
        // Lengths were measured to the corner, which stays as a loose point where the lines would meet.
        for i in constraints.indices where constraints[i].kind == .distance && constraints[i].points.isEmpty && constraints[i].curves.count == 1 && l.contains(where: { $0.id == constraints[i].curves[0] }) {
            constraints[i].points = l.first { $0.id == constraints[i].curves[0] }!.points; constraints[i].curves = []
        }
        for k in 0..<2 { let i = curves.firstIndex { $0.id == l[k].id }!; if case .line(let a, let b) = curves[i].kind { curves[i].kind = .line(a == corner ? t[k] : a, b == corner ? t[k] : b) } }
        let ccw = cross(pos(t[0]) - pos(m), pos(t[1]) - pos(m)) > 0
        let arc = add(.arc(center: m, a: t[ccw ? 0 : 1], b: t[ccw ? 1 : 0]))
        for k in 0..<2 { constrain(.tangent, curves: [l[k].id, arc]) }
        if constraints.contains(where: { $0.points.contains(corner) }) || corner == 0 { for k in 0..<2 { constrain(.pointOn, points: [corner], curves: [l[k].id]) } }
        else { points.removeAll { $0.id == corner } }
        constrain(.radius, curves: [arc], expr)
        noteUse()
        return arc
    }

    /// Every curve joined end to end with this one.
    public func chain(_ id: Int) -> [Int] {
        guard let c = curve(id) else { return [] }
        func ends(_ c: SketchCurve) -> [Int] { switch c.kind { case .line(let a, let b), .arc(_, let a, let b): [a, b]; case .spline(let p, false): [p[0], p[p.count - 1]]; default: [] } }
        var out = [id], open = ends(c)
        while let p = open.popLast() { for o in curves where !out.contains(o.id) && !o.construction && ends(o).contains(p) { out.append(o.id); open += ends(o) } }
        return out
    }

    /// Copies a chain of lines and arcs at a distance; positive goes outwards from a closed shape.
    public mutating func offset(_ id: Int, _ expr: String, _ env: Evaluator) throws {
        let d = try env.value(expr)
        guard abs(d) > 1e-6, let c = curve(id) else { throw Failure("The distance is zero") }
        if case .circle(let m, let r) = c.kind {
            guard r + d > 1e-6 else { throw Failure("The distance is larger than the circle") }
            let n = add(.circle(center: m, r: r + d)); constrain(.radius, curves: [n], trimmed(r + d, env)); noteUse(); return
        }
        // Walk the chain in order, noting which way each piece runs.
        let ids = Set(chain(id))
        func ends(_ c: SketchCurve) -> (Int, Int)? { switch c.kind { case .line(let a, let b), .arc(_, let a, let b): (a, b); default: nil } }
        var left = curves.filter { ids.contains($0.id) }
        guard left.allSatisfy({ ends($0) != nil }) else { throw Failure("Only lines, arcs and circles can be offset") }
        let uses = Dictionary(left.flatMap { [ends($0)!.0, ends($0)!.1] }.map { ($0, 1) }, uniquingKeysWith: +)
        guard uses.values.allSatisfy({ $0 <= 2 }) else { throw Failure("Lines that branch can't be offset") }
        let closed = uses.values.allSatisfy { $0 == 2 }
        var at = uses.filter { $0.value == 1 }.keys.min() ?? ends(left[0])!.0, run: [(c: SketchCurve, fwd: Bool)] = []
        while let i = left.firstIndex(where: { ends($0)!.0 == at || ends($0)!.1 == at }) { let c = left.remove(at: i), f = ends(c)!.0 == at; run.append((c, f)); at = f ? ends(c)!.1 : ends(c)!.0 }
        var area = 0.0
        for r in run { let p = polyline(r.c), q = r.fwd ? p : p.reversed(); for i in 1..<q.count { area += cross(q[i - 1], q[i]) } }
        let side = closed && area > 0 ? -d : d   // to the left of the walk
        let moved = try run.map { r -> Path in
            switch path(r.c)! {
            case .line(let a, let b): let n = (b - a).unit.left * (r.fwd ? side : -side); return .line(a + n, b + n)
            case .round(let m, let R, let s, let e): let q = R - (r.fwd ? side : -side); guard q > 1e-6 else { throw Failure("The distance is larger than one of the arcs") }; return .round(m, q, s, e)
            }
        }
        func start(_ i: Int) -> Vec2 { Self.at(moved[i], run[i].fwd ? 0 : 1) }
        func end(_ i: Int) -> Vec2 { Self.at(moved[i], run[i].fwd ? 1 : 0) }
        var joints: [Int] = []
        for i in 0...run.count {
            if i == 0 && !closed { joints.append(addPoint(start(0))); continue }
            if i == run.count { joints.append(closed ? joints[0] : addPoint(end(i - 1))); continue }
            let j = (i + run.count - 1) % run.count, near = (end(j) + start(i)) / 2
            if (end(j) - start(i)).length < 1e-6 { joints.append(addPoint(near)); continue }
            guard let x = Self.meet(moved[j], moved[i], endless: true).min(by: { ($0 - near).length < ($1 - near).length }) else { throw Failure("The offset lines don't meet") }
            joints.append(addPoint(x))
        }
        var made: [Int] = []
        for (i, r) in run.enumerated() {
            let a = joints[r.fwd ? i : i + 1], b = joints[r.fwd ? i + 1 : i]
            if case .line(let p, let q) = path(r.c)!, dot(pos(b) - pos(a), q - p) <= 0 { throw Failure("The distance is too large for this shape") }
            if case .arc(let m, _, _) = r.c.kind { made.append(add(.arc(center: m, a: a, b: b))) }
            else { let n = add(.line(a, b)); made.append(n); constrain(.parallel, curves: [r.c.id, n]); constrain(.distance, curves: [r.c.id, n], trimmed(abs(d), env, like: expr)) }
        }
        for t in constraints where t.kind == .tangent { if let i = run.firstIndex(where: { $0.c.id == t.curves[0] }), let j = run.firstIndex(where: { $0.c.id == t.curves[1] }) { constrain(.tangent, curves: [made[i], made[j]]) } }
        noteUse()
    }
    private func trimmed(_ v: Double, _ env: Evaluator, like e: String? = nil) -> String {
        if let e, (try? env.value(e)) == v { return e }
        return String(format: "%.4f", v / env.unit.mm)
    }

    /// Copies curves to the other side of a line and keeps both sides matching.
    @discardableResult public mutating func mirror(_ ids: [Int], across axis: Int) throws -> [Int] {
        guard case .line(let a, let b)? = curve(axis)?.kind else { throw Failure("Pick a line to mirror across") }
        let o = pos(a), u = (pos(b) - o).unit
        func flip(_ p: Vec2) -> Vec2 { let q = p - o; return o + u * (2 * dot(q, u)) - q }
        var twin: [Int: Int] = [:]
        func other(_ i: Int) -> Int {
            if let t = twin[i] { return t }
            if abs(cross(u, pos(i) - o)) < 1e-6 { twin[i] = i; return i }
            let n = addPoint(flip(pos(i))); constrain(.symmetric, points: [i, n], curves: [axis]); twin[i] = n
            return n
        }
        var out: [Int] = []
        for id in ids where id != axis {
            guard let c = curve(id) else { continue }
            switch c.kind {
            case .line(let p, let q): out.append(add(.line(other(p), other(q)), construction: c.construction))
            case .circle(let m, let r): let n = add(.circle(center: other(m), r: r), construction: c.construction); constrain(.equal, curves: [id, n]); out.append(n)
            case .arc(let m, let p, let q): out.append(add(.arc(center: other(m), a: other(q), b: other(p)), construction: c.construction))
            case .ellipse(let m, let t, let r): out.append(add(.ellipse(center: other(m), tip: other(t), r: r), construction: c.construction))
            case .spline(let p, let closed): out.append(add(.spline(p.map(other), closed: closed), construction: c.construction))
            }
        }
        // Mirrored arcs already have equal radii from their three mirrored points.
        noteUse()
        guard !out.isEmpty else { throw Failure("Pick what to mirror as well as the line") }
        return out
    }

    /// Constraints that make sense for what is selected.
    public func choices(points p: [Int], curves c: [Int]) -> [SketchConstraint.Kind] {
        let k = c.compactMap(curve), lines = k.filter(\.isLine).count, rounds = k.filter(\.isRound).count
        switch (p.count, k.count) {
        case (0, 1): return lines == 1 ? [.distance, .horizontal, .vertical] : rounds == 1 ? (({ if case .circle = k[0].kind { true } else { false } })() ? [.diameter, .radius] : [.radius, .diameter]) : []
        case (0, 2):
            if lines == 2 { return [.angle, .distance, .parallel, .perpendicular, .equal, .collinear] }
            if lines == 1 && rounds == 1 { return [.tangent] }
            return rounds == 2 ? [.tangent, .equal, .concentric] : []
        case (2, 0): return [.distance, .distanceX, .distanceY, .horizontal, .vertical]
        case (1, 1): return lines == 1 ? [.distance, .pointOn, .midpoint] : [.pointOn]
        case (2, 1): return lines == 1 ? [.symmetric] : []
        default: return p.isEmpty && lines == k.count && lines > 2 ? [.parallel, .equal, .horizontal, .vertical] : p.isEmpty && rounds == k.count && rounds > 2 ? [.equal, .concentric] : []
        }
    }
}
