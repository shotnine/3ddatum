import Foundation

/// Moves a sketch's points until its constraints hold, changing it as little as possible.
/// Levenberg–Marquardt on each connected group of variables, then a rank check to count what is still free.
public struct SketchSolver {
    public struct Report: Sendable {
        public init() {}
        public var solved = true
        /// Directions the sketch can still move in.
        public var freedom = 0
        /// Constraints that repeat what others already say.
        public var redundant = 0
        /// Constraints that can't be met.
        public var failing: Set<Int> = []
        /// Points that can still move.
        public var loosePoints: Set<Int> = []
        public var looseCurves: Set<Int> = []
    }

    /// One scalar equation: it is met when `f` returns 0.
    struct Equation {
        var owner: Int
        var vars: [Int]
        var weight = 1.0
        var f: (UnsafeBufferPointer<Double>) -> Double
    }

    public static func solve(_ s: inout Sketch, _ env: Evaluator, drag: (id: Int, to: Vec2)? = nil, analyse: Bool = true) -> Report {
        var x: [Double] = [], fixed: [Bool] = []
        var px: [Int: Int] = [:], cx: [Int: Int] = [:]
        let driven = Set(s.curves.filter { $0.source != nil }.flatMap(\.points))
        for p in s.points { px[p.id] = x.count; x += [p.p.x, p.p.y]; let f = p.fixed || driven.contains(p.id); fixed += [f, f] }
        for c in s.curves {
            switch c.kind { case .circle(_, let r), .ellipse(_, _, let r): cx[c.id] = x.count; x.append(r); fixed.append(c.source != nil); default: break }
        }
        var eqs: [Equation] = []
        var broken: Set<Int> = []
        build(s, env, px, cx, x, &eqs, &broken)
        if let d = drag, let i = px[d.id], !fixed[i] {
            for k in 0..<2 { let t = d.to[k]; eqs.append(Equation(owner: -1, vars: [i + k], weight: 0.02) { $0[0] - t }) }
        }

        var report = Report()
        report.failing = broken
        // Group the variables that affect each other.
        var root = Array(0..<x.count)
        func find(_ i: Int) -> Int { var i = i; while root[i] != i { root[i] = root[root[i]]; i = root[i] }; return i }
        for e in eqs { let v = e.vars.filter { !fixed[$0] }; for q in v.dropFirst() { root[find(q)] = find(v[0]) } }
        var groups: [Int: (vars: [Int], eqs: [Int])] = [:]
        for i in x.indices where !fixed[i] { groups[find(i), default: ([], [])].vars.append(i) }
        for (k, e) in eqs.enumerated() {
            if let v = e.vars.first(where: { !fixed[$0] }) { groups[find(v)]!.eqs.append(k) }
            else if abs(value(e, x)) > 1e-5 { report.failing.insert(e.owner) }
        }
        var loose = Set<Int>()
        for g in groups.values {
            if g.eqs.isEmpty { report.freedom += g.vars.count; loose.formUnion(g.vars); continue }
            let list = g.eqs.map { eqs[$0] }
            minimise(&x, g.vars, list)
            // The pull of a drag must not leave the real constraints slightly off.
            if drag != nil { minimise(&x, g.vars, list.filter { $0.owner >= 0 }) }
            for e in list where e.owner >= 0 && abs(value(e, x)) > 1e-5 { report.failing.insert(e.owner) }
            if analyse {
                let (rank, free) = analyse_(x, g.vars, list.filter { $0.owner >= 0 })
                report.freedom += g.vars.count - rank
                report.redundant += list.filter { $0.owner >= 0 }.count - rank
                loose.formUnion(free)
            }
        }
        report.solved = report.failing.isEmpty
        guard x.allSatisfy(\.isFinite) else { report.solved = false; return report }
        for i in s.points.indices {
            let k = px[s.points[i].id]!
            s.points[i].p = Vec2(x[k], x[k + 1])
            if loose.contains(k) || loose.contains(k + 1) { report.loosePoints.insert(s.points[i].id) }
        }
        for i in s.curves.indices {
            guard let k = cx[s.curves[i].id] else { continue }
            switch s.curves[i].kind {
            case .circle(let c, _): s.curves[i].kind = .circle(center: c, r: abs(x[k]))
            case .ellipse(let c, let t, _): s.curves[i].kind = .ellipse(center: c, tip: t, r: abs(x[k]))
            default: break
            }
            if loose.contains(k) { report.looseCurves.insert(s.curves[i].id) }
        }
        for c in s.curves where c.points.contains(where: report.loosePoints.contains) { report.looseCurves.insert(c.id) }
        return report
    }

    // MARK: Numbers

    @inline(__always) static func value(_ e: Equation, _ x: [Double]) -> Double {
        withUnsafeTemporaryAllocation(of: Double.self, capacity: e.vars.count) { b in
            for (i, v) in e.vars.enumerated() { b.initializeElement(at: i, to: x[v]) }
            return e.f(UnsafeBufferPointer(b)) * e.weight
        }
    }
    static func gradient(_ e: Equation, _ x: [Double], _ out: inout [Double]) {
        out.removeAll(keepingCapacity: true)
        withUnsafeTemporaryAllocation(of: Double.self, capacity: e.vars.count) { b in
            for (i, v) in e.vars.enumerated() { b.initializeElement(at: i, to: x[v]) }
            for i in e.vars.indices {
                let v = b[i], h = 1e-6 * max(1, abs(v))
                b[i] = v + h; let p = e.f(UnsafeBufferPointer(b))
                b[i] = v - h; let m = e.f(UnsafeBufferPointer(b))
                b[i] = v
                out.append((p - m) / (2 * h) * e.weight)
            }
        }
    }

    static func minimise(_ x: inout [Double], _ vars: [Int], _ eqs: [Equation]) {
        let n = vars.count
        guard n > 0, !eqs.isEmpty else { return }
        var local: [Int: Int] = [:]
        for (i, v) in vars.enumerated() { local[v] = i }
        let slots = eqs.map { $0.vars.map { local[$0] ?? -1 } }
        func cost(_ x: [Double]) -> Double { eqs.reduce(0) { let v = value($1, x); return $0 + v * v } }
        var c = cost(x), lambda = 1e-4
        var g: [Double] = []
        for _ in 0..<80 {
            if c < 1e-22 { return }
            var a = [Double](repeating: 0, count: n * n), b = [Double](repeating: 0, count: n)
            for (k, e) in eqs.enumerated() {
                let r = value(e, x)
                gradient(e, x, &g)
                for (i, p) in slots[k].enumerated() where p >= 0 {
                    b[p] -= g[i] * r
                    for (j, q) in slots[k].enumerated() where q >= 0 && q <= p { a[p * n + q] += g[i] * g[j] }
                }
            }
            var improved = false
            for _ in 0..<12 {
                var l = a
                for i in 0..<n { l[i * n + i] += lambda * max(a[i * n + i], 1e-3) }
                guard cholesky(&l, n) else { lambda *= 10; continue }
                let d = backSolve(l, b, n)
                var y = x
                for (i, v) in vars.enumerated() { y[v] += d[i] }
                let cy = cost(y)
                if cy.isFinite && cy < c {
                    let gain = c - cy, step = d.reduce(0) { max($0, abs($1)) }
                    x = y; c = cy; lambda = max(lambda / 10, 1e-14); improved = true
                    if gain < 1e-24 || step < 1e-13 { return }
                    break
                }
                lambda *= 10
            }
            if !improved { return }
        }
    }
    static func cholesky(_ a: inout [Double], _ n: Int) -> Bool {
        a.withUnsafeMutableBufferPointer { a in
            for i in 0..<n {
                for j in 0...i {
                    var s = a[i * n + j]
                    for k in 0..<j { s -= a[i * n + k] * a[j * n + k] }
                    if i == j { if s <= 0 || !s.isFinite { return false }; a[i * n + i] = s.squareRoot() }
                    else { a[i * n + j] = s / a[j * n + j] }
                }
            }
            return true
        }
    }
    static func backSolve(_ l: [Double], _ b: [Double], _ n: Int) -> [Double] {
        var y = b
        for i in 0..<n { for k in 0..<i { y[i] -= l[i * n + k] * y[k] }; y[i] /= l[i * n + i] }
        for i in stride(from: n - 1, through: 0, by: -1) { for k in (i + 1)..<max(n, i + 1) { y[i] -= l[k * n + i] * y[k] }; y[i] /= l[i * n + i] }
        return y
    }

    /// Rank of the constraints, and the variables they don't pin down.
    static func analyse_(_ x: [Double], _ vars: [Int], _ eqs: [Equation]) -> (Int, [Int]) {
        let n = vars.count
        guard !eqs.isEmpty else { return (0, vars) }
        var local: [Int: Int] = [:]
        for (i, v) in vars.enumerated() { local[v] = i }
        var rows: [[Double]] = [], g: [Double] = []
        for e in eqs {
            gradient(e, x, &g)
            var r = [Double](repeating: 0, count: n)
            for (i, v) in e.vars.enumerated() { if let p = local[v] { r[p] += g[i] } }
            let l = r.reduce(0) { $0 + $1 * $1 }.squareRoot()
            if l > 1e-9 { rows.append(r.map { $0 / l }) }
        }
        var rank = 0
        var pivots: [Int] = [], isPivot = [Bool](repeating: false, count: n)
        while rank < rows.count {
            var best = 1e-7, bi = -1, bj = -1
            for i in rank..<rows.count { for j in 0..<n where !isPivot[j] && abs(rows[i][j]) > best { best = abs(rows[i][j]); bi = i; bj = j } }
            if bi < 0 { break }
            rows.swapAt(rank, bi)
            let k = rows[rank][bj]
            for j in 0..<n { rows[rank][j] /= k }
            for i in rows.indices where i != rank && rows[i][bj] != 0 {
                let f = rows[i][bj]
                for j in 0..<n { rows[i][j] -= f * rows[rank][j] }
            }
            pivots.append(bj); isPivot[bj] = true; rank += 1
        }
        var free: [Int] = []
        for j in 0..<n where !isPivot[j] { free.append(vars[j]) }
        for (i, j) in pivots.enumerated() where (0..<n).contains(where: { !isPivot[$0] && abs(rows[i][$0]) > 1e-6 }) { free.append(vars[j]) }
        return (rank, free)
    }

    // MARK: Constraints to equations

    private static func build(_ s: Sketch, _ env: Evaluator, _ px: [Int: Int], _ cx: [Int: Int], _ x: [Double], _ eqs: inout [Equation], _ broken: inout Set<Int>) {
        func P(_ id: Int) -> [Int] { let i = px[id]!; return [i, i + 1] }
        func at(_ b: UnsafeBufferPointer<Double>, _ i: Int) -> Vec2 { Vec2(b[2 * i], b[2 * i + 1]) }
        var list: [Equation] = []
        func eq(_ o: Int, _ v: [Int], _ f: @escaping (UnsafeBufferPointer<Double>) -> Double) { list.append(Equation(owner: o, vars: v, f: f)) }
        func ends(_ id: Int) -> (Int, Int)? { if case .line(let a, let b)? = s.curve(id)?.kind { (a, b) } else { nil } }
        /// Variables and formula for a round curve's centre and radius.
        func round(_ id: Int) -> (vars: [Int], c: (UnsafeBufferPointer<Double>, Int) -> Vec2, r: (UnsafeBufferPointer<Double>, Int) -> Double)? {
            switch s.curve(id)?.kind {
            case .circle(let c, _)?: (P(c) + [cx[id]!], { Vec2($0[$1], $0[$1 + 1]) }, { $0[$1 + 2] })
            case .arc(let c, let a, _)?: (P(c) + P(a), { Vec2($0[$1], $0[$1 + 1]) }, { (Vec2($0[$1 + 2], $0[$1 + 3]) - Vec2($0[$1], $0[$1 + 1])).length })
            default: nil
            }
        }
        let size = 10.0   // turns angles into something comparable to millimetres

        for c in s.curves where c.source == nil {
            if case .arc(let m, let a, let b) = c.kind {
                eq(c.id, P(m) + P(a) + P(b)) { (at($0, 1) - at($0, 0)).length - (at($0, 2) - at($0, 0)).length }
            }
        }
        for k in s.constraints where !k.driven {
            let o = k.id, before = list.count
            var target = 0.0
            if k.kind.isDimension {
                guard let v = try? env.value(k.expr ?? "", k.kind == .angle ? .angle : .length) else { broken.insert(o); continue }
                target = v
            }
            let d = target
            switch k.kind {
            case .horizontal, .vertical:
                let i = k.kind == .horizontal ? 1 : 0
                if k.points.count == 2 { eq(o, [P(k.points[0])[i], P(k.points[1])[i]]) { $0[0] - $0[1] } }
                else if let l = k.curves.first, let (a, b) = ends(l) { eq(o, [P(a)[i], P(b)[i]]) { $0[0] - $0[1] } }
            case .parallel, .perpendicular:
                guard k.curves.count == 2, let (a, b) = ends(k.curves[0]), let (c, e) = ends(k.curves[1]) else { break }
                let v = P(a) + P(b) + P(c) + P(e)
                if k.kind == .parallel { eq(o, v) { size * cross((at($0, 1) - at($0, 0)).unit, (at($0, 3) - at($0, 2)).unit) } }
                else { eq(o, v) { size * dot((at($0, 1) - at($0, 0)).unit, (at($0, 3) - at($0, 2)).unit) } }
            case .collinear:
                guard k.curves.count == 2, let (a, b) = ends(k.curves[0]), let (c, e) = ends(k.curves[1]) else { break }
                for q in [c, e] where q != a && q != b { eq(o, P(a) + P(b) + P(q)) { cross((at($0, 1) - at($0, 0)).unit, at($0, 2) - at($0, 0)) } }
            case .angle:
                guard k.curves.count == 2, let (a, b) = ends(k.curves[0]), let (c, e) = ends(k.curves[1]) else { break }
                let now = { (u: Vec2, v: Vec2) in atan2(cross(u, v), dot(u, v)) }
                let sign = now(s.pos(b) - s.pos(a), s.pos(e) - s.pos(c)) < 0 ? -1.0 : 1.0, t = sign * d * .pi / 180
                eq(o, P(a) + P(b) + P(c) + P(e)) {
                    let q = now(at($0, 1) - at($0, 0), at($0, 3) - at($0, 2)) - t
                    return size * atan2(sin(q), cos(q))
                }
            case .equal:
                guard k.curves.count == 2 else { break }
                if let (a, b) = ends(k.curves[0]), let (c, e) = ends(k.curves[1]) {
                    eq(o, P(a) + P(b) + P(c) + P(e)) { (at($0, 1) - at($0, 0)).length - (at($0, 3) - at($0, 2)).length }
                } else if let a = round(k.curves[0]), let b = round(k.curves[1]) {
                    let n = a.vars.count
                    eq(o, a.vars + b.vars) { a.r($0, 0) - b.r($0, n) }
                }
            case .concentric:
                guard k.curves.count == 2, let a = round(k.curves[0]), let b = round(k.curves[1]) else { break }
                for i in 0..<2 { eq(o, [a.vars[i], b.vars[i]]) { $0[0] - $0[1] } }
            case .midpoint:
                guard let p = k.points.first, let l = k.curves.first, let (a, b) = ends(l) else { break }
                for i in 0..<2 { eq(o, [P(p)[i], P(a)[i], P(b)[i]]) { $0[0] - ($0[1] + $0[2]) / 2 } }
            case .symmetric:
                guard k.points.count == 2, let l = k.curves.first, let (a, b) = ends(l) else { break }
                let v = P(k.points[0]) + P(k.points[1]) + P(a) + P(b)
                eq(o, v) { cross((at($0, 3) - at($0, 2)).unit, (at($0, 0) + at($0, 1)) / 2 - at($0, 2)) }
                eq(o, v) { dot((at($0, 3) - at($0, 2)).unit, at($0, 1) - at($0, 0)) }
            case .pointOn:
                guard let p = k.points.first, let id = k.curves.first else { break }
                if let (a, b) = ends(id) { eq(o, P(p) + P(a) + P(b)) { cross((at($0, 2) - at($0, 1)).unit, at($0, 0) - at($0, 1)) } }
                else if let r = round(id) { eq(o, P(p) + r.vars) { (at($0, 0) - r.c($0, 2)).length - r.r($0, 2) } }
                else if case .ellipse(let c, let t, _)? = s.curve(id)?.kind {
                    eq(o, P(p) + P(c) + P(t) + [cx[id]!]) {
                        let u = at($0, 2) - at($0, 1), q = at($0, 0) - at($0, 1), l = u.length
                        let e = Vec2(dot(q, u.unit) / l, dot(q, u.unit.left) / $0[6]).length
                        return (e - 1) * l
                    }
                }
            case .tangent:
                guard k.curves.count == 2 else { break }
                let line = k.curves.first { ends($0) != nil }, rounds = k.curves.filter { round($0) != nil }
                if let l = line, let (a, b) = ends(l), let rid = rounds.first, let r = round(rid) {
                    // Where they share an end point, a square radius is the steadier way to say it.
                    let shared = s.curve(rid)!.isRound ? s.curve(rid)!.points.dropFirst().first { $0 == a || $0 == b } : nil
                    if let q = shared, case .arc(let c, _, _)? = s.curve(rid)?.kind {
                        eq(o, P(c) + P(q) + P(a) + P(b)) { size * dot((at($0, 1) - at($0, 0)).unit, (at($0, 3) - at($0, 2)).unit) }
                    } else {
                        let m = s.center(s.curve(rid)!)!
                        let side = cross(s.pos(b) - s.pos(a), m - s.pos(a)) < 0 ? -1.0 : 1.0
                        eq(o, P(a) + P(b) + r.vars) { side * cross((at($0, 1) - at($0, 0)).unit, r.c($0, 4) - at($0, 0)) - r.r($0, 4) }
                    }
                } else if rounds.count == 2, let a = round(rounds[0]), let b = round(rounds[1]) {
                    let ca = s.curve(rounds[0])!, cb = s.curve(rounds[1])!
                    let dist = (s.center(ca)! - s.center(cb)!).length, ra = s.radius(ca), rb = s.radius(cb), n = a.vars.count
                    if abs(dist - (ra + rb)) <= abs(dist - abs(ra - rb)) { eq(o, a.vars + b.vars) { (a.c($0, 0) - b.c($0, n)).length - a.r($0, 0) - b.r($0, n) } }
                    else { let g = ra > rb ? 1.0 : -1.0; eq(o, a.vars + b.vars) { (a.c($0, 0) - b.c($0, n)).length - g * (a.r($0, 0) - b.r($0, n)) } }
                }
            case .distance:
                if k.points.count == 2 { eq(o, P(k.points[0]) + P(k.points[1])) { (at($0, 0) - at($0, 1)).length - d } }
                else if let p = k.points.first, let l = k.curves.first, let (a, b) = ends(l) {
                    let side = cross(s.pos(b) - s.pos(a), s.pos(p) - s.pos(a)) < 0 ? -1.0 : 1.0
                    eq(o, P(p) + P(a) + P(b)) { side * cross((at($0, 2) - at($0, 1)).unit, at($0, 0) - at($0, 1)) - d }
                } else if k.curves.count == 2, let (a, b) = ends(k.curves[0]), let (q, _) = ends(k.curves[1]) {
                    let side = cross(s.pos(b) - s.pos(a), s.pos(q) - s.pos(a)) < 0 ? -1.0 : 1.0
                    eq(o, P(q) + P(a) + P(b)) { side * cross((at($0, 2) - at($0, 1)).unit, at($0, 0) - at($0, 1)) - d }
                } else if let l = k.curves.first, let (a, b) = ends(l) { eq(o, P(a) + P(b)) { (at($0, 0) - at($0, 1)).length - d } }
            case .distanceX, .distanceY:
                guard k.points.count == 2 else { break }
                let i = k.kind == .distanceX ? 0 : 1
                let sign = s.pos(k.points[1])[i] < s.pos(k.points[0])[i] ? -1.0 : 1.0
                eq(o, [P(k.points[0])[i], P(k.points[1])[i]]) { sign * ($0[1] - $0[0]) - d }
            case .radius, .diameter:
                guard let c = k.curves.first, let r = round(c) else { break }
                let t = k.kind == .radius ? d : d / 2
                eq(o, r.vars) { r.r($0, 0) - t }
            }
            if list.count == before { broken.insert(o) }
        }
        eqs = list
    }
}
