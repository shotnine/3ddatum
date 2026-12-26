import Foundation

public struct Body: Identifiable, Sendable {
    public var id: String
    public var shape: Shape
}
public struct SolvedSketch: Sendable {
    public var sketch: Sketch
    public var frame: Frame
    public var report: SketchSolver.Report
    public var regions: Regions?
}
/// Everything that exists at one point of the timeline.
public struct ModelState: Sendable {
    public var bodies: [Body] = []
    public var sketches: [UUID: SolvedSketch] = [:]
    public var planes: [UUID: Frame] = [:]
    /// The solids each feature added or removed, so that patterns can repeat them.
    var tools: [UUID: [(op: SolidOp, shape: Shape)]] = [:]
    public init() {}
    public func body(_ id: String) -> Shape? { bodies.first { $0.id == id }?.shape }
    var bounds: (Vec3, Vec3)? {
        var lo = Vec3(repeating: .infinity), hi = Vec3(repeating: -.infinity)
        for b in bodies { if let m = b.shape.bounds { lo = pointwiseMin(lo, m.0); hi = pointwiseMax(hi, m.1) } }
        return lo.x <= hi.x ? (lo, hi) : nil
    }
}

extension Shape {
    public var bounds: (Vec3, Vec3)? { mass().map { ($0.lo, $0.hi) } }
    func near(_ o: Shape) -> Bool {
        guard let a = bounds, let b = o.bounds else { return true }
        return (0..<3).allSatisfy { a.0[$0] <= b.1[$0] + 1e-4 && b.0[$0] <= a.1[$0] + 1e-4 }
    }
    public func ref(_ part: Part, _ i: Int, body: String) -> Ref? {
        switch part {
        case .face: face(i).map { Ref(body: body, part: .face, name: faceName(i), hint: $0.center) }
        case .edge: edge(i).map { Ref(body: body, part: .edge, name: edgeName(i), hint: $0.mid) }
        case .vertex: vertex(i).map { Ref(body: body, part: .vertex, name: "", hint: $0) }
        case .body: Ref(body: body, part: .body, name: "", hint: .zero)
        }
    }
}

/// Replays the timeline. Steps before the first change are taken from the last run.
public final class Builder: @unchecked Sendable {
    public struct Result: Sendable {
        public init(state: ModelState = ModelState(), errors: [UUID: String] = [:], env: Evaluator = Evaluator()) { self.state = state; self.errors = errors; self.env = env }
        public var state = ModelState()
        public var errors: [UUID: String] = [:]
        public var env = Evaluator()
    }
    private struct Step { var feature: Feature; var state: ModelState; var error: String? }
    private var steps: [Step] = []
    private var lastValues: [String: Double] = [:], lastUnit = LengthUnit.mm
    /// Folder that holds the design's imported files.
    public var files: URL?
    /// Called before each feature that has to be worked out.
    public var onStep: (@Sendable (Int, Int) -> Void)?
    public init(files: URL? = nil) { self.files = files }

    public func rebuild(_ d: Design) -> Result {
        let env = Evaluator(unit: d.unit, parameters: d.parameters)
        if env.values != lastValues || env.unit != lastUnit { steps = [] }
        lastValues = env.values; lastUnit = env.unit
        let list = Array(d.features.prefix(d.marker ?? d.features.count))
        var keep = 0
        while keep < min(steps.count, list.count), same(steps[keep].feature, list[keep]) { keep += 1 }
        let old = steps.count > keep && list.count <= keep ? steps : nil   // moving the marker back keeps later steps
        var run = Array(steps.prefix(keep))
        var state = run.last?.state ?? ModelState()
        for i in keep..<max(keep, list.count) {
            onStep?(i, list.count)
            var next = state
            var error: String?
            if !list[i].suppressed {
                do { try apply(list[i], &next, env) } catch let e { error = e.localizedDescription; if !list[i].isSketch { next = state } }
            }
            state = next
            run.append(Step(feature: list[i], state: state, error: error))
        }
        steps = old ?? run
        var r = Result(state: state, env: env)
        for s in run { if let e = s.error { r.errors[s.feature.id] = e } }
        return r
    }
    private func same(_ a: Feature, _ b: Feature) -> Bool { a.id == b.id && a.suppressed == b.suppressed && a.kind == b.kind }

    /// The state just before a feature, for editing it.
    public func state(before id: UUID) -> ModelState? {
        guard let i = steps.firstIndex(where: { $0.feature.id == id }) else { return nil }
        return i == 0 ? ModelState() : steps[i - 1].state
    }

    // MARK: Finding things again

    public static func find(_ r: Ref, in s: ModelState) -> (body: Int, index: Int)? {
        let order = s.bodies.indices.sorted { a, _ in s.bodies[a].id == r.body }
        func best(_ ok: (Shape, Int) -> Bool, within: Double = .infinity) -> (Int, Int)? {
            for b in order {
                let sh = s.bodies[b].shape
                var top = within, pick = -1
                let n = r.part == .face ? sh.faceCount : r.part == .edge ? sh.edgeCount : sh.vertexCount
                for i in 0..<n where ok(sh, i) {
                    let p = r.part == .face ? sh.face(i)?.center : r.part == .edge ? sh.edge(i)?.mid : sh.vertex(i)
                    if let p, (p - r.hint).length < top || pick < 0 && within == .infinity { top = (p - r.hint).length; pick = i }
                }
                if pick >= 0 { return (b, pick) }
            }
            return nil
        }
        switch r.part {
        case .body: return s.bodies.firstIndex { $0.id == r.body }.map { ($0, 0) }
        case .face: if let q = best({ $0.faceName($1) == r.name }) { return q }
        case .edge: if let q = best({ $0.edgeName($1) == r.name }) { return q }
        case .vertex: break
        }
        return best({ _, _ in true }, within: 1e-3)
    }
    private func faces(_ l: [Ref], _ s: ModelState) throws -> [Int: [Int]] { try grouped(l, s, "face") }
    private func grouped(_ l: [Ref], _ s: ModelState, _ what: String) throws -> [Int: [Int]] {
        guard !l.isEmpty else { throw Failure("Pick one or more \(what)s") }
        var out: [Int: [Int]] = [:]
        for r in l {
            guard let (b, i) = Self.find(r, in: s) else { throw Failure("A picked \(what) no longer exists. Edit this step and pick it again") }
            if !out[b, default: []].contains(i) { out[b, default: []].append(i) }
        }
        return out
    }

    public static func frame(_ p: PlaneRef, _ s: ModelState) throws -> Frame {
        switch p {
        case .xy: return .xy
        case .xz: return .xz
        case .yz: return .yz
        case .feature(let id):
            if let f = s.planes[id] ?? s.sketches[id]?.frame { return f }
            throw Failure("The plane this step uses is missing")
        case .face(let r):
            guard let (b, i) = find(r, in: s), let f = s.bodies[b].shape.face(i) else { throw Failure("The face this step sits on no longer exists") }
            guard f.kind == .plane else { throw Failure("The face this step sits on isn't flat any more") }
            return Frame(point: f.center, normal: f.normal)
        }
    }
    public static func axis(_ a: AxisRef, _ s: ModelState) throws -> (Vec3, Vec3) {
        switch a {
        case .x: return (.zero, Vec3(1, 0, 0))
        case .y: return (.zero, Vec3(0, 1, 0))
        case .z: return (.zero, Vec3(0, 0, 1))
        case .line(let id, let c):
            guard let k = s.sketches[id], case .line(let p, let q)? = k.sketch.curve(c)?.kind else { throw Failure("The axis line no longer exists") }
            let u = k.frame.to3D(k.sketch.pos(p)), v = k.frame.to3D(k.sketch.pos(q))
            return (u, (v - u).unit)
        case .edge(let r):
            guard let (b, i) = find(r, in: s), let e = s.bodies[b].shape.edge(i) else { throw Failure("The axis edge no longer exists") }
            switch e.kind {
            case .line, .circle, .arc: return (e.kind == .line ? e.start : e.center, e.dir)
            default: throw Failure("Only straight or round edges can be an axis")
            }
        case .face(let r):
            guard let (b, i) = find(r, in: s), let f = s.bodies[b].shape.face(i) else { throw Failure("The axis face no longer exists") }
            guard f.kind != .other else { throw Failure("This face has no axis") }
            return (f.kind == .plane ? f.center : f.axisO, f.axisD)
        }
    }

    /// Picked areas, grouped by the sketch or face they come from.
    private func profiles(_ l: [ProfileRef], _ s: ModelState) throws -> [(regions: Regions, picks: [Int], frame: Frame)] {
        guard !l.isEmpty else { throw Failure("Pick a closed sketch area or a flat face") }
        var out: [(Regions, [Int], Frame)] = []
        var seen: [UUID: Int] = [:]
        for p in l {
            switch p {
            case .face(let r):
                guard let (b, i) = Self.find(r, in: s), let f = s.bodies[b].shape.face(i) else { throw Failure("A picked face no longer exists") }
                out.append((try Regions(face: i, of: s.bodies[b].shape), [0], Frame(point: f.center, normal: f.normal)))
            case .area(let id, let curves, let point):
                guard let k = s.sketches[id] else { throw Failure("The sketch for this step is missing") }
                guard let g = k.regions, let i = Self.match(g, curves, k.frame.to3D(point)) else { throw Failure("The sketch has no closed area here any more") }
                if let n = seen[id] { if !out[n].1.contains(i) { out[n].1.append(i) } }
                else { seen[id] = out.count; out.append((g, [i], k.frame)) }
            }
        }
        return out
    }
    public static func match(_ g: Regions, _ curves: [Int], _ p: Vec3) -> Int? {
        let want = Set(curves)
        func score(_ i: Regions.Item) -> Double { let c = Set(i.curves); return Double(c.intersection(want).count) / Double(max(1, c.union(want).count)) }
        return g.items.indices.max { a, b in
            let x = score(g.items[a]), y = score(g.items[b])
            return abs(x - y) > 1e-9 ? x < y : (g.items[a].point - p).length > (g.items[b].point - p).length
        }.flatMap { score(g.items[$0]) > 0 ? $0 : nil }
    }

    // MARK: Adding and removing material

    private func add(_ shape: Shape, _ op: SolidOp, _ f: Feature, _ s: inout ModelState) throws {
        s.tools[f.id, default: []].append((op, shape))
        try merge([shape], op, f.tag, &s)
    }
    private func newBodies(_ shape: Shape, _ tag: String, _ s: inout ModelState) throws {
        for q in try shape.solids() { s.bodies.append(Body(id: freeID(tag, s), shape: q)) }
    }
    private func freeID(_ tag: String, _ s: ModelState) -> String {
        if !s.bodies.contains(where: { $0.id == tag }) { return tag }
        var n = 1
        while s.bodies.contains(where: { $0.id == "\(tag).\(n)" }) { n += 1 }
        return "\(tag).\(n)"
    }
    /// Puts a changed shape back. If it fell apart, the biggest piece keeps the identity.
    private func replace(_ i: Int, _ shape: Shape, _ tag: String, _ s: inout ModelState) throws {
        let parts = try shape.solids().sorted { ($0.mass()?.volume ?? 0) > ($1.mass()?.volume ?? 0) }
        s.bodies[i].shape = parts[0]
        for p in parts.dropFirst() { s.bodies.append(Body(id: freeID(tag, s), shape: p)) }
    }
    private func merge(_ tools: [Shape], _ op: SolidOp, _ tag: String, _ s: inout ModelState) throws {
        switch op {
        case .newBody: for t in tools { try newBodies(t, tag, &s) }
        case .join:
            let hit = s.bodies.indices.filter { b in tools.contains { t in s.bodies[b].shape.near(t) && (Shape.distance(s.bodies[b].shape, .body, 0, t, .body, 0)?.0 ?? 1) < 1e-4 } }
            guard let first = hit.first else { for t in tools { try newBodies(t, tag, &s) }; return }
            let joined = try s.bodies[first].shape.combine(.join, hit.dropFirst().map { s.bodies[$0].shape } + tools)
            try replace(first, joined, tag, &s)
            for i in hit.dropFirst().reversed() { s.bodies.remove(at: i) }
        case .cut, .intersect:
            var touched = false, gone: [Int] = []
            for i in s.bodies.indices {
                let near = tools.filter { s.bodies[i].shape.near($0) }
                if near.isEmpty { continue }
                let before = s.bodies[i].shape
                do {
                    var r = before
                    if op == .cut { r = try before.combine(.cut, near) } else { for t in near { r = try r.combine(.intersect, [t]) } }
                    if abs((r.mass()?.volume ?? 0) - (before.mass()?.volume ?? 0)) > 1e-7 || r.faceCount != before.faceCount { touched = true; try replace(i, r, tag, &s) }
                } catch let e as Failure where e.text.hasPrefix("Nothing is left") { if op == .cut { touched = true; gone.append(i) } }
            }
            for i in gone.reversed() { s.bodies.remove(at: i) }
            if !touched { throw Failure(op == .cut ? "The cut doesn't touch any body" : "Nothing overlaps here") }
        }
    }

    // MARK: Each kind of step

    private func reach(_ s: ModelState, _ f: Frame) -> (Double, Double) {
        guard let (lo, hi) = s.bounds else { return (-1000, 1000) }
        var a = 0.0, b = 0.0
        for i in 0..<8 { let h = f.height(Vec3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z)); a = min(a, h); b = max(b, h) }
        return (a - 1, b + 1)
    }

    private func apply(_ f: Feature, _ s: inout ModelState, _ env: Evaluator) throws {
        func len(_ t: String) throws -> Double { try env.value(t, .length) }
        func ang(_ t: String) throws -> Double { try env.value(t, .angle) * .pi / 180 }
        func num(_ t: String) throws -> Double { try env.value(t, .number) }
        let tag = f.tag
        switch f.kind {
        case .sketch(let k):
            let fr = try Self.frame(k.plane, s)
            var sk = k.sketch
            Self.refreshProjections(&sk, fr, s)
            let rep = SketchSolver.solve(&sk, env)
            var out = SolvedSketch(sketch: sk, frame: fr, report: rep, regions: nil)
            defer { s.sketches[f.id] = out }
            out.regions = try Regions(sk, on: fr)
            if !rep.solved { throw Failure("Some constraints in this sketch can't be met together") }

        case .plane(let k):
            let a = try Self.frame(k.base, s)
            switch k.mode {
            case .offset: s.planes[f.id] = a.moved(try len(k.value))
            case .middle:
                guard let r = k.second else { throw Failure("Pick a second plane or face") }
                let b = try Self.frame(r, s)
                guard abs(dot(a.z, b.z)) > 0.999 else { throw Failure("The two planes aren't parallel") }
                s.planes[f.id] = a.moved(a.height(b.o) / 2)
            case .angle:
                guard let r = k.axis else { throw Failure("Pick an edge or line to turn around") }
                let (o, d) = try Self.axis(r, s), t = Transform.rotate(try ang(k.value), about: o, d)
                s.planes[f.id] = Frame(point: t.apply(o), normal: t.apply(o + a.z) - t.apply(o))
            }

        case .extrude(let k):
            for (g, picks, fr) in try profiles(k.profiles, s) {
                let start = try len(k.startOffset), sign = k.flip ? -1.0 : 1.0
                var a = 0.0, b = 0.0
                switch k.extent {
                case .distance:
                    let d = try len(k.distance)
                    switch k.side {
                    case .one: b = d * sign
                    case .symmetric: a = -d / 2; b = d / 2
                    case .two: b = d * sign; a = -(try len(k.distance2)) * sign
                    }
                case .all:
                    let r = reach(s, fr)
                    if k.side == .one { b = sign > 0 ? r.1 : r.0 } else { (a, b) = r }
                case .toFace:
                    guard let r = k.to, let (q, i) = Self.find(r, in: s), let t = s.bodies[q].shape.face(i) else { throw Failure("Pick the face to extrude to") }
                    guard t.kind == .plane, abs(dot(t.normal, fr.z)) > 0.9999 else { throw Failure("Extruding to a face needs a flat face parallel to the profile") }
                    b = fr.height(t.center) - start
                }
                // The kernel measures from the profile's own plane, whose normal can differ from ours.
                try add(g.extrude(picks, from: a + start, to: b + start, taper: try ang(k.taper), tag: tag), k.op, f, &s)
            }

        case .revolve(let k):
            guard let ar = k.axis else { throw Failure("Pick a line to revolve around") }
            let (o, d) = try Self.axis(ar, s), a = try ang(k.angle)
            for (g, picks, _) in try profiles(k.profiles, s) {
                try add(g.revolve(picks, about: o, d, from: k.symmetric ? -a / 2 : 0, to: k.symmetric ? a / 2 : a, tag: tag), k.op, f, &s)
            }

        case .sweep(let k):
            guard let id = k.path, let p = s.sketches[id] else { throw Failure("Pick a sketch to follow") }
            let cs = p.sketch.curves.filter { !$0.construction && (k.curves.isEmpty || k.curves.contains($0.id)) }
            guard !cs.isEmpty else { throw Failure("The path sketch has no lines") }
            for (g, picks, _) in try profiles(k.profiles, s) { try add(g.sweep(picks, along: p.sketch, cs, on: p.frame, tag: tag), k.op, f, &s) }

        case .loft(let k):
            let l = try k.profiles.map { try profiles([$0], s)[0] }
            guard l.count > 1 else { throw Failure("A loft needs two or more profiles on different planes") }
            try add(Regions.loft(l.map { ($0.regions, $0.picks[0]) }, ruled: k.ruled, tag: tag), k.op, f, &s)

        case .primitive(let k):
            let a = try len(k.a), b = try len(k.b), c = try len(k.c), d = try len(k.d)
            guard a > 0, k.kind == .sphere || b > 0 || k.kind == .cone, ![.box, .cone, .coil].contains(k.kind) || c > 0 else { throw Failure("Sizes must be more than zero") }
            let q: Shape = switch k.kind {
            case .box: try .box(Vec3(a, b, c), tag: tag)
            case .cylinder: try .cylinder(a / 2, a / 2, b, tag: tag)
            case .cone: try .cylinder(a / 2, max(0, b / 2), c, tag: tag)
            case .sphere: try .sphere(a / 2, tag: tag)
            case .torus: try .torus(a / 2, b / 2, tag: tag)
            case .coil: try .coil(radius: a / 2, pitch: c, height: b, depth: d, base: d, tip: d, left: false, tag: tag)
            }
            let fr = try Self.frame(k.plane, s), at = Vec3(try len(k.x), try len(k.y), try len(k.z))
            var placed = fr
            placed.o = fr.o + fr.x * at.x + fr.y * at.y + fr.z * at.z
            try add(q.transformed(.place(placed)), k.op, f, &s)

        case .hole(let k):
            var fr = try Self.frame(k.plane, s)
            var spots = k.spots
            if let id = k.sketch {
                guard let q = s.sketches[id] else { throw Failure("The sketch with the hole positions is missing") }
                fr = q.frame
                let used = Set(q.sketch.curves.flatMap { c -> [Int] in if case .circle = c.kind { [] } else { c.points } })
                let centres = Set(q.sketch.curves.compactMap { c -> Int? in if case .circle(let m, _) = c.kind { m } else { nil } })
                spots = q.sketch.points.filter { $0.id != 0 && !used.contains($0.id) || centres.contains($0.id) }.map(\.p)
            }
            guard !spots.isEmpty else { throw Failure("Tap where the holes should go") }
            let r = try len(k.diameter) / 2, back = -reach(s, fr).0
            let depth = k.through ? back : try len(k.depth)
            guard r > 0, depth > 0 else { throw Failure("The hole needs a size and a depth") }
            // Half the hole's outline: x is the radius, y the height along the axis.
            var o: [Vec2] = [Vec2(0, 0)]
            switch k.style {
            case .simple: o.append(Vec2(r, 0))
            case .counterbore:
                let R = try len(k.headDiameter) / 2, h = try len(k.headDepth)
                guard R > r, h < depth else { throw Failure("The counterbore must be wider and shallower than the hole") }
                o += [Vec2(R, 0), Vec2(R, -h), Vec2(r, -h)]
            case .countersink:
                let R = try len(k.headDiameter) / 2, h = (R - r) / tan(try ang(k.sinkAngle) / 2)
                guard R > r, h < depth else { throw Failure("The countersink must be wider and shallower than the hole") }
                o += [Vec2(R, 0), Vec2(r, -h)]
            }
            o.append(Vec2(r, -depth))
            let tip = try ang(k.tip)
            o.append(Vec2(0, k.through || tip >= .pi - 0.01 || tip <= 0.1 ? -depth : -depth - r / tan(tip / 2)))
            var sk = Sketch()
            let ids = o.map { sk.addPoint($0) }
            for i in ids.indices { sk.add(.line(ids[i], ids[(i + 1) % ids.count])) }
            let g = try Regions(sk, on: .xz)
            guard !g.items.isEmpty else { throw Failure("This hole shape doesn't work") }
            let one = try g.revolve([0], about: .zero, Vec3(0, 0, 1), from: 0, to: 2 * .pi, tag: tag)
            let all = try spots.enumerated().map { i, p in var q = fr; q.o = fr.to3D(p); return try one.transformed(.place(q), tag: i == 0 ? "" : "\(tag)h\(i)") }
            for q in all { s.tools[f.id, default: []].append((.cut, q)) }
            try merge(all, .cut, tag, &s)

        case .thread(let k):
            guard let r = k.face, let (b, i) = Self.find(r, in: s), let c = s.bodies[b].shape.face(i), c.kind == .cylinder else { throw Failure("Pick a round face to thread") }
            let body = s.bodies[b].shape, pitch = try len(k.pitch), gap = try len(k.clearance)
            var lo = Double.infinity, hi = -Double.infinity
            for e in body.edges(ofFace: i) { if let q = body.edge(e) { for p in [q.start, q.mid, q.end] { let h = dot(p - c.axisO, c.axisD); lo = min(lo, h); hi = max(hi, h) } } }
            guard lo < hi, pitch > 0.05 else { throw Failure("This face can't be threaded") }
            if let l = try? len(k.length), l > 0 { lo = max(lo, hi - l) }
            // The middle of the face tells which side the material is on.
            let radial = { (p: Vec3) in p - c.axisO - c.axisD * dot(p - c.axisO, c.axisD) }
            let outer = faceIsOuter(body, i, c, radial)
            let H = pitch * 0.866, depth = (outer ? 0.6134 : 0.5413) * pitch + gap
            guard c.radius > depth * 1.2, H > 0 else { throw Failure("The pitch is too coarse for this size") }
            let base = Frame(o: c.axisO + c.axisD * (lo - pitch), z: c.axisD)
            let ridge = try Shape.coil(radius: c.radius, pitch: pitch, height: hi - lo + 2 * pitch, depth: outer ? -depth : depth, base: min(pitch * 0.92, pitch * 0.875 + gap), tip: pitch * 0.2, left: k.left, tag: tag).transformed(.place(base))
            let lane = try Shape.cylinder(c.radius + depth * 2, c.radius + depth * 2, hi - lo, tag: "\(tag)l").transformed(.place(Frame(o: c.axisO + c.axisD * lo, z: c.axisD)))
            let tool = try ridge.combine(.intersect, [lane])
            s.tools[f.id, default: []].append((.cut, tool))
            try replace(b, body.combine(.cut, [tool]), tag, &s)

        case .fillet(let k), .chamfer(let k):
            var round = false
            if case .fillet = f.kind { round = true }
            let r = try len(k.size)
            for (b, e) in try grouped(k.edges, s, "edge") {
                let q = s.bodies[b].shape
                s.bodies[b].shape = round ? try q.fillet(e, r, tag: tag) : try q.chamfer(e, r, tag: tag)
            }

        case .shell(let k):
            let t = try len(k.size)
            if k.faces.isEmpty {
                guard let b = s.bodies.firstIndex(where: { $0.id == k.body }) else { throw Failure("Pick the faces to open, or a body to hollow") }
                s.bodies[b].shape = try s.bodies[b].shape.shell([], t, tag: tag)
            } else {
                for (b, l) in try faces(k.faces, s) { s.bodies[b].shape = try s.bodies[b].shape.shell(l, t, tag: tag) }
            }
        case .draft(let k):
            guard let n = k.neutral else { throw Failure("Pick the plane where the size stays the same") }
            let fr = try Self.frame(n, s), a = try ang(k.size)
            for (b, l) in try faces(k.faces, s) { s.bodies[b].shape = try s.bodies[b].shape.draft(l, from: fr, a) }
        case .offsetFace(let k):
            let d = try len(k.size)
            for (b, l) in try faces(k.faces, s) { s.bodies[b].shape = try s.bodies[b].shape.offsetFaces(l, d) }
        case .deleteFace(let k):
            for (b, l) in try faces(k.faces, s) { s.bodies[b].shape = try s.bodies[b].shape.deletingFaces(l) }

        case .pattern(let k):
            var moves: [Transform] = []
            switch k.kind {
            case .mirror: moves = [.mirror(try Self.frame(k.mirror, s))]
            case .line:
                let (_, u) = try Self.axis(k.axis, s), (_, v) = try Self.axis(k.axis2, s)
                let n = Int(try num(k.count)), m = max(1, Int(try num(k.count2))), p = try len(k.spacing), q = m > 1 ? try len(k.spacing2) : 0
                for j in 0..<m { for i in 0..<max(1, n) where i + j > 0 { moves.append(.move(u * (Double(i) * p) + v * (Double(j) * q))) } }
            case .circle:
                let (o, d) = try Self.axis(k.axis, s), n = Int(try num(k.count)), a = try ang(k.angle)
                let step = abs(abs(a) - 2 * .pi) < 1e-6 ? a / Double(max(1, n)) : a / Double(max(1, n - 1))
                for i in 1..<max(2, n) where n > 1 { moves.append(.rotate(step * Double(i), about: o, d)) }
            }
            guard !moves.isEmpty else { throw Failure("The pattern needs a count of two or more") }
            guard moves.count <= 2000 else { throw Failure("That is more than 2000 copies") }
            guard !k.bodies.isEmpty || !k.features.isEmpty else { throw Failure("Pick what to repeat") }
            for id in k.bodies {
                guard let b = s.bodies.firstIndex(where: { $0.id == id }) else { throw Failure("A picked body no longer exists") }
                let src = s.bodies[b].shape
                let copies = try moves.enumerated().map { try src.transformed($1, tag: "\(tag)\($0)") }
                if k.join { try replace(b, src.combine(.join, copies), tag, &s) } else { for c in copies { try newBodies(c, tag, &s) } }
            }
            for id in k.features {
                guard let tools = s.tools[id] else { throw Failure("Only steps that add or remove material can be repeated") }
                for (op, t) in tools { try merge(moves.enumerated().map { try t.transformed($1, tag: "\(tag)\($0)") }, op, tag, &s) }
            }

        case .combine(let k):
            guard let t = k.target, let b = s.bodies.firstIndex(where: { $0.id == t }) else { throw Failure("Pick the body to keep") }
            let tools = s.bodies.filter { k.tools.contains($0.id) && $0.id != t }
            guard !tools.isEmpty else { throw Failure("Pick one or more other bodies") }
            try replace(b, s.bodies[b].shape.combine(k.op, tools.map(\.shape)), tag, &s)
            if !k.keep { s.bodies.removeAll { b in tools.contains { $0.id == b.id } } }

        case .split(let k):
            let fr = try Self.frame(k.plane, s)
            guard !k.bodies.isEmpty else { throw Failure("Pick a body to split") }
            for id in k.bodies {
                guard let b = s.bodies.firstIndex(where: { $0.id == id }) else { throw Failure("A picked body no longer exists") }
                try replace(b, s.bodies[b].shape.split(by: fr, tag: tag), tag, &s)
            }

        case .move(let k):
            let (o, d) = try Self.axis(k.axis, s), z = try num(k.scale)
            guard z > 0 else { throw Failure("The scale must be more than zero") }
            guard !k.bodies.isEmpty else { throw Failure("Pick a body to move") }
            for id in k.bodies {
                guard let b = s.bodies.firstIndex(where: { $0.id == id }) else { throw Failure("A picked body no longer exists") }
                let c = s.bodies[b].shape.mass()?.center ?? .zero
                let t = Transform.scale(z, about: c).then(.rotate(try ang(k.angle), about: o, d)).then(.move(Vec3(try len(k.x), try len(k.y), try len(k.z))))
                let q = try s.bodies[b].shape.transformed(t, tag: k.copy ? tag : "")
                if k.copy { try newBodies(q, tag, &s) } else { s.bodies[b].shape = q }
            }

        case .removeBody(let l): s.bodies.removeAll { l.contains($0.id) }

        case .importFile(let k):
            guard let u = files?.appendingPathComponent(k.file), FileManager.default.fileExists(atPath: u.path) else { throw Failure("The imported file is missing") }
            let q = k.isMesh ? try Shape.from(try TriMesh.read(u), tag: tag) : try Shape.read(u.path, tag: tag)
            if q.solidCount == 0 { s.bodies.append(Body(id: freeID(tag, s), shape: q)) } else { try newBodies(q, tag, &s) }
        }
    }

    /// Whether a cylinder's material is inside it (a shaft) or outside (a hole).
    private func faceIsOuter(_ b: Shape, _ i: Int, _ c: Shape.FaceInfo, _ radial: (Vec3) -> Vec3) -> Bool {
        guard let d = try? b.display(linear: 0.5), let t = d.triangleFace.firstIndex(of: Int32(i)) else { return true }
        let v = Int(d.triangles[3 * t]), p = d.positions[v], n = d.normals[v]
        return dot(radial(Vec3(Double(p.x), Double(p.y), Double(p.z))), Vec3(Double(n.x), Double(n.y), Double(n.z))) > 0
    }

    /// Moves projected curves to where their edges are now.
    static func refreshProjections(_ s: inout Sketch, _ f: Frame, _ m: ModelState) {
        for i in s.curves.indices {
            guard let r = s.curves[i].source, let (b, e) = find(r, in: m), let p = m.bodies[b].shape.project(edge: e, on: f) else { continue }
            func set(_ id: Int, _ v: Vec2) { if let k = s.index(id), id != 0 { s.points[k].p = v } }
            switch (s.curves[i].kind, p) {
            case (.line(let a, let c), .line(let u, let v)): 
                // Keep each end on its own side if the edge now runs the other way.
                if (s.pos(a) - u).length + (s.pos(c) - v).length <= (s.pos(a) - v).length + (s.pos(c) - u).length { set(a, u); set(c, v) } else { set(a, v); set(c, u) }
            case (.circle(let c, _), .circle(let o, let r)): set(c, o); s.curves[i].kind = .circle(center: c, r: r)
            case (.arc(let c, let a, let q), .arc(let o, let r, let x, let y)): set(c, o); set(a, o + .polar(x, r)); set(q, o + .polar(y, r))
            case (.spline(let ids, _), .spline(let pts, _)) where ids.count == pts.count: for (k, v) in zip(ids, pts) { set(k, v) }
            default: break
            }
        }
    }
}
