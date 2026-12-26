import DatumCore
import Foundation

nonisolated(unsafe) var bad = 0, good = 0
func check(_ ok: Bool, _ what: String) { if ok { good += 1 } else { bad += 1; print("  ✗ \(what)") } }
func near(_ a: Double?, _ b: Double, _ what: String, _ tol: Double = 1e-6) {
    let ok = a.map { abs($0 - b) <= max(tol, abs(b) * tol) } ?? false
    check(ok, "\(what): got \(a.map { "\($0)" } ?? "nothing"), expected \(b)")
}
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("datum-dev-\(getpid())")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

struct Bench {
    var d = Design(name: "Test"), b = Builder(files: tmp)
    var r = Builder.Result()
    @discardableResult mutating func add(_ n: String, _ k: Feature.Kind) -> UUID { let f = Feature(name: n, kind: k); d.features.append(f); r = b.rebuild(d); return f.id }
    mutating func edit(_ id: UUID, _ k: Feature.Kind) { d.features[d.features.firstIndex { $0.id == id }!].kind = k; r = b.rebuild(d) }
    func ok(_ w: String) { check(r.errors.isEmpty, "\(w): \(r.errors.values.joined(separator: "; "))"); for q in r.state.bodies { check(q.shape.isValid, "\(w): \(q.id) is a valid solid") } }
    var volume: Double { r.state.bodies.reduce(0) { $0 + ($1.shape.mass()?.volume ?? 0) } }
    func area(_ id: UUID, at p: Vec2) -> ProfileRef {
        let s = r.state.sketches[id]!, q = s.frame.to3D(p)
        func far(_ a: Vec3) -> Double { let d: Vec3 = a - q; return d.length }
        let i = s.regions!.items.min { far($0.point) < far($1.point) }!
        return .area(sketch: id, curves: i.curves, point: s.frame.to2D(i.point))
    }
    func edges(_ ok: (Shape.EdgeInfo) -> Bool) -> [Ref] {
        r.state.bodies.flatMap { b in (0..<b.shape.edgeCount).filter { b.shape.edge($0).map(ok) ?? false }.compactMap { b.shape.ref(.edge, $0, body: b.id) } }
    }
    func faces(_ ok: (Shape.FaceInfo) -> Bool) -> [Ref] {
        r.state.bodies.flatMap { b in (0..<b.shape.faceCount).filter { b.shape.face($0).map(ok) ?? false }.compactMap { b.shape.ref(.face, $0, body: b.id) } }
    }
    /// A w × h plate, `t` thick, with driving dimensions.
    static func plate(_ w: String, _ h: String, _ t: String, params: [Parameter] = []) -> (Bench, sketch: UUID, extrude: UUID) {
        var q = Bench(); q.d.parameters = params
        var s = Sketch()
        let l = s.addRectangle(Vec2(0, 0), Vec2(30, 20))
        if case .line(let a, _)? = s.curve(l[0])?.kind { s.merge(a, into: 0) }
        s.constrain(.distance, curves: [l[0]], w); s.constrain(.distance, curves: [l[1]], h)
        let id = q.add("Sketch", .sketch(SketchFeature(plane: .xy, sketch: s)))
        var e = ExtrudeFeature(); e.profiles = [q.area(id, at: Vec2(5, 5))]; e.distance = t
        let x = q.add("Extrude", .extrude(e))
        return (q, id, x)
    }
}

func expressions() {
    let e = Evaluator(unit: .mm, parameters: [Parameter(name: "area", expr: "width * 2"), Parameter(name: "width", expr: "1 in + 4.6")])
    near(try? e.value("width"), 30, "inches plus bare mm"); near(try? e.value("area / 4"), 15, "parameters in any order")
    near(try? e.value("2^3 + sqrt(16) * (1 - 3)"), 0, "precedence"); near(try? e.value("-5 + 1cm"), 5, "units attached to numbers")
    near(try? e.value("sin(30) * 10"), 5, "degrees"); near(try? e.value("45 deg", .angle), 45, "angle unit"); near(try? e.value("max(3, width, 7)"), 30, "max")
    let i = Evaluator(unit: .inch); near(try? i.value("0.5"), 12.7, "inch document"); near(try? i.value("10 mm + 1"), 35.4, "mixed units")
    for t in ["", "2 +", "foo", "1/0", "(3", "3 4"] { check((try? e.value(t)) == nil, "“\(t)” is refused") }
    check(!Evaluator(parameters: [Parameter(name: "a", expr: "b"), Parameter(name: "b", expr: "a")]).problems.isEmpty, "circular parameters are reported")
}

func sketches() {
    let env = Evaluator()
    var s = Sketch()
    let l = s.addRectangle(Vec2(1, 2), Vec2(33, 21))
    var r = SketchSolver.solve(&s, env)
    check(r.solved, "rectangle solves"); check(r.freedom == 4, "free rectangle has 4 freedoms, got \(r.freedom)")
    s.constrain(.distance, curves: [l[0]], "40"); s.constrain(.distance, curves: [l[1]], "25")
    if case .line(let a, _)? = s.curve(l[0])?.kind { s.merge(a, into: 0) }
    r = SketchSolver.solve(&s, env)
    check(r.solved && r.freedom == 0 && r.redundant == 0, "dimensioned rectangle is fully defined: \(r)")
    near(s.points.map(\.p.x).max(), 40, "width"); near(s.points.map(\.p.y).max(), 25, "height")
    s.constrain(.distance, curves: [l[2]], "41"); r = SketchSolver.solve(&s, env)
    check(!r.solved, "contradicting dimension is reported")

    // A slot: two arcs joined by tangent lines.
    var t = Sketch()
    let c1 = t.addPoint(Vec2(0, 0)), c2 = t.addPoint(Vec2(31, 1)), p = [Vec2(1, 6), Vec2(29, 5), Vec2(30, -6), Vec2(-1, -4)].map { t.addPoint($0) }
    let top = t.add(.line(p[0], p[1])), bot = t.add(.line(p[2], p[3])), a1 = t.add(.arc(center: c1, a: p[0], b: p[3])), a2 = t.add(.arc(center: c2, a: p[2], b: p[1]))
    for (x, y) in [(top, a1), (top, a2), (bot, a1), (bot, a2)] { t.constrain(.tangent, curves: [x, y]) }
    t.constrain(.radius, curves: [a1], "5"); t.constrain(.distance, points: [c1, c2], "30"); t.constrain(.horizontal, points: [c1, c2])
    t.constrain(.equal, curves: [a1, a2]); t.merge(c1, into: 0)
    r = SketchSolver.solve(&t, env)
    check(r.solved, "slot solves: \(r)"); near(t.radius(t.curve(a2)!), 5, "slot's far radius follows"); near(abs(t.pos(p[0]).y), 5, "slot side is flat")
    // Dragging keeps constraints and follows the finger.
    var g = Sketch(); let q = g.addPoint(Vec2(10, 0)); let ln = g.add(.line(0, q)); g.constrain(.distance, curves: [ln], "10")
    r = SketchSolver.solve(&g, env, drag: (q, Vec2(0, 50)))
    near(g.pos(q).length, 10, "dragged line keeps its length"); check(g.pos(q).y > 9.9, "dragged line follows: \(g.pos(q))")
    // Angle, equal, symmetric, midpoint, point on circle.
    var h = Sketch(); let a = h.addPoint(Vec2(20, 1)), b = h.addPoint(Vec2(9, 12)); let u = h.add(.line(0, a)), v = h.add(.line(0, b))
    h.constrain(.horizontal, curves: [u]); h.constrain(.angle, curves: [u, v], "60"); h.constrain(.equal, curves: [u, v]); h.constrain(.distance, curves: [u], "2 in")
    let m = h.addPoint(Vec2(3, 3)); h.constrain(.midpoint, points: [m], curves: [v])
    let k = h.add(.circle(center: 0, r: 4)); h.constrain(.pointOn, points: [m], curves: [k])
    r = SketchSolver.solve(&h, env)
    check(r.solved && r.freedom == 0, "angle sketch: \(r)"); near(h.pos(b).angle * 180 / .pi, 60, "60°"); near(h.pos(b).length, 50.8, "equal to 2 in"); near(h.radius(h.curve(k)!), 25.4, "circle through the middle")
    // Speed: 100 linked squares.
    var w = Sketch(); for i in 0..<100 { let l = w.addRectangle(Vec2(Double(i) * 10, 0), Vec2(Double(i) * 10 + 8, 7)); w.constrain(.distance, curves: [l[0]], "9"); w.constrain(.distance, curves: [l[1]], "6") }
    let t0 = Date(); r = SketchSolver.solve(&w, env); let ms = Date().timeIntervalSince(t0) * 1000
    check(r.solved && ms < 300, "400-line sketch takes \(Int(ms)) ms"); print("  400 lines solved in \(Int(ms)) ms")
}

func sketchEdits() {
    let env = Evaluator()
    func areas(_ s: Sketch) -> [Double] { ((try? Regions(s, on: .xy))?.items.map(\.area) ?? []).sorted() }
    // Trim a line crossing a circle, and the circle itself.
    var s = Sketch(); let c = s.add(.circle(center: 0, r: 5)), l = s.add(.line(s.addPoint(Vec2(-10, 0)), s.addPoint(Vec2(10, 0))))
    check(areas(s).count == 2, "a line through a circle makes two halves")
    try! s.trim(l, at: Vec2(-8, 0)); near(s.measure(SketchConstraint(id: 0, kind: .distance, curves: [l])), 15, "outer end trimmed")
    try! s.trim(l, at: Vec2(8, 0)); near(s.measure(SketchConstraint(id: 0, kind: .distance, curves: [l])), 10, "other end trimmed")
    try! s.trim(c, at: Vec2(0, -5)); let r = SketchSolver.solve(&s, env); check(r.solved, "trimmed sketch solves"); let a = areas(s); check(a.count == 1, "half disc is left"); near(a.first, .pi * 12.5, "half disc area", 1e-5)
    var m = Sketch(); let ln = m.add(.line(m.addPoint(Vec2(0, 1)), m.addPoint(Vec2(30, 1)))); for x in [10.0, 20] { m.add(.line(m.addPoint(Vec2(x, 0)), m.addPoint(Vec2(x, 5)))) }
    try! m.trim(ln, at: Vec2(15, 1)); check(m.curves.count == 4, "trimming the middle leaves two pieces")
    // Round every corner of a dimensioned rectangle; its size must not change.
    var f = Sketch(); let e = f.addRectangle(.zero, Vec2(30, 20)); f.constrain(.distance, curves: [e[0]], "40"); f.constrain(.distance, curves: [e[1]], "20")
    _ = SketchSolver.solve(&f, env); let corners = f.points.map(\.id).filter { $0 != 0 }
    for q in corners { do { try f.fillet(corner: q, "3", env) } catch { check(false, "fillet: \(error.localizedDescription)") } }
    let fr = SketchSolver.solve(&f, env); check(fr.solved, "rounded rectangle solves: \(fr.failing)"); near(areas(f).first, 800 - (4 - .pi) * 9, "rounded rectangle area", 1e-5)
    check((try? f.fillet(corner: 0, "3", env)) == nil, "no corner, no fillet")
    // Offsets, including back in through the arcs.
    var o = f; try! o.offset(e[0], "2", env); let or = SketchSolver.solve(&o, env); check(or.solved, "offset solves"); near(areas(o).reduce(0, +), 44 * 24 - (4 - .pi) * 25, "offset outwards", 1e-5)
    o = f; do { try o.offset(e[0], "-1", env); near(areas(o).max(), 38 * 18 - (4 - .pi) * 4, "offset inwards", 1e-5); check(areas(o).count == 2, "offset inwards makes a rim") } catch { check(false, "inwards: \(error.localizedDescription)") }
    o = f; check((try? o.offset(e[0], "-5", env)) == nil, "too large an offset is refused")
    // Mirror keeps following the original.
    var q = Sketch(); let ax = q.add(.line(0, q.addPoint(Vec2(0, 50))), construction: true); q.constrain(.vertical, curves: [ax]); let k = q.add(.circle(center: q.addPoint(Vec2(10, 10)), r: 3))
    let tw = try! q.mirror([k], across: ax)[0]; q.constrain(.radius, curves: [k], "4"); let qr = SketchSolver.solve(&q, env); check(qr.solved, "mirror solves"); near(q.radius(q.curve(tw)!), 4, "mirrored circle follows"); near(q.center(q.curve(tw)!)!.x, -q.center(q.curve(k)!)!.x, "mirrored place")
    // Polygon, slot, three-point arc.
    var g = Sketch(); g.addPolygon(center: 0, tip: Vec2(10, 0), sides: 6); near(areas(g).first, 1.5 * 3.0.squareRoot() * 100, "hexagon area", 1e-6); check(SketchSolver.solve(&g, env).solved, "hexagon solves")
    g = Sketch(); g.addSlot(0, g.addPoint(Vec2(20, 0)), r: 4); near(areas(g).first, 160 + .pi * 16, "slot area", 1e-6); let sr = SketchSolver.solve(&g, env); check(sr.solved && sr.freedom == 3 && sr.redundant == 0, "slot from the origin keeps one end and a width free, got \(sr.freedom)")
    g = Sketch(); let ar = g.addArc(g.addPoint(Vec2(5, 0)), g.addPoint(Vec2(-5, 0)), through: Vec2(0, -5))!; near(g.radius(g.curve(ar)!), 5, "arc through three points"); check(g.polyline(g.curve(ar)!).contains { $0.y < -4.9 }, "arc goes through the third point")
}

func solids() {
    // Parameters drive the model, and later steps survive the change.
    var (q, sk, ex) = Bench.plate("width", "20", "10", params: [Parameter(name: "width", expr: "30")])
    q.ok("plate"); near(q.volume, 6000, "plate volume")
    var f = EdgeFeature(); f.size = "2"; f.edges = q.edges { $0.kind == .line && abs($0.dir.z) > 0.9 }
    check(f.edges.count == 4, "four upright edges"); q.add("Fillet", .fillet(f)); q.ok("fillet")
    let filleted: Double = 6000 - (4 - Double.pi) * 4 * 10; near(q.volume, filleted, "filleted volume")
    var sh = FaceFeature(size: "1"); sh.faces = q.faces { $0.kind == .plane && $0.normal.z > 0.9 }
    q.add("Shell", .shell(sh)); q.ok("shell"); let rr = (28.0 * 18 - (4 - .pi) * 1) * 9; near(q.volume, filleted - rr, "shelled volume")
    q.d.parameters[0].expr = "50"; q.r = q.b.rebuild(q.d); q.ok("after widening")
    near(q.volume, (50 * 20 - (4 - .pi) * 4) * 10 - (48.0 * 18 - (4 - .pi)) * 9, "fillet and shell follow the parameter")
    // Adding a circle to the sketch must not lose the outline's edges.
    if case .sketch(var s) = q.d.features[0].kind { s.sketch.add(.circle(center: s.sketch.addPoint(Vec2(25, 10)), r: 3)); q.edit(sk, .sketch(s)) }
    q.ok("sketch gains a circle"); check(q.r.state.bodies.count == 1, "still one body")
    _ = ex
    // Suppressing and the marker.
    q.d.features[3].suppressed = true; q.r = q.b.rebuild(q.d); q.ok("suppressed shell"); q.d.marker = 2; q.r = q.b.rebuild(q.d); check(q.r.state.bodies.count == 1 && q.r.errors.isEmpty, "marker moves back")

    // Symmetric, taper, cut, two areas.
    var (t, ts, te) = Bench.plate("20", "20", "10")
    if case .extrude(var e) = t.d.feature(te)!.kind { e.side = .symmetric; t.edit(te, .extrude(e)); near(t.r.state.bodies.first?.shape.mass()?.center.z, 0, "symmetric is centred", 1e-6); e.side = .one; e.taper = "10"; t.edit(te, .extrude(e)) }
    t.ok("taper"); let k = tan(10 * Double.pi / 180) * 10, A = 400.0, B = (20 + 2 * k) * (20 + 2 * k); near(t.volume, 10 / 3 * (A + B + (A * B).squareRoot()), "tapered outwards", 1e-6)
    _ = ts
}

func making() {
    // Revolve a square into a ring.
    var q = Bench(), s = Sketch(); _ = s.addRectangle(Vec2(10, 0), Vec2(14, 3))
    var id = q.add("S", .sketch(SketchFeature(plane: .xz, sketch: s)))
    var v = RevolveFeature(); v.profiles = [q.area(id, at: Vec2(12, 1))]; v.axis = .z
    let rid = q.add("R", .revolve(v)); q.ok("ring"); near(q.volume, .pi * (196 - 100) * 3, "ring volume")
    v.angle = "90"; q.edit(rid, .revolve(v)); q.ok("quarter ring"); near(q.volume, .pi * 96 * 3 / 4, "quarter ring volume")
    // Sweep a circle along an L with a mitred corner.
    q = Bench(); s = Sketch(); s.add(.circle(center: 0, r: 2)); id = q.add("S", .sketch(SketchFeature(plane: .xy, sketch: s)))
    var p = Sketch(); let a = p.addPoint(Vec2(0, 30)), b = p.addPoint(Vec2(40, 30)); p.add(.line(0, a)); p.add(.line(a, b))
    let path = q.add("P", .sketch(SketchFeature(plane: .xz, sketch: p)))
    var w = SweepFeature(); w.profiles = [q.area(id, at: .zero)]; w.path = path; q.add("W", .sweep(w)); q.ok("sweep"); near(q.volume, .pi * 4 * 70, "swept volume", 1e-3)
    // Loft between a square and a circle.
    q = Bench(); s = Sketch(); _ = s.addRectangle(Vec2(-10, -10), Vec2(10, 10)); id = q.add("S", .sketch(SketchFeature(plane: .xy, sketch: s)))
    var pf = PlaneFeature(base: .xy); pf.value = "25"; let pl = q.add("Plane", .plane(pf))
    s = Sketch(); s.add(.circle(center: 0, r: 5)); let top = q.add("S2", .sketch(SketchFeature(plane: .feature(pl), sketch: s)))
    var l = LoftFeature(); l.profiles = [q.area(id, at: .zero), q.area(top, at: .zero)]; q.add("L", .loft(l)); q.ok("loft"); check(q.volume > 25 * 78.5 && q.volume < 25 * 400, "loft volume \(q.volume)")
    // Primitives.
    let turn = Double.pi, volumes: [(PrimitiveFeature.Kind, Double)] = [(.box, 8000), (.cylinder, turn * 3000), (.cone, turn / 3 * 3500), (.sphere, turn * 4000 / 3), (.torus, turn * turn * 1000)]
    for (k, vol) in volumes {
        q = Bench(); q.add(k.rawValue, .primitive(PrimitiveFeature(k))); q.ok(k.rawValue); near(q.volume, vol, "\(k.rawValue) volume", 1e-5)
    }
    q = Bench(); q.add("Coil", .primitive(PrimitiveFeature(.coil))); q.ok("coil"); check(q.volume > 100, "coil volume \(q.volume)")
    // Text-like outline with a hole in it.
    q = Bench(); s = Sketch(); var tx = SketchText(id: s.newID(), text: "O", at: Vec2(3, 3), height: 10)
    func sq(_ r: Double) -> [[Vec2]] { let c = [Vec2(-r, -r), Vec2(r, -r), Vec2(r, r), Vec2(-r, r)]; return (0..<4).map { [c[$0], c[($0 + 1) % 4]] } }
    tx.outline = sq(0.5) + sq(0.3); s.texts = [tx]; id = q.add("T", .sketch(SketchFeature(plane: .xy, sketch: s)))
    check(q.r.state.sketches[id]!.regions!.items.count == 2, "letter O gives a ring and its middle")
}

func editing() {
    // Holes on a face, then patterns.
    var (q, _, ex) = Bench.plate("60", "40", "8")
    let top = q.faces { $0.normal.z > 0.9 }[0]
    var h = HoleFeature(plane: .face(top)); h.spots = [Vec2(10, 10)]; h.diameter = "6"
    let hid = q.add("Hole", .hole(h)); q.ok("hole"); let one = Double.pi * 9 * 8; near(q.volume, 60 * 40 * 8 - one, "through hole")
    var p = PatternFeature(.line); p.features = [hid]; p.count = "3"; p.spacing = "20"; p.count2 = "2"; p.spacing2 = "20"
    let pid = q.add("Pattern", .pattern(p)); q.ok("pattern"); near(q.volume, 19200 - 6 * one, "six holes")
    if case .extrude(var e) = q.d.feature(ex)!.kind { e.distance = "12"; q.edit(ex, .extrude(e)) }; q.ok("thicker"); near(q.volume, 60 * 40 * 12 - 6 * .pi * 9 * 12, "holes stay through")
    h.style = .counterbore; h.headDiameter = "11"; h.headDepth = "4"; q.edit(hid, .hole(h)); q.ok("counterbores"); near(q.volume, 28800 - 6 * .pi * (9 * 12 + (30.25 - 9) * 4), "counterbore volume")
    h.style = .countersink; h.headDiameter = "12"; q.edit(hid, .hole(h)); q.ok("countersinks"); near(q.volume, 28800 - 6 * .pi * (9 * 12 + 3 / 3 * (36 + 18 + 9) - 27), "countersink volume")
    _ = pid
    // Draw on the top face, extrude to join and cut.
    var (j, _, _) = Bench.plate("30", "20", "10")
    var s = Sketch(); s.add(.circle(center: s.addPoint(Vec2(15, 10)), r: 4))
    let on = j.add("On top", .sketch(SketchFeature(plane: .face(j.faces { $0.normal.z > 0.9 }[0]), sketch: s)))
    var e = ExtrudeFeature(); e.profiles = [j.area(on, at: Vec2(15, 10))]; e.distance = "5"; e.op = .join
    let bid = j.add("Boss", .extrude(e)); j.ok("boss"); near(j.volume, 6000 + .pi * 16 * 5, "boss volume"); check(j.r.state.bodies.count == 1, "boss joins the plate")
    e.op = .cut; e.flip = true; e.extent = .all; j.edit(bid, .extrude(e)); j.ok("cut through"); near(j.volume, 6000 - .pi * 160, "cut volume")
    // Push a face, combine, split, mirror, move.
    var x = ExtrudeFeature(); x.profiles = [.face(j.faces { $0.normal.x > 0.9 }[0])]; x.op = .join; x.distance = "5"
    j.add("Push", .extrude(x)); j.ok("push face"); near(j.volume, 7000 - .pi * 160, "pushed volume")
    var m = PatternFeature(.mirror); m.bodies = [j.r.state.bodies[0].id]; m.mirror = .yz; m.join = true
    j.add("Mirror", .pattern(m)); j.ok("mirror"); near(j.volume, 2 * (7000 - .pi * 160), "mirrored volume"); check(j.r.state.bodies.count == 1, "mirror joins")
    var sp = SplitFeature(); sp.bodies = [j.r.state.bodies[0].id]; sp.plane = .xz
    var off = PlaneFeature(base: .xz); off.value = "-10"; let mid = j.add("Mid", .plane(off)); sp.plane = .feature(mid)
    j.add("Split", .split(sp)); j.ok("split"); check(j.r.state.bodies.count == 2, "split makes two bodies, got \(j.r.state.bodies.count)"); near(j.volume, 2 * (7000 - .pi * 160), "split keeps volume")
    var c = CombineFeature(); c.target = j.r.state.bodies[0].id; c.tools = [j.r.state.bodies[1].id]; j.add("Combine", .combine(c)); j.ok("combine"); check(j.r.state.bodies.count == 1, "combined")
    var mv = MoveFeature(); mv.bodies = [j.r.state.bodies[0].id]; mv.x = "100"; mv.copy = true; j.add("Copy", .move(mv)); j.ok("copy"); check(j.r.state.bodies.count == 2, "copied")
    // Chamfer, offset face, draft, delete face, hollow.
    var (g, _, _) = Bench.plate("30", "20", "10")
    var ch = EdgeFeature(); ch.size = "1"; ch.edges = g.edges { $0.start.z > 9 && $0.end.z > 9 }; let cid = g.add("Chamfer", .chamfer(ch)); g.ok("chamfer"); near(g.volume, 6000 - (0.5 * 100 - 4 / 3.0 + 0), "chamfer volume", 1e-3)
    g.d.features.removeAll { $0.id == cid }; g.r = g.b.rebuild(g.d)
    var o = FaceFeature(size: "3"); o.faces = g.faces { $0.normal.x > 0.9 }; let oid = g.add("Offset", .offsetFace(o)); g.ok("offset face"); near(g.volume, 6600, "offset volume"); g.d.features.removeAll { $0.id == oid }
    var dr = FaceFeature(size: "5"); dr.faces = o.faces; dr.neutral = .xy; let did = g.add("Draft", .draft(dr)); g.ok("draft"); near(abs(g.volume - 6000), 0.5 * 100 * tan(5 * .pi / 180) * 20, "draft volume", 1e-5); g.d.features.removeAll { $0.id == did }
    var hh = HoleFeature(plane: .xy); hh.spots = [Vec2(10, 10)]; hh.plane = .face(g.faces { $0.normal.z > 0.9 }[0]); g.add("Hole", .hole(hh)); let holed = g.volume
    var df = FaceFeature(); df.faces = g.faces { $0.kind == .cylinder }; g.add("Heal", .deleteFace(df)); g.ok("delete face"); check(holed < 5999, "hole was there"); near(g.volume, 6000, "hole healed")
    var hol = FaceFeature(size: "2"); hol.body = g.r.state.bodies[0].id; g.add("Hollow", .shell(hol)); g.ok("hollow"); near(g.volume, 6000 - 26 * 16 * 6, "hollow volume")
    // A lost reference is an error, not a crash.
    g.d.features.remove(at: 1); g.r = g.b.rebuild(g.d); check(!g.r.errors.isEmpty, "missing body is reported")
    // Polar pattern of bodies.
    var y = Bench(); var cy = PrimitiveFeature(.cylinder); cy.x = "30"; y.add("Peg", .primitive(cy)); var pp = PatternFeature(.circle); pp.bodies = [y.r.state.bodies[0].id]; y.add("Ring", .pattern(pp)); y.ok("polar"); check(y.r.state.bodies.count == 6, "six pegs")
}

func threads() {
    var q = Bench(); var c = PrimitiveFeature(.cylinder); c.a = "10"; c.b = "20"; q.add("Bolt", .primitive(c)); let before = q.volume
    var t = ThreadFeature(); t.face = q.faces { $0.kind == .cylinder }[0]; t.pitch = "1.5"; q.add("Thread", .thread(t)); q.ok("outside thread")
    check(q.volume < before * 0.93 && q.volume > before * 0.65, "thread removes a sensible amount: \(q.volume / before)")
    check(q.r.state.bodies.count == 1, "one threaded body, got \(q.r.state.bodies.count)")
    var (n, _, _) = Bench.plate("20", "20", "8"); var h = HoleFeature(plane: .face(n.faces { $0.normal.z > 0.9 }[0])); h.spots = [Vec2(10, 10)]; h.diameter = "8.5"; n.add("Hole", .hole(h)); let v0 = n.volume
    t.face = n.faces { $0.kind == .cylinder }[0]; n.add("Tap", .thread(t)); n.ok("inside thread"); check(n.volume < v0 - 20 && n.volume > v0 - 400, "tapped hole: \(v0 - n.volume)")
}

func files() {
    var (q, _, _) = Bench.plate("30", "20", "10")
    var h = HoleFeature(plane: .face(q.faces { $0.normal.z > 0.9 }[0])); h.spots = [Vec2(10, 10)]; q.add("Hole", .hole(h))
    let s = q.r.state.bodies[0].shape, vol = q.volume
    for ext in ["step", "igs"] {
        let u = tmp.appendingPathComponent("a.\(ext)")
        do {
            if ext == "step" { try Shape.writeSTEP([(s, "Plate é", SIMD3(1, 0.5, 0)), (s, "Two", SIMD3(0, 0, 1)), (s.transformed(.move(Vec3(500, 0, 0))), "Far", SIMD3(0, 1, 0))], to: u.path) } else { try Shape.writeIGES([s], to: u.path) }
            var i = Bench(); i.add("Import", .importFile(ImportFeature(file: u.lastPathComponent))); i.ok(ext); near(i.volume, ext == "step" ? 3 * vol : vol, "\(ext) round trip", 1e-5)
            if ext == "step" { check(i.r.state.bodies.count == 3, "three bodies in STEP"); check(i.r.state.bodies.contains { ($0.shape.bounds?.1.x ?? 0) > 400 }, "STEP keeps positions"); check((try! String(contentsOf: u, encoding: .utf8)).contains("Two"), "STEP keeps names") }
        } catch { check(false, "\(ext): \(error.localizedDescription)") }
    }
    let m = try! s.triMesh(linear: 0.01, angular: 0.05)
    check(m.isClosed, "display mesh is watertight"); near(m.volume, vol, "mesh volume", 1e-3)
    for (n, d) in [("a.stl", m.stl()), ("a.obj", m.obj()), ("a.ply", m.ply())] {
        let u = tmp.appendingPathComponent(n); try! d.write(to: u); let r = try! TriMesh.read(u)
        check(r.triangleCount == m.triangleCount && r.isClosed, "\(n) round trip"); near(r.volume, m.volume, "\(n) volume", 1e-4)
    }
    try! TriMesh.threeMF([("A & B", m, SIMD3(1, 0, 0))]).write(to: tmp.appendingPathComponent("a.3mf"))
    let z = Process(); z.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); z.arguments = ["-I", "-c", "import zipfile,sys,xml.dom.minidom as x;z=zipfile.ZipFile(sys.argv[1]);assert z.testzip() is None;[x.parseString(z.read(n)) for n in z.namelist()]", tmp.appendingPathComponent("a.3mf").path]
    try! z.run(); z.waitUntilExit(); check(z.terminationStatus == 0, "3MF is a sound zip with sound XML")
    var i = Bench(); i.add("Mesh", .importFile(ImportFeature(file: "a.stl", isMesh: true))); i.ok("mesh to solid"); near(i.volume, vol, "mesh to solid volume", 1e-3)
    check(i.faces { $0.kind == .plane && $0.area > 100 }.count >= 6, "flat sides are whole faces")
    for junk in ["bad.step", "bad.stl", "bad.ply"] { try! Data("garbage".utf8).write(to: tmp.appendingPathComponent(junk)); var b = Bench(); b.add("Bad", .importFile(ImportFeature(file: junk, isMesh: !junk.hasSuffix("step")))); check(!b.r.errors.isEmpty, "\(junk) is refused") }
    // DXF there and back.
    var sk = Sketch(); _ = sk.addRectangle(.zero, Vec2(10, 5)); sk.add(.circle(center: sk.addPoint(Vec2(5, 2)), r: 1)); let ap = [Vec2(20, 0), Vec2(23, 0), Vec2(20, 3)].map { sk.addPoint($0) }; sk.add(.arc(center: ap[0], a: ap[1], b: ap[2]))
    var back = Sketch(); check((try? back.addDXF(sk.dxf())) == 6, "DXF keeps six shapes"); check((try? Regions(back, on: .xy))?.items.count == 2, "DXF outline still closes")
    // Saved designs read back the same.
    let js = try! JSONEncoder().encode(q.d); check((try? JSONDecoder().decode(Design.self, from: js)) == q.d, "design saves and loads")
}

func looking() {
    var (q, _, _) = Bench.plate("30", "20", "10")
    var h = HoleFeature(plane: .face(q.faces { $0.normal.z > 0.9 }[0])); h.spots = [Vec2(10, 10)]; q.add("Hole", .hole(h))
    let s = q.r.state.bodies[0].shape
    let l = try! Shape.drawing([s], view: .xz, tolerance: 0.05)
    check(l.contains { $0.kind == 3 }, "hidden hole shows as hidden lines"); let xs: [Double] = l.flatMap { $0.points }.map { $0.x }; near(xs.max()! - xs.min()!, 30, "front view width", 1e-4)
    let c = try! s.section(Frame(o: Vec3(0, 0, 5)), tolerance: 0.01); check(c.count == 2 && c.allSatisfy { $0.kind == 1 }, "section has an outline and a hole, got \(c.count)")
    let sheet = try! DrawingSheet([s], title: "Plate", unit: .mm, paper: .a4, angle: .third, hidden: true, date: "2026-12-25")
    check(sheet.svg().contains("⌀5"), "drawing labels the hole"); check(sheet.dxf().hasSuffix("EOF\n"), "drawing DXF ends properly")
    if let o = ProcessInfo.processInfo.environment["DATUM_OUT"] { try? sheet.svg().write(toFile: o + "/sheet.svg", atomically: true, encoding: .utf8) }
    let d = Shape.distance(s, .body, 0, try! Shape.sphere(1, tag: "s").transformed(.move(Vec3(40, 10, 5))), .body, 0); near(d?.0, 9, "distance to a ball", 1e-5)
    if let e = q.edges({ $0.kind == .circle && $0.center.z > 9 }).first, case let (b, i)? = Builder.find(e, in: q.r.state), case .circle(let m, let r)? = q.r.state.bodies[b].shape.project(edge: i, on: .xy) { near(r, 2.5, "projected radius"); near(m.x, 10, "projected centre") } else { check(false, "circle projects") }
}

func scanning() {
    // A 10 cm ball with a bump, pictured by a pretend depth camera from all sides with noise.
    let vol = ScanVolume(voxel: 0.002)
    func dist(_ p: SIMD3<Float>) -> Float { let a = (p * p).sum().squareRoot() - 0.05, q = p - SIMD3(0.05, 0, 0), b = (q * q).sum().squareRoot() - 0.015; return min(a, b) }
    var seed: UInt64 = 7; func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return (Float(seed >> 40) / Float(1 << 24) - 0.5) * 0.004 }
    let W = 128, H = 96, f: Float = 110; var spent = 0.0, n = 0
    for lat in [-1.1, -0.5, 0, 0.5, 1.1] as [Float] { for k in 0..<14 {
        let a = Float(k) / 14 * 2 * .pi, eye = SIMD3(cos(a) * cos(lat), sin(a) * cos(lat), sin(lat)) * 0.3, z = -eye / 0.3
        var x = SIMD3<Float>(-z.y, z.x, 0); x /= (x * x).sum().squareRoot(); let y = SIMD3(z.y * x.z - z.z * x.y, z.z * x.x - z.x * x.z, z.x * x.y - z.y * x.x)
        var depth = [Float](repeating: 0, count: W * H)
        for v in 0..<H { for u in 0..<W {
            let r = x * ((Float(u) - 64) / f) + y * ((Float(v) - 48) / f) + z; let len = (r * r).sum().squareRoot(); var t: Float = 0.15
            for _ in 0..<60 { let d = dist(eye + r * t); t += d / len; if d < 1e-5 { break }; if t > 0.6 { break } }
            depth[v * W + u] = t < 0.6 ? t + noise() : 0
        } }
        let t0 = Date(); vol.add(.init(width: W, height: H, depth: depth, color: [SIMD3<UInt8>](repeating: SIMD3(200, 100, 50), count: W * H), fx: f, fy: f, cx: 64, cy: 48, r: (x, y, z), t: eye)); spent += Date().timeIntervalSince(t0); n += 1
    } }
    let m = vol.mesh().keepingLargeParts(0.2)
    let err = m.positions.map { abs(dist($0)) }.sorted()
    print("  \(m.triangleCount) triangles, middle error \(err[err.count / 2] * 1000) mm, 95% under \(err[err.count * 95 / 100] * 1000) mm, \(Int(spent / Double(n) * 1000)) ms per picture")
    check(err[err.count / 2] < 0.0006, "scan error"); check(m.volume > 0, "scan faces outwards"); near(m.volume, 4 / 3 * .pi * pow(0.05, 3) + 7.3e-6, "scan volume", 0.05)
    check(m.colors.allSatisfy { abs(Int($0.x) - 200) < 12 }, "scan keeps colour")
    let whole = m.fillingHoles(); check(whole.isClosed, "filled scan is closed (\(m.holeCount) holes before, \(whole.holeCount) after)")
    let slim = whole.smoothed(3).simplified(to: 2000); check(slim.triangleCount <= 2000 && slim.isClosed, "simplified scan: \(slim.triangleCount), closed \(slim.isClosed)")
    let e2 = slim.positions.map { abs(dist($0)) }.max()!; check(e2 < 0.0025, "simplified scan stays within \(e2 * 1000) mm")
    let half = whole.cropped(above: Frame(o: Vec3(0, 0, 0.01))); check(half.bounds.0.z > 0.0099 && half.holeCount == 1, "cropping leaves one opening, got \(half.holeCount)"); check(half.fillingHoles().isClosed, "opening closes")
    let mm = slim.applying(.scale(1000, about: .zero))
    do { let s = try Shape.from(mm, tag: "scan"); check(s.solidCount == 1, "scan becomes a solid"); near(s.mass()?.volume, mm.volume, "scan solid volume", 1e-3)
        let c = try s.combine(.cut, [Shape.box(Vec3(200, 200, 100), tag: "b")]); check((c.mass()?.volume ?? 0) < mm.volume * 0.6, "scan can be cut like any body: \(c.mass()?.volume ?? 0) of \(mm.volume), \(c.solidCount) solids") } catch { check(false, "scan to solid: \(error.localizedDescription)") }
}

func milling() {
    // A step block: 20 × 20 × 10 with half cut down by 5.
    let s = try! Shape.box(Vec3(20, 20, 10), tag: "a").combine(.cut, [Shape.box(Vec3(10, 30, 5), tag: "b").transformed(.move(Vec3(5, 0, 5)))])
    var u = Milling.Setup(); u.diameter = 4; u.stepDown = 2.5; u.finishStep = 1
    let t0 = Date(), m = try! Milling(s.triMesh(linear: 0.05), u)
    print("  \(m.moves.count) moves, \(Int(m.seconds / 60)) min of cutting, worked out in \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
    // The tool's edge must stay out of the part on every cutting move.
    var worst = 0.0, last = Vec3(0, 0, 5)
    for q in m.moves { let n = max(1, Int((q.p - last).length / 0.2)); for i in 0...n { let p = last + (q.p - last) * Double(i) / Double(n)
        for (lo, hi, top) in [(Vec2(-10, -10), Vec2(0, 10), 0.0), (Vec2(0, -10), Vec2(10, 10), -5.0)] { let c = pointwiseMin(pointwiseMax(Vec2(p.x, p.y), lo), hi), gap = (c - Vec2(p.x, p.y)).length; if gap < 2 { worst = max(worst, min(2 - gap, top - p.z)) } } }; last = q.p }
    check(worst < 0.2, "tool cuts at most \(worst) mm into the part"); check(m.moves.filter(\.rapid).allSatisfy { $0.p.z >= u.safe - 1e-9 }, "quick moves stay high")
    check(m.moves.contains { abs($0.p.z + 10) < 1e-6 }, "reaches the bottom"); let g = m.gcode(name: "x"); check(g.contains("M3 S12000") && g.hasSuffix("M30\n"), "G-code has a start and an end")
}

func stress() {
    // A 100 × 10 × 10 steel bar held at one end, 100 N at the other: theory says 0.2 mm and 60 MPa.
    let s = try! Shape.box(Vec3(100, 10, 10), tag: "a"), m = try! s.triMesh(linear: 0.1)
    func face(_ x: Double) -> [Vec3] { let a = Vec3(x, -5, 0), b = Vec3(x, 5, 0), c = Vec3(x, 5, 10), d = Vec3(x, -5, 10); return [a, b, c, a, c, d] }
    let t0 = Date()
    do { let r = try StressStudy(m, held: face(-50), pushed: face(50), force: Vec3(0, 0, -100), material: .named("Steel"), resolution: 60)
        print("  \(r.count) cubes in \(Int(Date().timeIntervalSince(t0) * 1000)) ms: \(r.maxShift) mm, \(r.stress(at: Vec3(-25, 0, 10))) MPa")
        check(r.converged, "study settles"); near(r.maxShift, 100 * 1e6 / (3 * 200000 * 833.33) + 0.0006, "bending", 0.04); near(r.stress(at: Vec3(-25, 0, 9.99)), 45 * (1 - 1 / 6.0), "stress a quarter along", 0.1)
    } catch { check(false, "study: \(error.localizedDescription)") }
}

func example() {
    func volume(_ w: Double, _ d: Double, _ h: Double) -> Double {
        let k = 1 - Double.pi / 4
        return w * (d * 6 + (h - 6) * 6) - 4 * Double.pi * 2.75 * 2.75 * 6 + 36 * k * w - 4 * 64 * k * 6
    }
    var q = Bench(); q.d = Example.bracket("Example"); q.r = q.b.rebuild(q.d)
    q.ok("bracket"); check(q.d.features.count == 8, "all steps are there"); check(q.r.state.bodies.count == 1, "one body")
    near(q.volume, volume(60, 40, 50), "bracket volume", 1e-5)
    for (n, v) in [("width", "90"), ("depth", "55"), ("height", "80")] { q.d.parameters[q.d.parameters.firstIndex { $0.name == n }!].expr = v; q.r = q.b.rebuild(q.d); q.ok("bracket with \(n) \(v)") }
    near(q.volume, volume(90, 55, 80), "changed bracket volume", 1e-5)
    let back = try? JSONDecoder().decode(Design.self, from: JSONEncoder().encode(q.d))
    check(back.map { Builder().rebuild($0).errors.isEmpty } ?? false, "a saved bracket opens again")
}

/// Holding Axis or Angle while drawing.
func locks() {
    let a = DirectionLock.axis, g = DirectionLock.angle
    check(a.apply(Vec2(10, 3)) == .init(dir: Vec2(1, 0), degrees: 0, length: 10), "nearly level becomes level")
    check(a.apply(Vec2(-2, -9)) == .init(dir: Vec2(0, -1), degrees: -90, length: 9), "nearly upright goes straight down")
    check(a.apply(Vec2(-7, -0.1))?.degrees == 180, "left is 180, not -180")
    check(a.apply(Vec2(5, 1), base: Vec2(1, 1))?.dir == Vec2(1, 0), "the axis lock ignores the line it starts on")
    let r = g.apply(Vec2(10, 9))!; near(r.degrees, 45, "45°"); near(r.dir.x, r.dir.y, "45° direction"); near(r.length, 19 / 2.0.squareRoot(), "length along 45°")
    near(g.apply(.polar(0.5, 3))?.degrees, 30, "28.6° goes to 30°")
    for i in -11...12 { let t = Double(i) * 15, q = g.apply(.polar((t + 6) * .pi / 180, 8)); near(q?.degrees, t, "step \(t)"); near(q?.dir.length, 1, "unit direction") }
    let b = Vec2.polar(0.3), p = g.apply(.polar(0.3 + 1.5, 4), base: b)!; near(p.degrees, 90, "square to a slanted line"); near(dot(p.dir, b), 0, "really square", 1e-12)
    check(g.apply(.zero) == nil, "no movement has no direction")
    check(DirectionLock.square(Vec2(3, -8)) == Vec2(8, -8), "square keeps its quarter")
    // The constraints a locked drawing leaves behind hold when sizes change.
    let env = Evaluator(); var s = Sketch()
    let q = s.addPoint(b * 20), l = s.add(.line(0, q)), e = s.addPoint(b * 20 + p.dir * 10), n = s.add(.line(q, e))
    s.constrain(.perpendicular, curves: [l, n]); s.constrain(.distance, curves: [n], "35"); var o = SketchSolver.solve(&s, env)
    check(o.solved && o.redundant == 0, "perpendicular solves"); near(dot(s.pos(q), s.pos(e) - s.pos(q)), 0, "still square", 1e-5)
    var k = Sketch(); let w = k.addRectangle(Vec2(1, 1), Vec2(9, 9)); k.constrain(.equal, curves: [w[0], w[1]]); k.constrain(.distance, curves: [w[0]], "25"); o = SketchSolver.solve(&k, env)
    check(o.solved && o.redundant == 0, "square solves"); near(k.measure(SketchConstraint(id: 0, kind: .distance, curves: [w[1]])), 25, "square stays square")
}

/// Outer sizes as they are shown, copied and put in file names.
func sizes() {
    var q = Bench(); q.d = Example.bracket("Example"); q.r = q.b.rebuild(q.d)
    let s = q.r.state.bodies[0].shape, b = s.bounds!, e = Extent(lo: b.0, hi: b.1)
    check(e.both(.mm) == "60 × 40 × 50 mm (2.36 × 1.57 × 1.97 in)", "bracket size: \(e.both(.mm))")
    check(e.both(.ft) == "2.36 × 1.57 × 1.97 in (60 × 40 × 50 mm)", "inches first: \(e.both(.ft))")
    check(e.note("Bracket", .cm) == "Bracket: 60 × 40 × 50 mm (2.36 × 1.57 × 1.97 in), width × depth × height", "size note")
    check(e.tag(.mm) == "60x40x50mm" && e.tag(.inch) == "2.36x1.57x1.97in", "size in file names")
    let m = Extent(try! s.triMesh(linear: 0.01))!
    check((m.size - e.size).length < 0.05, "the exported mesh has the size shown")
    let round = try! Shape.cylinder(10, 10, 5, tag: "c"), r = round.bounds!, c = Extent(lo: r.0, hi: r.1)
    check(c.text(inches: false) == "20 × 20 × 5 mm", "round parts have a tight size: \(c.text(inches: false))")
    check(Extent.around([e, Extent(lo: Vec3(100, 0, 0), hi: Vec3(130, 1, 1))])?.text(inches: false) == "160 × 40 × 50 mm", "two bodies together")
    check(Extent.around([]) == nil && Extent(TriMesh()) == nil, "nothing has no size")
    check([0, 0.04, 9.999, 100, 1234.56].map { Extent.number($0, inches: false) } == ["0", "0.04", "10", "100", "1234.6"], "millimetre rounding")
    check([25.4, 12.7, 1].map { Extent.number($0, inches: true) } == ["1", "0.5", "0.039"], "inch rounding")
    check((try? JSONDecoder().decode(Extent.self, from: JSONEncoder().encode(e))) == e, "size saves and loads")
}

/// A ball on a tilted table: the table is found, removed, and the ball stands upright.
func table() {
    let ball = try! Shape.box(Vec3(40, 30, 50), tag: "b").triMesh(linear: 0.5), size: Float = 100
    var m = ball; var t = TriMesh()
    let n = 20
    for j in 0...n { for i in 0...n { t.positions.append(SIMD3(Float(i) / Float(n) * 2 * size - size, Float(j) / Float(n) * 2 * size - size, Float((i * 7 + j * 3) % 5) * 0.1)) } }
    for j in 0..<n { for i in 0..<n { let a = UInt32(j * (n + 1) + i), b = a + 1, c = a + UInt32(n + 1); t.triangles += [a, b, c, b, c + 1, c] } }
    m.append(t)
    let turned = m.applying(.rotate(0.4, about: .zero, Vec3(1, 0.5, 0)))
    guard let p = turned.mainPlane(tolerance: 1) else { check(false, "table found"); return }
    let up = Vec3(0, 0, 1), true_ = Transform.rotate(0.4, about: .zero, Vec3(1, 0.5, 0)).apply(up)
    check(dot(p.frame.z, true_) > 0.9995, "table direction \(dot(p.frame.z, true_))")
    check(p.share > 0.5, "table share \(p.share)")
}

let all: [(String, () -> Void)] = [("example", example), ("sizes", sizes), ("locks", locks), ("table", table), ("expressions", expressions), ("sketches", sketches), ("edits", sketchEdits), ("solids", solids), ("making", making), ("editing", editing), ("threads", threads), ("files", files), ("looking", looking), ("scanning", scanning), ("milling", milling), ("stress", stress)]
let want = CommandLine.arguments.dropFirst()
for (n, f) in all where want.isEmpty || want.contains(n) { let t = Date(); f(); print("\(n): \(Int(Date().timeIntervalSince(t) * 1000)) ms") }
try? FileManager.default.removeItem(at: tmp)
print(bad == 0 ? "✓ \(good) checks" : "✗ \(bad) of \(good + bad) checks failed")
exit(bad == 0 ? 0 : 1)
