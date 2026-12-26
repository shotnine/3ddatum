import CoreText
import DatumCore
import SwiftUI

/// The sketch being edited. Changes are local until Done, then go to the timeline.
@MainActor final class SketchModel: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case select, line, rectangle, centerRectangle, circle, arc, polygon, slot, ellipse, spline, point, text, trim, extend, fillet, offset, mirror, project
        var id: String { rawValue }
        var title: String { switch self { case .centerRectangle: "Center Rectangle"; case .project: "Project"; default: rawValue.capitalized } }
        var icon: String {
            switch self {
            case .select: "cursorarrow"; case .line: "line.diagonal"; case .rectangle: "rectangle"; case .centerRectangle: "rectangle.center.inset.filled"; case .circle: "circle"; case .arc: "circle.bottomhalf.filled"
            case .polygon: "hexagon"; case .slot: "capsule"; case .ellipse: "oval"; case .spline: "scribble.variable"; case .point: "smallcircle.filled.circle"; case .text: "textformat"
            case .trim: "scissors"; case .extend: "arrow.right.to.line"; case .fillet: "rectangle.roundedtop"; case .offset: "square.on.square.dashed"; case .mirror: "arrow.left.and.right.righttriangle.left.righttriangle.right"; case .project: "square.3.layers.3d.down.right"
            }
        }
        var hint: String {
            switch self {
            case .select: "Tap lines or points to select them. Drag points to move them, or empty space to turn the view."
            case .line: "Drag to draw. Hold Axis or Angle to keep it straight."
            case .rectangle: "Drag from corner to corner."
            case .centerRectangle: "Drag from the center to a corner."
            case .circle: "Drag from the center outwards."
            case .arc: "Tap the start, the end, then a point on the arc."
            case .polygon: "Drag from the center to a corner."
            case .slot: "Drag from one end's center to the other's."
            case .ellipse: "Drag from the center along the long side."
            case .spline: "Tap points. Tap the first point or Finish Spline to end."
            case .point: "Tap to place points. Holes can use them."
            case .text: "Tap where the text starts."
            case .trim: "Tap the pieces to cut away."
            case .extend: "Tap near the end of a line to stretch it to the next curve."
            case .fillet: "Tap a corner where two lines meet."
            case .offset: "Tap a line or circle to copy it at a distance."
            case .mirror: "Select the shapes first, then tap the mirror line."
            case .project: "Tap edges of the model to use them in this sketch."
            }
        }
    }
    enum Snap: Equatable { case none, point(Int), onCurve(Int), mid(Int), grid }
    enum Prompt: Identifiable {
        case dimension(SketchConstraint, isNew: Bool), fillet(Int), offset(Int), text(Vec2, Int?)
        var id: String { switch self { case .dimension(let c, _): "d\(c.id)"; case .fillet(let i): "f\(i)"; case .offset(let i): "o\(i)"; case .text(let p, let i): "t\(p)\(i ?? 0)" } }
    }

    let w: Workspace
    let id: UUID
    let frame: Frame
    @Published private(set) var s: Sketch
    @Published private(set) var report = SketchSolver.Report()
    @Published var tool = Tool.line { didSet { taps = []; pending = nil; if tool != .mirror { if tool != .select { points = []; curves = [] } } } }
    @Published var points: Set<Int> = []
    @Published var curves: Set<Int> = []
    @Published var texts: Set<Int> = []
    @Published var prompt: Prompt?
    @Published var note: String?
    @Published var construction = false
    @Published var snapToGrid = true
    @Published var sides = 6
    /// Shape following the finger, and what its end sticks to.
    @Published var ghost: [[Vec2]] = []
    @Published var snap: (Vec2, Snap)?
    @Published var taps: [Int] = []
    /// Looking straight at the paper, or drawing on it in the 3D view.
    @Published var flat = UserDefaults.standard.bool(forKey: "flatSketch") { didSet { UserDefaults.standard.set(flat, forKey: "flatSketch"); w.camera.stop(); w.camera.locked = flat ? frame : nil; if !flat { faceUp() } } }
    @Published private(set) var lock: DirectionLock?
    @Published private(set) var latched: DirectionLock?
    /// Shift or Option on a keyboard.
    @Published private(set) var keyLock: DirectionLock?
    /// The direction in force: where it starts, where it goes, and the line its angle counts from.
    struct Locked { var from: Vec2, result: DirectionLock.Result, kind: DirectionLock, base: Int? }
    @Published private(set) var locked: Locked?
    private var pressed: [DirectionLock] = [], pressedAt = Date.distantPast, wasLatched = false, lockUsed = false, squared = false
    private var grace: (kind: DirectionLock, until: Date)?, finger: Vec2?
    private var pending: Vec2?
    private var past: [Sketch] = [], future: [Sketch] = []
    private var start: (Vec2, Snap)?, dragPoint: Int?, beforeDrag: Sketch?
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    var env: Evaluator { w.env }

    init?(_ w: Workspace, _ id: UUID) {
        guard case .sketch(let k)? = w.design.feature(id)?.kind, let f = try? Builder.frame(k.plane, w.state) else { return nil }
        self.w = w; self.id = id; frame = f; s = k.sketch
        if let q = w.state.sketches[id]?.sketch, q.nextID == k.sketch.nextID { s = q }
        s.noteUse()
        report = SketchSolver.solve(&s, w.env)
        if !s.curves.isEmpty { tool = .select }
    }

    // MARK: Changes

    /// Applies a change, solves, and undoes it all if the result can't be met.
    @discardableResult func change(_ f: (inout Sketch) throws -> Void, strict: Bool = false) -> Bool {
        var q = s
        do { try f(&q) } catch { note = error.localizedDescription; return false }
        q.noteUse()
        let r = SketchSolver.solve(&q, env)
        if strict && (!r.solved && report.solved) { note = "That contradicts what is already set."; return false }
        past.append(s); if past.count > 200 { past.removeFirst() }; future = []
        s = q; report = r
        prune()
        return true
    }
    private func prune() {
        points.formIntersection(s.points.map(\.id)); curves.formIntersection(s.curves.map(\.id)); texts.formIntersection(s.texts.map(\.id))
    }
    func undo() { guard let q = past.popLast() else { return }; future.append(s); s = q; report = SketchSolver.solve(&s, env); prune(); taps = [] }
    func redo() { guard let q = future.popLast() else { return }; past.append(s); s = q; report = SketchSolver.solve(&s, env); prune() }

    // MARK: Locking directions

    func press(_ k: DirectionLock) {
        pressed.removeAll { $0 == k }; pressed.append(k)
        pressedAt = Date(); wasLatched = latched == k; lockUsed = false; grace = nil
        lock = k; refresh()
    }
    func release(_ k: DirectionLock) {
        pressed.removeAll { $0 == k }
        let tap = Date().timeIntervalSince(pressedAt) < 0.3 && !lockUsed
        latched = tap && !wasLatched ? k : nil
        lock = pressed.last ?? latched
        // Both hands rarely let go at the same moment: the line stays locked a little longer.
        if lock == nil, start != nil { grace = (k, Date().addingTimeInterval(0.3)) } else { refresh() }
    }
    func keys(_ f: UIKeyModifierFlags) { let k: DirectionLock? = f.contains(.shift) ? .axis : f.contains(.alternate) ? .angle : nil; if k != keyLock {
        // Letting go of the key just before the mouse button still counts.
        if k == nil, start != nil, let o = keyLock { grace = (o, Date().addingTimeInterval(0.3)) }
        keyLock = k
    } }
    /// Shows where a click would land.
    func hover(_ p: Vec2?) {
        guard start == nil else { return }
        guard let p, !edgeOn, ![.select, .text, .trim, .extend, .offset, .mirror, .project].contains(tool) else { if snap != nil, taps.isEmpty { snap = nil }; return }
        snap = find(p)
    }
    private func refresh() { if let p = finger, start != nil { moved(p) } }
    private var activeLock: DirectionLock? { lock ?? keyLock ?? grace.flatMap { $0.until > Date() ? $0.kind : nil } }
    /// The line that angles count from: one that ends or passes where the new one starts.
    private func baseLine(_ q: Snap) -> Int? {
        switch q {
        case .point(let i): s.curves.last { $0.isLine && $0.points.contains(i) }?.id
        case .onCurve(let c), .mid(let c): s.curve(c)?.isLine == true ? c : nil
        default: nil
        }
    }
    /// The end of a shape drawn from `a` with the finger at `p`, kept on the locked direction.
    private func lockedEnd(_ a: (Vec2, Snap), _ p: Vec2, _ k: DirectionLock) -> (Vec2, Snap)? {
        let line = k == .angle ? baseLine(a.1) : nil
        var base = Vec2(1, 0)
        // Count from the direction that line runs into the start, so 0° carries straight on.
        if let c = line.flatMap(s.curve) { let l = s.polyline(c); base = (l[0] - a.0).length < 1e-9 ? l[0] - l[1] : l[1] - l[0] }
        guard let r = k.apply(p - a.0, base: base) else { return nil }
        if locked?.result.dir != r.dir { UISelectionFeedbackGenerator().selectionChanged() }
        locked = Locked(from: a.0, result: r, kind: k, base: line); lockUsed = true
        let near = find(p)
        switch near.1 {
        case .point, .mid: let d = near.0 - a.0; if abs(DatumCore.cross(d, r.dir)) < 1e-6, DatumCore.dot(d, r.dir) > 0 { return near }
        default: break
        }
        var length = r.length, best = reach * 0.6, level = false
        // Stop level with another point, such as the opposite corner.
        if k == .axis { for q in s.points where (q.p - a.0).length > 1e-9 { let t = DatumCore.dot(q.p - a.0, r.dir), d = gap(r.dir * (t - r.length)); if t > 1e-9, d < best { best = d; length = t; level = true } } }
        if !level, snapToGrid { let g = gridStep; length = (length / g).rounded() * g }
        return (a.0 + r.dir * length, .none)
    }

    // MARK: Screen and paper

    /// How long a step on the paper looks, in mm at the middle of the view. Same as its length when seen flat.
    func gap(_ d: Vec2) -> Double { seen(d).length }
    private func seen(_ d: Vec2) -> Vec2 { let a = w.camera.axes, q: Vec3 = frame.x * d.x + frame.y * d.y; return Vec2(DatumCore.dot(q, a.right), DatumCore.dot(q, a.up)) }
    /// Seen nearly edge-on, a small touch would land far away on the paper.
    var edgeOn: Bool { abs(DatumCore.dot(w.camera.axes.back, frame.z)) < 0.15 }
    var turning: Bool { tool == .select && dragPoint == nil && !flat }
    /// Turns the view only if the paper can't be drawn on well from here.
    func faceUp(_ box: (Vec3, Vec3)? = nil) {
        let b = w.camera.axes.back, k = DatumCore.dot(b, frame.z)
        guard abs(k) < 0.35 else { if let q = box { w.camera.fit(q.0, q.1) }; return }
        let v: Vec3 = (b + frame.z * (k < 0 ? -0.8 : 0.8)).unit
        w.camera.look(yaw: atan2(v.y, v.x), pitch: asin(max(-1, min(1, v.z))), fit: box)
    }

    func paper(_ p: CGPoint) -> Vec2 { let (o, d) = w.camera.ray(p); return frame.hit(o, d).map(frame.to2D) ?? .zero }
    func screen(_ p: Vec2) -> CGPoint { w.camera.project(frame.to3D(p))?.0 ?? .zero }
    var reach: Double { 16 * w.camera.scale }
    var gridStep: Double {
        let raw = w.camera.scale * 14 / (w.design.unit == .inch || w.design.unit == .ft ? 25.4 : 1), e = pow(10, floor(log10(raw)))
        let n = [1, 2, 5, 10].first { $0 * e >= raw } ?? 10
        return n * e * (w.design.unit == .inch || w.design.unit == .ft ? 25.4 : 1)
    }
    func find(_ p: Vec2, not: Set<Int> = []) -> (Vec2, Snap) {
        var best = reach, out: (Vec2, Snap) = (p, .none)
        for q in s.points where !not.contains(q.id) { let d = gap(q.p - p); if d < best { best = d; out = (q.p, .point(q.id)) } }
        if out.1 != .none { return out }
        for c in s.curves where c.isLine { let l = s.polyline(c), m = (l[0] + l[1]) / 2, d = gap(m - p); if d < best * 0.8 { best = d; out = (m, .mid(c.id)) } }
        if out.1 != .none { return out }
        if let (c, q, d) = curve(at: p), d < reach * 0.8 { return (q, .onCurve(c)) }
        if snapToGrid { let g = gridStep; return (Vec2((p.x / g).rounded() * g, (p.y / g).rounded() * g), .grid) }
        return out
    }
    func curve(at p: Vec2) -> (Int, Vec2, Double)? {
        var best: (Int, Vec2, Double)?
        for c in s.curves {
            let l = s.polyline(c)
            for i in 1..<max(1, l.count) {
                let u = l[i] - l[i - 1], z = seen(u), t = max(0, min(1, DatumCore.dot(seen(p - l[i - 1]), z) / max(DatumCore.dot(z, z), 1e-18))), q = l[i - 1] + u * t, d = gap(q - p)
                if d < best?.2 ?? .infinity { best = (c.id, q, d) }
            }
        }
        // On a round curve, stick to the curve itself, not to the drawn polyline.
        if let b = best, let c = s.curve(b.0), c.isRound, let m = s.center(c) { return (b.0, m + (b.1 - m).unit * s.radius(c), b.2) }
        return best
    }
    /// Turns a snapped position into a point of the sketch.
    private func point(_ q: (Vec2, Snap), _ k: inout Sketch) -> Int {
        if case .point(let i) = q.1 { return i }
        let i = k.addPoint(q.0)
        switch q.1 { case .onCurve(let c): k.constrain(.pointOn, points: [i], curves: [c]); case .mid(let c): k.constrain(.midpoint, points: [i], curves: [c]); default: break }
        return i
    }

    // MARK: Touches

    func began(_ p: Vec2) {
        note = nil; locked = nil; squared = false; grace = nil; finger = p
        if edgeOn, tool != .select { note = "The sketch is seen from the side. Turn the view, or tap Flat."; start = nil; return }
        if tool == .select {
            var best = reach, hit: Int?
            for q in s.points where q.id != 0 && !edgeOn { let d = gap(q.p - p); if d < best { best = d; hit = q.id } }
            dragPoint = hit; beforeDrag = s; start = (p, .none)
            return
        }
        start = find(p); snap = start
    }
    func moved(_ p: Vec2) {
        finger = p; locked = nil; squared = false
        if tool == .select {
            guard let i = dragPoint else { return }
            var q = beforeDrag ?? s, p = p
            if let k = activeLock { let o = q.pos(i); if let r = k.apply(p - o) { p = o + r.dir * r.length; locked = Locked(from: o, result: r, kind: k, base: nil); lockUsed = true } }
            _ = SketchSolver.solve(&q, env, drag: (i, p), analyse: false)
            s = q
            return
        }
        guard let a = start else { return }
        var b = find(p)
        if let k = activeLock {
            switch tool {
            case .line, .polygon, .slot, .ellipse: if let q = lockedEnd(a, p, k) { b = q }
            case .rectangle, .centerRectangle: b = (a.0 + DirectionLock.square(b.0 - a.0), .none); lockUsed = true; squared = true
            default: break
            }
        }
        switch tool {
        case .line where locked != nil: ghost = [[a.0, b.0]]
        case .line:
            // Nearly level or upright lines become exactly so.
            if case .point = b.1 {} else { let d = b.0 - a.0; if abs(d.y) < abs(d.x) * 0.06 { b.0.y = a.0.y } else if abs(d.x) < abs(d.y) * 0.06 { b.0.x = a.0.x } }
            ghost = [[a.0, b.0]]
        case .rectangle: ghost = [[a.0, Vec2(b.0.x, a.0.y), b.0, Vec2(a.0.x, b.0.y), a.0]]
        case .centerRectangle: let d = b.0 - a.0, m = Vec2(d.x, -d.y); ghost = [[a.0 - d, a.0 + m, a.0 + d, a.0 - m, a.0 - d]]
        case .circle: let r = (b.0 - a.0).length; ghost = [(0...64).map { a.0 + .polar(Double($0) / 32 * .pi, r) }]
        case .polygon: let d = b.0 - a.0; ghost = [(0...sides).map { a.0 + .polar(d.angle + 2 * .pi * Double($0) / Double(sides), d.length) }]
        case .slot, .ellipse:
            let d = b.0 - a.0, n = d.unit.left * d.length * (tool == .slot ? 0.25 : 0.5)
            ghost = tool == .slot ? [[a.0 + n, b.0 + n], [b.0 - n, a.0 - n], [a.0, b.0]] : [(0...64).map { let t = Double($0) / 32 * .pi; return a.0 + d * cos(t) + n * sin(t) }]
        default: ghost = []
        }
        snap = b
    }
    func ended(_ p: Vec2, moved far: Bool) {
        defer { ghost = []; keyLock = nil; start = nil; finger = nil; locked = nil; grace = nil; if tool != .arc && tool != .spline { snap = nil } }
        if tool == .select {
            if far, dragPoint != nil, let b = beforeDrag, b != s {
                past.append(b); future = []
                // Dropping one free point on another joins them.
                if let i = dragPoint, case .point(let j) = find(s.pos(i), not: [i]).1, gap(s.pos(i) - s.pos(j)) < reach * 0.6 {
                    var q = s; q.merge(i, into: j); let r = SketchSolver.solve(&q, env)
                    if r.solved || !report.solved { s = q }
                }
                s.noteUse(); report = SketchSolver.solve(&s, env); prune()
            } else if !far { if let b = beforeDrag { s = b }; select(p) }
            dragPoint = nil; beforeDrag = nil
            return
        }
        guard let a = start else { return }
        if far, [.line, .rectangle, .centerRectangle, .circle, .polygon, .slot, .ellipse].contains(tool) {
            let b = snap ?? find(p)
            guard (b.0 - a.0).length > 2 * w.camera.scale else { return }
            draw(a, b)
        } else { tap(p) }
    }
    func cancelled() { if let b = beforeDrag { s = b }; dragPoint = nil; beforeDrag = nil; start = nil; finger = nil; locked = nil; grace = nil; ghost = []; snap = nil }

    private func draw(_ a: (Vec2, Snap), _ b: (Vec2, Snap)) {
        let held = locked, square = squared
        change { k in
            let cons = construction
            switch tool {
            case .line:
                let i = point(a, &k), j = point(b, &k)
                guard i != j else { throw Failure("The line has no length") }
                let l = k.add(.line(i, j), construction: cons), d = b.0 - a.0
                let free = { (q: Snap) in if case .grid = q { true } else { q == .none } }
                if free(b.1) || free(a.1) { if abs(d.y) < 1e-9 { k.constrain(.horizontal, curves: [l]) } else if abs(d.x) < 1e-9 { k.constrain(.vertical, curves: [l]) }
                    // A locked quarter turn from a slanted line keeps following that line.
                    else if let h = held, let c = h.base { if abs(h.result.degrees) == 90 { k.constrain(.perpendicular, curves: [c, l]) } else if h.result.degrees == 0 || h.result.degrees == 180 { k.constrain(.parallel, curves: [c, l]) } }
                }
            case .rectangle:
                guard abs(a.0.x - b.0.x) > 1e-6, abs(a.0.y - b.0.y) > 1e-6 else { throw Failure("The rectangle has no area") }
                let l = k.addRectangle(a.0, b.0, construction: cons)
                if square { k.constrain(.equal, curves: [l[0], l[1]]) }
                attach(k.curve(l[0])!.points[0], a.1, &k); attach(k.curve(l[2])!.points[0], b.1, &k)
            case .centerRectangle:
                let d = b.0 - a.0, m = point(a, &k)
                guard abs(d.x) > 1e-6, abs(d.y) > 1e-6 else { throw Failure("The rectangle has no area") }
                let l = k.addRectangle(a.0 - d, b.0, construction: cons), p = k.curve(l[0])!.points[0], q = k.curve(l[2])!.points[0]
                if square { k.constrain(.equal, curves: [l[0], l[1]]) }
                let g = k.add(.line(p, q), construction: true); k.constrain(.midpoint, points: [m], curves: [g]); attach(q, b.1, &k)
            case .circle:
                let c = k.add(.circle(center: point(a, &k), r: (b.0 - a.0).length), construction: cons)
                if case .point(let i) = b.1 { k.constrain(.pointOn, points: [i], curves: [c]) }
            case .polygon: k.addPolygon(center: point(a, &k), tip: b.0, sides: sides)
            case .slot: k.addSlot(point(a, &k), point(b, &k), r: (b.0 - a.0).length * 0.25)
            case .ellipse: k.add(.ellipse(center: point(a, &k), tip: point(b, &k), r: (b.0 - a.0).length * 0.5), construction: cons)
            default: break
            }
        }
    }
    private func attach(_ p: Int, _ q: Snap, _ k: inout Sketch) {
        switch q { case .point(let i): k.merge(p, into: i); case .onCurve(let c): k.constrain(.pointOn, points: [p], curves: [c]); case .mid(let c): k.constrain(.midpoint, points: [p], curves: [c]); default: break }
    }

    private func tap(_ p: Vec2) {
        let q = find(p)
        switch tool {
        case .point: change { k in if case .point = q.1 { throw Failure("There is already a point here") }; _ = point(q, &k) }
        case .arc:
            if taps.count < 2 { var i = 0; if change({ i = point(q, &$0) }) { taps.append(i) } }
            else { let t = taps; if change({ guard $0.addArc(t[0], t[1], through: p) != nil else { throw Failure("The three points are in a line") }; if construction { $0.curves[$0.curves.count - 1].construction = true } }) { taps = [] } }
        case .spline:
            if case .point(let i) = q.1, i == taps.first, taps.count > 2 { finishSpline(closed: true); return }
            if case .point(let i) = q.1, i == taps.last { return }
            var i = 0; if change({ i = point(q, &$0) }) { taps.append(i) }
        case .trim: if let c = curve(at: p), c.2 < reach * 1.5 { change { try $0.trim(c.0, at: p) } }
        case .extend: if let c = curve(at: p), c.2 < reach * 1.5 { change { try $0.extend(c.0, near: p) } }
        case .fillet: if case .point(let i) = q.1 { prompt = .fillet(i) } else { note = "Tap a corner where two lines meet." }
        case .offset: if let c = curve(at: p), c.2 < reach * 1.5 { prompt = .offset(c.0) }
        case .mirror:
            guard let c = curve(at: p), c.2 < reach * 1.5 else { return }
            if curves.subtracting([c.0]).isEmpty { curves.insert(c.0); note = "Now select the rest in Select, or tap the mirror line." ; return }
            let ids = curves.sorted()
            if change({ try $0.mirror(ids, across: c.0) }) { curves = []; tool = .select }
        case .text: prompt = .text(q.0, s.texts.first { texts.contains($0.id) }?.id)
        case .project: project(p)
        case .line, .rectangle, .centerRectangle, .circle, .polygon, .slot, .ellipse: note = "Drag to draw this shape."
        case .select: break
        }
    }
    func finishSpline(closed: Bool) {
        let t = taps
        guard t.count > 1 else { taps = []; return }
        change { $0.add(.spline(t, closed: closed), construction: construction) }
        taps = []
    }
    private func project(_ p: Vec2) {
        guard let q = Finger.pick(w, at: screen(p), want: .edges), case .edge(let e) = q.item, let r = w.ref(q), let b = w.state.body(q.body), let g = b.project(edge: e, on: frame) else { note = "Tap an edge of the model."; return }
        change { k in
            func at(_ v: Vec2) -> Int { k.points.first { ($0.p - v).length < 1e-6 && $0.id != 0 }?.id ?? k.addPoint(v) }
            switch g {
            case .line(let a, let b): k.add(.line(at(a), at(b)), construction: construction, source: r)
            case .circle(let c, let d): k.add(.circle(center: k.addPoint(c), r: d), construction: construction, source: r)
            case .arc(let c, let d, let x, let y): k.add(.arc(center: k.addPoint(c), a: at(c + .polar(x, d)), b: at(c + .polar(y, d))), construction: construction, source: r)
            case .spline(let l, let closed): k.add(.spline(l.map { k.addPoint($0) }, closed: closed), construction: construction, source: r)
            }
        }
    }

    // MARK: Keys

    var keys: [Shortcut] {
        func pick(_ t: Tool, _ k: KeyEquivalent, _ m: EventModifiers = []) -> Shortcut { Shortcut(t.title, k, m) { self.tool = t } }
        return [
            Shortcut("Undo", "z", .command) { self.undo() }, Shortcut("Redo", "z", [.command, .shift]) { self.redo() },
            Shortcut("Select or Cancel", .escape) { self.cancelled(); self.tool = .select; self.points = []; self.curves = []; self.texts = [] },
            Shortcut("Finish Spline", .return) { if self.tool == .spline { self.finishSpline(closed: false) } },
            Shortcut("Delete", .delete) { if !self.points.isEmpty || !self.curves.isEmpty || !self.texts.isEmpty { self.deleteSelection() } },
            Shortcut("Dimension", "d") { if let k = self.choices.first(where: \.isDimension) { self.apply(k) } else { self.note = "Select a line, a circle or two points first." } },
            pick(.line, "l"), pick(.rectangle, "r"), pick(.centerRectangle, "r", .shift), pick(.circle, "c"), pick(.arc, "a"), pick(.spline, "s"), pick(.trim, "t"), pick(.extend, "e"), pick(.fillet, "f"), pick(.offset, "o"), pick(.mirror, "m"), pick(.project, "p"),
            Shortcut("Construction Lines", "x") { if self.curves.isEmpty { self.construction.toggle() } else { self.toggleConstruction() } },
            Shortcut("Snap to Grid", "g") { self.snapToGrid.toggle() }, Shortcut("Flat or 3D View", "5", .command) { self.flat.toggle() },
        ]
    }

    // MARK: Selecting and constraining

    private func select(_ p: Vec2) {
        // Dimension labels first, then points, curves and text.
        for k in s.constraints where k.kind.isDimension { if let l = label(k), (screen(l.at).x - screen(p).x).magnitude < 26, (screen(l.at).y - screen(p).y).magnitude < 14 { prompt = .dimension(k, isNew: false); return } }
        var best = reach, hit: Int?
        for q in s.points { let d = gap(q.p - p); if d < best { best = d; hit = q.id } }
        if let h = hit { points.formSymmetricDifference([h]); return }
        if let c = curve(at: p), c.2 < reach { curves.formSymmetricDifference([c.0]); return }
        for t in s.texts { let b = t.outline.flatMap { $0 }.map(t.placed); if let x0 = b.map(\.x).min(), let x1 = b.map(\.x).max(), let y0 = b.map(\.y).min(), let y1 = b.map(\.y).max(), p.x > x0, p.x < x1, p.y > y0, p.y < y1 { texts.formSymmetricDifference([t.id]); return } }
        points = []; curves = []; texts = []
    }
    var choices: [SketchConstraint.Kind] { s.choices(points: points.sorted(), curves: curves.sorted()) }

    func apply(_ kind: SketchConstraint.Kind) {
        let p = points.sorted(), c = curves.sorted()
        if kind.isDimension {
            var k = SketchConstraint(id: s.nextID, kind: kind, points: p, curves: c)
            if kind == .distance, c.count == 2, p.isEmpty {
                let a = s.polyline(s.curve(c[0])!), b = s.polyline(s.curve(c[1])!)
                guard abs(DatumCore.cross((a[1] - a[0]).unit, (b[1] - b[0]).unit)) < 0.02 else { note = "Only parallel lines have a distance. Use Angle instead."; return }
            }
            k.expr = number(s.measure(k), kind); prompt = .dimension(k, isNew: true)
            return
        }
        let ok = change({ k in
            switch kind {
            case .horizontal, .vertical: if c.isEmpty { k.constrain(kind, points: p) } else { for l in c { k.constrain(kind, curves: [l]) } }
            case .parallel, .equal, .concentric, .collinear: for l in c.dropFirst() { k.constrain(kind, curves: [c[0], l]) }
            default: k.constrain(kind, points: p, curves: c)
            }
        }, strict: true)
        if ok { points = []; curves = [] }
    }
    func number(_ v: Double, _ k: SketchConstraint.Kind) -> String { k == .angle ? String(format: "%.2f", v).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) : w.text(v, unit: false) }

    func setDimension(_ c: SketchConstraint, _ expr: String, isNew: Bool) -> Bool {
        do { let v = try env.value(expr, c.kind == .angle ? .angle : .length); guard v > 0 || (c.kind == .distance || c.kind == .distanceX || c.kind == .distanceY) && v >= 0 else { note = "The size must be more than zero."; return false } }
        catch { note = error.localizedDescription; return false }
        let was = report.redundant
        let ok = change({ k in
            var q = c; q.expr = expr; q.driven = false
            if isNew { q.id = k.newID(); k.constraints.append(q) } else if let i = k.constraints.firstIndex(where: { $0.id == c.id }) { k.constraints[i].expr = expr; k.constraints[i].driven = false }
        }, strict: true)
        if ok && isNew && report.redundant > was, let i = s.constraints.indices.last {
            s.constraints[i].driven = true; report = SketchSolver.solve(&s, env)
            note = "This size already follows from the others, so it is shown for reference."
        }
        if ok { points = []; curves = [] }
        return ok
    }
    func deleteSelection() { let (p, c, t) = (points, curves, texts); change { $0.remove(curves: c, points: p, texts: t) }; points = []; curves = []; texts = [] }
    func toggleConstruction() { let c = curves; change { k in for i in k.curves.indices where c.contains(k.curves[i].id) { k.curves[i].construction.toggle() } }; curves = [] }
    /// Constraints on what is selected, so they can be removed one by one.
    var attached: [SketchConstraint] { s.constraints.filter { k in !k.kind.isDimension && (!Set(k.points).isDisjoint(with: points) || !Set(k.curves).isDisjoint(with: curves)) } }

    func setText(_ at: Vec2, _ id: Int?, _ text: String, height: Double, font: String, angle: Double) {
        change { k in
            var t = SketchText(id: id ?? k.newID(), text: text, at: at, height: height)
            t.font = font; t.angle = angle; t.outline = Glyphs.outline(text, font)
            guard !t.outline.isEmpty else { throw Failure("This text has no outline") }
            if let i = k.texts.firstIndex(where: { $0.id == t.id }) { k.texts[i] = t } else { k.texts.append(t) }
        }
    }
    func importDXF(_ u: URL) {
        let open = u.startAccessingSecurityScopedResource(); defer { if open { u.stopAccessingSecurityScopedResource() } }
        guard let d = try? Data(contentsOf: u) else { note = "The file can't be read."; return }
        change { _ = try $0.addDXF(String(decoding: d, as: UTF8.self)) }
    }

    // MARK: Dimension drawing

    struct Label { var at: Vec2; var text: String; var lines: [[Vec2]] }
    func label(_ k: SketchConstraint) -> Label? {
        let v = s.measure(k), gap = 26 * w.camera.scale
        var t = number(v, k.kind)
        if let e = k.expr, Double(e.replacingOccurrences(of: ",", with: ".")) == nil, !k.driven { t = "ƒ " + t }
        if k.driven { t = "(\(t))" }
        func ends(_ i: Int) -> (Vec2, Vec2)? { guard let c = s.curve(i), c.isLine else { return nil }; let l = s.polyline(c); return (l[0], l[1]) }
        func between(_ a: Vec2, _ b: Vec2, _ u: Vec2? = nil) -> Label {
            let d = u ?? (b - a).unit, q = a + d * DatumCore.dot(b - a, d)
            var n = d.left; if n.y > 1e-6 || abs(n.y) < 1e-6 && n.x > 0 { n = -n }
            let p = a + n * gap, r = q + n * gap
            return Label(at: (p + r) / 2, text: t, lines: [[a, p], [b, r], [p, r]])
        }
        switch k.kind {
        case .radius, .diameter:
            guard let c = k.curves.first.flatMap(s.curve), let m = s.center(c) else { return nil }
            var a = 0.7; if case .arc(_, let p, let q) = c.kind { let (x, y) = s.arcAngles(m, s.pos(p), s.pos(q)); a = (x + y) / 2 }
            let r = s.radius(c), e = m + .polar(a, r)
            return Label(at: e + .polar(a, gap), text: (k.kind == .radius ? "R" : "⌀") + t, lines: [[k.kind == .radius ? m : m - .polar(a, r), e + .polar(a, gap * 0.6)]])
        case .angle:
            guard k.curves.count == 2, let a = ends(k.curves[0]), let b = ends(k.curves[1]) else { return nil }
            let c = ((a.0 + a.1) / 2 + (b.0 + b.1) / 2) / 2
            return Label(at: c, text: t + "°", lines: [])
        case .distanceX: return k.points.count == 2 ? between(s.pos(k.points[0]), s.pos(k.points[1]), Vec2(1, 0)) : nil
        case .distanceY: return k.points.count == 2 ? between(s.pos(k.points[0]), s.pos(k.points[1]), Vec2(0, 1)) : nil
        default:
            if k.points.count == 2 { return between(s.pos(k.points[0]), s.pos(k.points[1])) }
            if k.points.count == 1, let l = k.curves.first.flatMap(ends) { let p = s.pos(k.points[0]), u = (l.1 - l.0).unit; return between(p, l.0 + u * DatumCore.dot(p - l.0, u)) }
            if k.curves.count == 2, let a = ends(k.curves[0]), let b = ends(k.curves[1]) { let m = (a.0 + a.1) / 2, u = (b.1 - b.0).unit; return between(m, b.0 + u * DatumCore.dot(m - b.0, u)) }
            return k.curves.first.flatMap(ends).map { between($0.0, $0.1) }
        }
    }
}

enum Glyphs {
    /// A text's outline as lines and curves, one unit high.
    static func outline(_ t: String, _ font: String) -> [[Vec2]] {
        let f = CTFontCreateWithName(font as CFString, 100, nil), line = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.font: f]))
        let k = 1 / max(1, CTFontGetCapHeight(f))
        var out: [[Vec2]] = []
        for r in CTLineGetGlyphRuns(line) as! [CTRun] {
            let n = CTRunGetGlyphCount(r)
            var g = [CGGlyph](repeating: 0, count: n), p = [CGPoint](repeating: .zero, count: n)
            CTRunGetGlyphs(r, CFRange(location: 0, length: 0), &g); CTRunGetPositions(r, CFRange(location: 0, length: 0), &p)
            let used = (CTRunGetAttributes(r) as NSDictionary)[kCTFontAttributeName] as! CTFont
            for i in 0..<n {
                guard let path = CTFontCreatePathForGlyph(used, g[i], nil) else { continue }
                var at = Vec2.zero, first = Vec2.zero
                func v(_ q: CGPoint) -> Vec2 { Vec2(q.x + p[i].x, q.y + p[i].y) * k }
                func put(_ l: [Vec2]) { if zip(l, l.dropFirst()).contains(where: { ($0 - $1).length > 1e-5 }) { out.append(l) } }
                path.applyWithBlock { e in
                    let q = e.pointee.points
                    switch e.pointee.type {
                    case .moveToPoint: at = v(q[0]); first = at
                    case .addLineToPoint: put([at, v(q[0])]); at = v(q[0])
                    case .addQuadCurveToPoint: put([at, v(q[0]), v(q[1])]); at = v(q[1])
                    case .addCurveToPoint: put([at, v(q[0]), v(q[1]), v(q[2])]); at = v(q[2])
                    case .closeSubpath: put([at, first]); at = first
                    @unknown default: break
                    }
                }
            }
        }
        return out
    }
}
