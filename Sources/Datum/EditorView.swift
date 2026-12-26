import DatumCore
import SwiftUI

/// Opens a design once, however often the screen around it is redrawn.
struct EditorHost: View {
    @MainActor final class Opened: ObservableObject {
        let result: Swift.Result<Workspace, Error>
        init(_ u: URL) { result = Swift.Result { try Workspace(u) } }
    }
    @StateObject private var opened: Opened
    @Environment(\.dismiss) private var dismiss
    init(_ u: URL) { _opened = StateObject(wrappedValue: Opened(u)) }
    var body: some View {
        switch opened.result {
        case .success(let w): EditorView(w: w)
        case .failure(let e): ContentUnavailableView { Label("Can't Open This Design", systemImage: "exclamationmark.triangle") } description: { Text(e.localizedDescription) } actions: { Button("Close") { dismiss() } }
        }
    }
}

struct EditorView: View {
    @ObservedObject var w: Workspace
    @State private var sketch: SketchModel?
    @State private var sheet: Sheet?
    @State private var tall = PresentationDetent.medium
    @State private var away = false
    @State private var choosingPlane = false
    @State private var snapshot = SnapshotBox()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var width
    enum Sheet: String, Identifiable { case browser, parameters, export, drawing, milling, stress, measure, section, bodyLook, settings, size; var id: String { rawValue } }

    var body: some View {
        ZStack {
            Viewport(w: w, camera: w.camera, onTap: tapped, showOrigin: choosingPlane || w.editing?.field == .plane || w.editing?.field == .plane2).ignoresSafeArea()
                .background(SnapshotReader(box: snapshot))
            if let m = sketch { SketchCanvas(m: m, camera: w.camera).ignoresSafeArea() }
            VStack(spacing: 0) {
                TopBar(w: w, sketch: sketch, close: close, doneSketch: endSketch, sheet: $sheet)
                if let m = sketch { SketchControls(m: m, away: $away) }
                else {
                    HStack(alignment: .top) {
                        SizeChip(w: w) { sheet = .size }
                        if w.working { ProgressView().padding(10).background(.ultraThinMaterial, in: Circle()) }
                        Spacer()
                        ViewCube(camera: w.camera, fit: { w.fit += 1 })
                    }.padding(.horizontal, 12).padding(.top, 6)
                    Spacer(minLength: 0)
                    if choosingPlane { planeChooser }
                    else if let s = w.stress { StressLegend(w: w, view: s) }
                    else if w.toolpath != nil { Button { w.toolpath = nil } label: { Label("Hide Toolpath", systemImage: "xmark") }.buttonStyle(.borderedProminent).padding() }
                    else if w.section != nil, w.editing == nil { SectionBar(w: w) }
                    if w.editing != nil { FeaturePanel(w: w).frame(maxWidth: 520).transition(.move(edge: .bottom)) }
                    else if !choosingPlane {
                        if !w.selection.isEmpty { SelectionBar(w: w, startSketch: startSketch, sheet: $sheet) }
                        Tuck(away: $away) {
                            TimelineBar(w: w)
                            ToolBar(w: w, sketch: beginSketch, sheet: $sheet)
                        }
                    }
                }
            }
        }
        .background { if sheet == nil, sketch?.prompt == nil { Shortcuts(list: keys) } }
        .onChange(of: sheet) { _, s in if let s { tall = [.drawing, .browser, .parameters].contains(s) ? .large : .medium } }
        .animation(.snappy(duration: 0.2), value: w.editing?.id)
        .onChange(of: w.sketching) { _, id in if id == nil { sketch = nil; w.camera.locked = nil } else { openSketch() } }
        .onReceive(w.$state) { _ in DispatchQueue.main.async { openSketch() } }
        .sheet(item: $sheet) { s in
            Group {
                switch s {
                case .browser: BrowserView(w: w)
                case .parameters: ParametersView(w: w)
                case .export: ExportView(w: w)
                case .drawing: DrawingView(w: w)
                case .milling: MillingView(w: w)
                case .stress: StressSetup(w: w)
                case .measure: MeasureView(w: w)
                case .section: SectionSetup(w: w)
                case .bodyLook: LookView(w: w)
                case .settings: DesignSettings(w: w)
                case .size: SizeView(w: w) { sheet = .export }
                }
            }.presentationDetents([.height(110), .medium, .large], selection: $tall).presentationBackground(.ultraThinMaterial).presentationDragIndicator(.visible).presentationBackgroundInteraction(.enabled(upThrough: .medium))
        }
        .alert("Something went wrong", isPresented: Binding(get: { w.problem != nil }, set: { if !$0 { w.problem = nil } })) { Button("OK") {} } message: { Text(w.problem ?? "") }
        .alert("3D Datum stopped while rebuilding this design", isPresented: $w.wasCrashed) { Button("OK") {} } message: { Text("The last step was left out so the design can open. Drag the timeline marker forward to try it again, or edit or delete that step.") }
        .statusBarHidden(false).toolbar(.hidden, for: .navigationBar).interactiveDismissDisabled()
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private var keys: [Shortcut] {
        let c = w.camera
        var l = [
            Shortcut("Hide or Show Tools", "\\", .command) { withAnimation(.snappy(duration: 0.2)) { away.toggle() } },
            Shortcut("Fit to View", "0", .command) { w.fit += 1 },
            Shortcut("Top View", "1", .command) { c.look(yaw: -.pi / 2, pitch: .pi / 2) },
            Shortcut("Front View", "2", .command) { c.look(yaw: -.pi / 2, pitch: 0) },
            Shortcut("Right View", "3", .command) { c.look(yaw: 0, pitch: 0) },
            Shortcut("Corner View", "4", .command) { c.look(yaw: -.pi / 4, pitch: 0.6) },
        ]
        if let m = sketch { return l + m.keys }
        if choosingPlane { return l + [Shortcut("Cancel", .escape) { choosingPlane = false }] }
        if w.editing != nil { return l + [Shortcut("Cancel Step", .escape) { w.finish(keep: false) }, Shortcut("Finish Step", .return) { if !w.working { w.finish(keep: true) } }] }
        l += [
            Shortcut("Undo", "z", .command) { w.undo() }, Shortcut("Redo", "z", [.command, .shift]) { w.redo() },
            Shortcut("Clear Selection", .escape) { w.selection = [] },
            Shortcut("Sketch", "s") { beginSketch() }, Shortcut("Extrude", "e") { New.extrude(w) }, Shortcut("Revolve", "r") { New.revolve(w) },
            Shortcut("Measure", "i") { w.selection = []; sheet = .measure }, Shortcut("Size", "d") { sheet = .size },
            Shortcut("Parameters", "p", .command) { sheet = .parameters }, Shortcut("Browser", "b", .command) { sheet = .browser }, Shortcut("Export", "e", .command) { sheet = .export },
        ]
        if !w.state.bodies.isEmpty {
            l += [Shortcut("Hole", "h") { New.hole(w) }, Shortcut("Fillet", "f") { New.edges(w, round: true) }, Shortcut("Chamfer", "c") { New.edges(w, round: false) }, Shortcut("Move, Copy or Scale", "m") { New.move(w) }]
        }
        return l
    }
    /// A flat face or plane that is already selected needs no second tap.
    private func beginSketch() {
        let p = w.selection.count == 1 ? w.plane(w.selection[0]) : nil
        w.selection = []
        if let p { startSketch(p) } else { choosingPlane = true }
    }

    private var planeChooser: some View {
        VStack(spacing: 10) {
            Text("Tap a flat face or a plane to sketch on").font(.headline)
            HStack { ForEach([("Top", PlaneRef.xy), ("Front", .xz), ("Right", .yz)], id: \.0) { n, p in Button(n) { choosingPlane = false; startSketch(p) }.buttonStyle(.borderedProminent) }; Button("Cancel") { choosingPlane = false }.buttonStyle(.bordered) }
        }.padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding()
    }

    private func close() {
        if w.sketching != nil { endSketch() }
        if w.editing != nil { w.finish(keep: true) }
        w.selection = []
        let u = w.url.appendingPathComponent("thumb.jpg")
        if let i = snapshot.take?() { try? i.preparingThumbnail(of: CGSize(width: 500, height: 500 * i.size.height / max(1, i.size.width)))?.jpegData(compressionQuality: 0.8)?.write(to: u) }
        dismiss()
    }
    private func startSketch(_ p: PlaneRef) { w.newSketch(on: p) }
    /// Opens the canvas once the kernel has placed the sketch's plane.
    private func openSketch() {
        guard sketch == nil, let id = w.sketching, w.state.sketches[id] != nil, let m = SketchModel(w, id) else {
            if let id = w.sketching, sketch == nil, !w.working, let e = w.errors[id], w.state.sketches[id] == nil { w.finishSketch(Sketch()); w.problem = e }
            return
        }
        let empty = m.s.curves.isEmpty
        w.camera.locked = m.flat ? m.frame : nil
        var lo = Vec2(repeating: .infinity), hi = -lo
        for c in m.s.curves { for p in m.s.polyline(c) { lo = pointwiseMin(lo, p); hi = pointwiseMax(hi, p) } }
        if lo.x > hi.x {
            // An empty sketch on a face starts on that face.
            lo = Vec2(repeating: -50); hi = Vec2(repeating: 50)
            if case .sketch(let k)? = w.design.feature(id)?.kind, case .face(let r) = k.plane, let (b, i) = Builder.find(r, in: w.state) {
                let s = w.state.bodies[b].shape, p = s.edges(ofFace: i).compactMap { s.edge($0) }.flatMap { [$0.start, $0.mid, $0.end] }.map(m.frame.to2D)
                if let f = p.first { lo = p.reduce(f, pointwiseMin); hi = p.reduce(f, pointwiseMax) }
            }
        }
        let box = (m.frame.to3D(lo), m.frame.to3D(hi))
        if m.flat { w.camera.fit(box.0, box.1) }
        else {
            // The view stays as it is, unless an existing sketch is out of sight.
            let z = w.camera.size, all = CGRect(origin: .zero, size: z)
            let out = [box.0, box.1].contains { q in w.camera.project(q).map { !all.contains($0.0) } ?? true }
            m.faceUp(out && !empty ? box : nil)
        }
        sketch = m
    }
    private func endSketch() { guard let m = sketch else { return }; w.finishSketch(m.s) }

    // MARK: Taps in the 3D view

    private func tapped(_ p: CGPoint) {
        if choosingPlane {
            guard let q = Finger.pick(w, at: p, want: .planes), let r = w.plane(q) else { return }
            choosingPlane = false; startSketch(r); return
        }
        if w.editing != nil { Taps.handle(w, p); return }
        guard let q = Finger.pick(w, at: p, want: .anything) else { w.selection = []; return }
        UISelectionFeedbackGenerator().selectionChanged()
        if let i = w.selection.firstIndex(of: q) { w.selection.remove(at: i) } else {
            // Things of one kind add up; a different kind starts over, except when measuring.
            if sheet != .measure, let f = w.selection.first, !Taps.alike(f, q) { w.selection = [] }
            if sheet == .measure, w.selection.count > 1 { w.selection.removeFirst() }
            w.selection.append(q)
        }
    }
}

/// Lets SwiftUI take a picture of the 3D view for the home screen.
@MainActor final class SnapshotBox { var take: (() -> UIImage?)? }
struct SnapshotReader: UIViewRepresentable {
    let box: SnapshotBox
    func makeUIView(context: Context) -> UIView { let v = UIView(); v.isHidden = true; return v }
    func updateUIView(_ v: UIView, context: Context) {
        DispatchQueue.main.async { [weak v] in
            box.take = { [weak v] in
                func find(_ q: UIView) -> ViewportView? { (q as? ViewportView) ?? q.subviews.lazy.compactMap(find).first }
                return v?.window.flatMap(find)?.snapshot()
            }
        }
    }
}

/// Sends taps to the open step's active input.
@MainActor enum Taps {
    static func alike(_ a: Pick, _ b: Pick) -> Bool {
        switch (a.item, b.item) { case (.face, .face), (.edge, .edge), (.region, .region), (.body, .body), (.vertex, .vertex), (.sketchLine, .sketchLine): true; default: false }
    }
    static func toggle<T: Equatable>(_ l: inout [T], _ v: T) { if let i = l.firstIndex(of: v) { l.remove(at: i) } else { l.append(v) } }
    static func same(_ a: Ref, _ b: Ref) -> Bool { a.part == b.part && a.name == b.name && (a.hint - b.hint).length < 1e-6 }
    static func toggle(_ l: inout [Ref], _ v: Ref) { if let i = l.firstIndex(where: { same($0, v) }) { l.remove(at: i) } else { l.append(v) } }

    static func handle(_ w: Workspace, _ p: CGPoint) {
        guard let f = w.current, let field = w.editing?.field else { return }
        let want: Finger.Want = switch field {
        case .profiles: .profiles
        case .path: .axes
        case .axis, .axis2: .axes
        case .edges: .edges
        case .faces, .toFace, .face: .faces
        case .plane, .plane2: .planes
        case .bodies, .tools, .target, .features: .bodies
        case .spots: .faces
        }
        guard let q = Finger.pick(w, at: p, want: want) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        let ref = w.ref(q), plane = w.plane(q), axis = w.axis(q), profile = w.profile(q)
        func profiles(_ l: inout [ProfileRef]) {
            guard let r = profile else { return }
            // The same area can be described by a slightly different point after an edit.
            if let i = l.firstIndex(where: { a in
                switch (a, r) { case (.area(let s, let c, let u), .area(let t, let d, let v)): s == t && c == d && (u - v).length < 1e-6; case (.face(let u), .face(let v)): same(u, v); default: false }
            }) { l.remove(at: i) } else { l.append(r) }
        }
        var k = f.kind
        switch k {
        case .extrude(var x):
            if field == .profiles { profiles(&x.profiles); if x.profiles.count == 1, x.op == .newBody, case .face = x.profiles[0] { x.op = .join } } else if field == .toFace, let r = ref { x.to = r }
            k = .extrude(x)
        case .revolve(var x): if field == .profiles { profiles(&x.profiles) } else if let a = axis { x.axis = a }; k = .revolve(x)
        case .sweep(var x):
            if field == .profiles { profiles(&x.profiles) } else if case .sketchLine(let s, _) = q.item { x.path = s; x.curves = [] }
            k = .sweep(x)
        case .loft(var x): profiles(&x.profiles); k = .loft(x)
        case .plane(var x): if field == .plane, let r = plane { x.base = r } else if field == .plane2, let r = plane { x.second = r } else if field == .axis, let a = axis { x.axis = a }; k = .plane(x)
        case .primitive(var x): if let r = plane { x.plane = r }; k = .primitive(x)
        case .hole(var x):
            if field == .plane, let r = plane { x.plane = r; x.spots = []; x.sketch = nil }
            else if field == .spots, let r = plane, let fr = try? Builder.frame(r, w.state) {
                if x.plane != r { if case (.face(let a), .face(let b)) = (x.plane, r), a.name == b.name {} else { x.spots = [] } ; x.plane = r }
                let (o, d) = w.camera.ray(p)
                if let h = fr.hit(o, d) {
                    var u = fr.to2D(h)
                    if let i = x.spots.firstIndex(where: { ($0 - u).length < 18 * w.camera.scale }) { x.spots.remove(at: i) }
                    else {
                        // Stick to the middle of round edges and of the face.
                        if case .face(let i) = q.item, let s = w.state.body(q.body) {
                            let c = s.edges(ofFace: i).compactMap { s.edge($0) }.filter { $0.kind == .circle || $0.kind == .arc }.map(\.center) + [s.face(i)?.center].compactMap { $0 }
                            if let n = c.map(fr.to2D).min(by: { ($0 - u).length < ($1 - u).length }), (n - u).length < 20 * w.camera.scale { u = n }
                        }
                        x.spots.append(u)
                    }
                    x.sketch = nil
                }
            }
            k = .hole(x)
        case .thread(var x): if let r = ref { x.face = r }; k = .thread(x)
        case .fillet(var x): if let r = ref { toggle(&x.edges, r) }; k = .fillet(x)
        case .chamfer(var x): if let r = ref { toggle(&x.edges, r) }; k = .chamfer(x)
        case .shell(var x): if let r = ref { toggle(&x.faces, r); x.body = q.body }; k = .shell(x)
        case .draft(var x): if field == .plane, let r = plane { x.neutral = r } else if let r = ref { toggle(&x.faces, r) }; k = .draft(x)
        case .offsetFace(var x): if let r = ref { toggle(&x.faces, r) }; k = .offsetFace(x)
        case .deleteFace(var x): if let r = ref { toggle(&x.faces, r) }; k = .deleteFace(x)
        case .pattern(var x):
            switch field { case .bodies: toggle(&x.bodies, q.body); case .axis: if let a = axis { x.axis = a }; case .axis2: if let a = axis { x.axis2 = a }; case .plane: if let r = plane { x.mirror = r }; default: break }
            k = .pattern(x)
        case .combine(var x): if field == .target { x.target = q.body; x.tools.removeAll { $0 == q.body } } else if q.body != x.target { toggle(&x.tools, q.body) }; k = .combine(x)
        case .split(var x): if field == .bodies { toggle(&x.bodies, q.body) } else if let r = plane { x.plane = r }; k = .split(x)
        case .move(var x): if field == .bodies { toggle(&x.bodies, q.body) } else if let a = axis { x.axis = a }; k = .move(x)
        case .sketch, .removeBody, .importFile: break
        }
        w.update(f.id, k); w.highlight()
        // Inputs that take one thing hand over to the preview.
        if [.toFace, .face, .axis, .axis2, .path, .plane, .plane2].contains(field) { w.setField(nil) }
        if field == .target { w.setField(.tools) }
    }
}

struct TopBar: View {
    @ObservedObject var w: Workspace
    var sketch: SketchModel?
    var close: () -> Void, doneSketch: () -> Void
    @Binding var sheet: EditorView.Sheet?
    var body: some View {
        HStack(spacing: 4) {
            if let m = sketch { SketchUndo(m: m) }
            else {
                button("chevron.left", "Close design", close)
                button("arrow.uturn.backward", "Undo", w.undo).disabled(!w.canUndo || w.editing != nil)
                button("arrow.uturn.forward", "Redo", w.redo).disabled(!w.canRedo || w.editing != nil)
            }
            Spacer()
            Text(sketch != nil ? w.design.feature(w.sketching ?? UUID())?.name ?? "Sketch" : w.design.name).font(.headline).lineLimit(1)
            Spacer()
            if sketch != nil { Button("Done", action: doneSketch).buttonStyle(.borderedProminent).keyboardShortcut(.return) }
            else {
                button("function", "Parameters") { sheet = .parameters }
                button("list.bullet.indent", "Browser") { sheet = .browser }
                button("square.and.arrow.up", "Export") { sheet = .export }
            }
        }.padding(.horizontal, 8).frame(height: 48).background(.ultraThinMaterial)
    }
    private func button(_ i: String, _ t: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: i).font(.system(size: 18)).frame(width: 40, height: 40).contentShape(Rectangle()) }.accessibilityLabel(t) }
}
struct SketchUndo: View {
    @ObservedObject var m: SketchModel
    var body: some View {
        Button { m.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 40, height: 40) }.disabled(!m.canUndo).accessibilityLabel("Undo")
        Button { m.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 40, height: 40) }.disabled(!m.canRedo).accessibilityLabel("Redo")
    }
}

/// Turns with the model; tap a side to look straight at it.
struct ViewCube: View {
    @ObservedObject var camera: Camera
    var fit: () -> Void
    @State private var last = CGSize.zero
    private static let sides: [(String, Vec3, Double, Double)] = [("TOP", Vec3(0, 0, 1), -.pi / 2, .pi / 2), ("BOTTOM", Vec3(0, 0, -1), -.pi / 2, -.pi / 2), ("FRONT", Vec3(0, -1, 0), -.pi / 2, 0), ("BACK", Vec3(0, 1, 0), .pi / 2, 0), ("RIGHT", Vec3(1, 0, 0), 0, 0), ("LEFT", Vec3(-1, 0, 0), .pi, 0)]
    private func corners(_ n: Vec3) -> [CGPoint] {
        let u = abs(n.z) > 0.5 ? Vec3(1, 0, 0) : DatumCore.cross(Vec3(0, 0, 1), n), v = DatumCore.cross(n, u), a = camera.axes
        return [n - u - v, n + u - v, n + u + v, n - u + v].map { CGPoint(x: 38 + DatumCore.dot($0, a.right) * 21, y: 38 - DatumCore.dot($0, a.up) * 21) }
    }
    private var shown: [(String, Vec3, Double, Double)] { Self.sides.filter { DatumCore.dot($0.1, camera.axes.back) > 0.02 } }
    var body: some View {
        VStack(spacing: 6) {
            Canvas { c, _ in
                for s in shown {
                    let p = corners(s.1); var path = Path(); path.addLines(p); path.closeSubpath()
                    c.fill(path, with: .color(Color(.secondarySystemBackground).opacity(0.95))); c.stroke(path, with: .color(.gray), lineWidth: 1)
                    let k = DatumCore.dot(s.1, camera.axes.back)
                    if k > 0.35 {
                        // The label is sheared with its side.
                        var t = c; let u = CGVector(dx: (p[1].x - p[0].x) / 42, dy: (p[1].y - p[0].y) / 42), v = CGVector(dx: (p[0].x - p[3].x) / 42, dy: (p[0].y - p[3].y) / 42)
                        t.concatenate(CGAffineTransform(a: u.dx, b: u.dy, c: v.dx, d: v.dy, tx: (p[0].x + p[2].x) / 2, ty: (p[0].y + p[2].y) / 2))
                        t.draw(Text(s.0).font(.system(size: 9, weight: .bold)).foregroundStyle(.primary), at: .zero)
                    }
                }
            }.frame(width: 76, height: 76).contentShape(Rectangle())
            .onTapGesture { p in
                for s in shown.sorted(by: { DatumCore.dot($0.1, camera.axes.back) > DatumCore.dot($1.1, camera.axes.back) }) { var path = Path(); path.addLines(corners(s.1)); path.closeSubpath(); if path.contains(p) { camera.look(yaw: s.2, pitch: s.3); return } }
                camera.look(yaw: -.pi / 4, pitch: 0.6)
            }
            .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { g in camera.stop(); camera.orbit(g.translation.width - last.width, g.translation.height - last.height); last = g.translation }.onEnded { _ in last = .zero })
            .accessibilityLabel("View cube")
            HStack(spacing: 2) {
                Button { camera.look(yaw: -.pi / 4, pitch: 0.6); fit() } label: { Image(systemName: "house").frame(width: 34, height: 34) }.accessibilityLabel("Home view")
                Button { camera.perspective.toggle() } label: { Image(systemName: camera.perspective ? "cube.fill" : "cube").frame(width: 34, height: 34) }.accessibilityLabel("Perspective")
            }.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

struct ToolBar: View {
    @ObservedObject var w: Workspace
    var sketch: () -> Void
    @Binding var sheet: EditorView.Sheet?
    private var hasBodies: Bool { !w.state.bodies.isEmpty }
    private var solidOp: SolidOp { hasBodies ? .join : .newBody }
    var body: some View {
        HStack(spacing: 0) {
            tool("Sketch", "pencil.and.outline", sketch)
            tool("Extrude", "square.stack.3d.up") { New.extrude(w) }
            Menu {
                Button("Revolve", systemImage: "arrow.triangle.2.circlepath") { New.revolve(w) }
                Button("Sweep", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { w.add("Sweep", .sweep({ var s = SweepFeature(); s.op = solidOp; return s }()), field: .profiles) }
                Button("Loft", systemImage: "trapezoid.and.line.vertical") { w.add("Loft", .loft({ var s = LoftFeature(); s.op = solidOp; return s }()), field: .profiles) }
                Button("Hole", systemImage: "circle.circle") { New.hole(w) }.disabled(!hasBodies)
                Button("Thread", systemImage: "bolt") { New.thread(w) }.disabled(!hasBodies)
                Divider()
                Menu("Shapes", systemImage: "cube") { ForEach(PrimitiveFeature.Kind.allCases, id: \.self) { k in Button(k.rawValue.capitalized) { New.primitive(w, k) } } }
                Menu("Pattern", systemImage: "square.grid.3x3") {
                    Button("Rectangular") { New.pattern(w, .line) }; Button("Circular") { New.pattern(w, .circle) }; Button("Mirror") { New.pattern(w, .mirror) }
                }.disabled(!hasBodies)
                Menu("Construction Plane", systemImage: "square.dashed") {
                    Button("Offset Plane") { w.add("Plane", .plane(PlaneFeature(base: w.selection.first.flatMap(w.plane) ?? .xy)), field: nil) }
                    Button("Plane at Angle") { w.add("Plane", .plane({ var p = PlaneFeature(base: w.selection.first.flatMap(w.plane) ?? .xy); p.mode = .angle; p.value = "45"; return p }()), field: .axis) }
                    Button("Midplane") { w.add("Plane", .plane({ var p = PlaneFeature(base: w.selection.first.flatMap(w.plane) ?? .xy); p.mode = .middle; return p }()), field: .plane) }
                }
            } label: { label("Create", "plus.square.on.square") }
            Menu {
                Button("Fillet", systemImage: "rectangle.roundedtop") { New.edges(w, round: true) }
                Button("Chamfer", systemImage: "octagon") { New.edges(w, round: false) }
                Button("Shell", systemImage: "square.dashed.inset.filled") { New.faces(w, "Shell", size: 2) { .shell($0) } }
                Button("Draft", systemImage: "trapezoid.and.line.horizontal") { New.faces(w, "Draft", size: nil) { var f = $0; f.size = "3"; f.neutral = .xy; return .draft(f) } }
                Button("Offset Face", systemImage: "arrow.up.and.down.square") { New.faces(w, "Offset", size: 2) { .offsetFace($0) } }
                Button("Delete Face", systemImage: "eraser") { New.faces(w, "Delete Face", size: nil) { .deleteFace($0) } }
                Divider()
                Button("Combine", systemImage: "square.on.square.squareshape.controlhandles") { w.add("Combine", .combine(CombineFeature()), field: .target) }.disabled(w.state.bodies.count < 2)
                Button("Split Body", systemImage: "square.split.1x2") { New.split(w) }
                Button("Move, Copy or Scale", systemImage: "arrow.up.and.down.and.arrow.left.and.right") { New.move(w) }
            } label: { label("Modify", "slider.horizontal.3") }.disabled(!hasBodies)
            Menu {
                Button("Measure", systemImage: "ruler") { w.selection = []; sheet = .measure }
                Button("Section", systemImage: "square.bottomhalf.filled") { sheet = .section }
                Button("Stress Study", systemImage: "waveform.path.ecg.rectangle") { sheet = .stress }.disabled(!hasBodies)
                Button("Material and Color", systemImage: "paintpalette") { sheet = .bodyLook }.disabled(!hasBodies)
                Divider()
                Button("Drawing", systemImage: "doc.richtext") { sheet = .drawing }.disabled(!hasBodies)
                Button("CNC Toolpath", systemImage: "gearshape.2") { sheet = .milling }.disabled(!hasBodies)
                Button("Design Settings", systemImage: "gear") { sheet = .settings }
            } label: { label("More", "ellipsis.circle") }
        }.padding(.top, 6).background(.ultraThinMaterial)
    }
    private func label(_ t: String, _ i: String) -> some View { VStack(spacing: 3) { Image(systemName: i).font(.system(size: 21)).frame(height: 24); Text(t).font(.caption2) }.frame(maxWidth: .infinity).padding(.vertical, 4).contentShape(Rectangle()) }
    private func tool(_ t: String, _ i: String, _ f: @escaping () -> Void) -> some View { Button(action: f) { label(t, i) } }
}

/// Starts a new step from whatever is selected.
@MainActor enum New {
    static func size(_ w: Workspace, _ mm: Double) -> String { w.design.unit == .mm ? String(format: "%g", mm) : w.design.unit == .inch ? String(format: "%g", (mm / 25.4 * 16).rounded(.up) / 16) : String(format: "%g", mm / w.design.unit.mm) }
    /// New material joins when the profile sits on a body.
    static func onBody(_ w: Workspace, _ l: [ProfileRef]) -> Bool {
        l.contains { p in switch p { case .face: true; case .area(let s, _, _): { if case .sketch(let k)? = w.design.feature(s)?.kind, case .face = k.plane { true } else { false } }() } }
    }
    /// The only area of the newest sketch needs no picking.
    static func profiles(_ w: Workspace) -> [ProfileRef] {
        let p = w.selection.compactMap(w.profile)
        if !p.isEmpty { return p }
        guard let s = w.design.features.last(where: { $0.isSketch && w.state.sketches[$0.id] != nil && !w.design.hiddenSketches.contains($0.id) }) else { return [] }
        let r = w.regions.filter { $0.sketch == s.id }
        return r.count == 1 ? [w.profile(Pick(item: .region(s.id, 0)))].compactMap { $0 } : []
    }
    static func extrude(_ w: Workspace) {
        var e = ExtrudeFeature(); e.profiles = profiles(w); e.distance = size(w, 10); e.distance2 = size(w, 10); e.op = onBody(w, e.profiles) ? .join : .newBody
        w.add("Extrude", .extrude(e), field: e.profiles.isEmpty ? .profiles : nil)
    }
    static func revolve(_ w: Workspace) {
        var r = RevolveFeature(); r.profiles = profiles(w); r.op = onBody(w, r.profiles) ? .join : .newBody; r.axis = w.selection.compactMap { p in if case .sketchLine = p.item { w.axis(p) } else { nil } }.first
        w.add("Revolve", .revolve(r), field: r.profiles.isEmpty ? .profiles : r.axis == nil ? .axis : nil)
    }
    static func primitive(_ w: Workspace, _ k: PrimitiveFeature.Kind) {
        var p = PrimitiveFeature(k); if let r = w.selection.first.flatMap(w.plane) { p.plane = r }
        p.a = size(w, Double(p.a)!); p.b = size(w, Double(p.b)!); p.c = size(w, Double(p.c)!); p.d = size(w, Double(p.d)!)
        w.add(k.rawValue.capitalized, .primitive(p), field: nil); if w.bodies.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { w.fit += 1 } }
    }
    static func hole(_ w: Workspace) {
        var h = HoleFeature(plane: w.selection.first.flatMap(w.plane) ?? .xy)
        if w.design.unit == .inch { h.diameter = "0.25"; h.depth = "0.5"; h.headDiameter = "0.4375"; h.headDepth = "0.25" }
        w.add("Hole", .hole(h), field: .spots)
    }
    static func thread(_ w: Workspace) { var t = ThreadFeature(); if case .face(let i)? = w.selection.first?.item, w.state.body(w.selection[0].body)?.face(i)?.kind == .cylinder { t.face = w.ref(w.selection[0]) }; if w.design.unit != .mm { t.pitch = "1.5 mm"; t.clearance = "0.1 mm" }; w.add("Thread", .thread(t), field: t.face == nil ? .face : nil) }
    static func edges(_ w: Workspace, round: Bool) {
        var e = EdgeFeature(); e.size = size(w, 2); e.edges = w.selection.compactMap { p in if case .edge = p.item { w.ref(p) } else { nil } }
        w.add(round ? "Fillet" : "Chamfer", round ? .fillet(e) : .chamfer(e), field: e.edges.isEmpty ? .edges : nil)
    }
    static func faces(_ w: Workspace, _ n: String, size s: Double?, _ k: (FaceFeature) -> Feature.Kind) {
        var f = FaceFeature(size: size(w, s ?? 2)); f.faces = w.selection.compactMap { p in if case .face = p.item { w.ref(p) } else { nil } }; f.body = w.selection.first?.body ?? w.visible.first?.id
        w.add(n, k(f), field: f.faces.isEmpty ? .faces : nil)
    }
    static var none: [String] { [] }
    static func bodies(_ w: Workspace) -> [String] { let s = Set(w.selection.map(\.body)).filter { !$0.isEmpty }; return s.isEmpty && w.visible.count == 1 ? [w.visible[0].id] : s.sorted() }
    static func pattern(_ w: Workspace, _ k: PatternFeature.Kind) { var p = PatternFeature(k); p.bodies = bodies(w); p.spacing = size(w, 30); p.spacing2 = size(w, 30); if k == .mirror, let r = w.selection.first.flatMap(w.plane) { p.mirror = r }; w.add(k == .mirror ? "Mirror" : "Pattern", .pattern(p), field: p.bodies.isEmpty ? .bodies : nil) }
    static func split(_ w: Workspace) { var s = SplitFeature(); s.bodies = bodies(w); w.add("Split", .split(s), field: s.bodies.isEmpty ? .bodies : .plane) }
    static func move(_ w: Workspace) { var m = MoveFeature(); m.bodies = bodies(w); w.add("Move", .move(m), field: m.bodies.isEmpty ? .bodies : nil) }
}

/// What can be done with the current selection.
struct SelectionBar: View {
    @ObservedObject var w: Workspace
    var startSketch: (PlaneRef) -> Void
    @Binding var sheet: EditorView.Sheet?
    var body: some View {
        // This view can be drawn once more after the selection is cleared.
        if !w.selection.isEmpty { bar }
    }
    private var bar: some View {
        VStack(spacing: 6) {
            Text(summary).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 10).padding(.vertical, 4).background(.ultraThinMaterial, in: Capsule())
            ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { actions }.padding(.horizontal, 10) }
        }.padding(.bottom, 8)
    }
    @ViewBuilder private var actions: some View {
        switch w.selection.first?.item {
        case .face:
            if w.selection.count == 1, let p = w.plane(w.selection[0]) {
                chip("Sketch", "pencil.and.outline") { w.selection = []; startSketch(p) }
                chip("Push or Pull", "arrow.up.and.down") { New.extrude(w) }
                chip("Hole", "circle.circle") { New.hole(w) }
            } else if w.selection.count == 1 { chip("Thread", "bolt") { New.thread(w) } }
            chip("Shell", "square.dashed.inset.filled") { New.faces(w, "Shell", size: 2) { .shell($0) } }
            chip("Offset", "arrow.up.and.down.square") { New.faces(w, "Offset", size: 2) { .offsetFace($0) } }
            chip("Delete", "eraser") { New.faces(w, "Delete Face", size: nil) { .deleteFace($0) } }
            chip("Whole Body", "cube") { let b = w.selection[0].body; w.selection = [Pick(body: b, item: .body)] }
        case .edge:
            chip("Fillet", "rectangle.roundedtop") { New.edges(w, round: true) }
            chip("Chamfer", "octagon") { New.edges(w, round: false) }
            chip("Select Chain", "link") {
                var out = w.selection
                for p in w.selection { if case .edge(let i) = p.item, let s = w.state.body(p.body) { for e in s.smoothChain(i) { let q = Pick(body: p.body, item: .edge(e)); if !out.contains(q) { out.append(q) } } } }
                w.selection = out
            }
        case .region:
            chip("Extrude", "square.stack.3d.up") { New.extrude(w) }; chip("Revolve", "arrow.triangle.2.circlepath") { New.revolve(w) }
            chip("Loft", "trapezoid.and.line.vertical") { var l = LoftFeature(); l.profiles = w.selection.compactMap(w.profile); w.add("Loft", .loft(l), field: .profiles) }
            if case .region(let s, _) = w.selection[0].item { chip("Edit Sketch", "pencil") { w.edit(s) } }
        case .body:
            chip("Move or Copy", "arrow.up.and.down.and.arrow.left.and.right") { New.move(w) }; chip("Mirror", "arrow.left.and.right") { New.pattern(w, .mirror) }; chip("Pattern", "square.grid.3x3") { New.pattern(w, .line) }
            chip("Color", "paintpalette") { sheet = .bodyLook }
            chip("Hide", "eye.slash") { let b = Set(w.selection.map(\.body)); w.change { d in for i in b { var s = d.styles[i] ?? BodyStyle(); s.hidden = true; d.styles[i] = s } }; w.selection = [] }
            chip("Remove", "trash") { let b = Set(w.selection.map(\.body)).sorted(); w.selection = []; w.change { d in let f = Feature(name: "Remove \(b.count == 1 ? "Body" : "Bodies")", kind: .removeBody(b)); d.features.insert(f, at: d.marker ?? d.features.count); if let m = d.marker { d.marker = m + 1 } } }
        case .plane, .origin: if let p = w.plane(w.selection[0]) { chip("Sketch", "pencil.and.outline") { w.selection = []; startSketch(p) }; chip("Offset Plane", "square.dashed") { w.add("Plane", .plane(PlaneFeature(base: p)), field: nil) } }
        default: EmptyView()
        }
        chip("Measure", "ruler") { sheet = .measure }
        chip("Clear", "xmark") { w.selection = [] }
    }
    private func chip(_ t: String, _ i: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Label(t, systemImage: i).font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 9).background(.ultraThinMaterial, in: Capsule()) }.foregroundStyle(.primary)
    }
    private var summary: String {
        let n = w.selection.count, p = w.selection[0]
        if n > 1 { switch p.item { case .edge(_): let l = w.selection.compactMap { q -> Double? in if case .edge(let i) = q.item { w.state.body(q.body)?.edge(i)?.length } else { nil } }.reduce(0, +); return "\(n) edges, \(w.text(l)) in all"; case .face: return "\(n) faces"; case .region: return "\(n) areas"; default: return "\(n) selected" } }
        switch p.item {
        case .face(let i):
            guard let f = w.state.body(p.body)?.face(i) else { return "Face" }
            let a = String(format: "%.4g", f.area / pow(w.design.unit.mm, 2)) + " \(w.design.unit.rawValue)²"
            return f.kind == .cylinder ? "Round face, ⌀\(w.text(f.radius * 2))" : f.kind == .plane ? "Flat face, \(a)" : "Face, \(a)"
        case .edge(let i): guard let e = w.state.body(p.body)?.edge(i) else { return "Edge" }; return e.kind == .circle || e.kind == .arc ? "Round edge, ⌀\(w.text(e.radius * 2))" : "Edge, \(w.text(e.length))"
        case .vertex(let i): guard let v = w.state.body(p.body)?.vertex(i) else { return "Corner" }; return "Corner at \(w.text(v.x, unit: false)), \(w.text(v.y, unit: false)), \(w.text(v.z))"
        case .body: return w.name(p.body)
        case .region: return "Sketch area"; case .plane, .origin: return "Plane"; case .sketchLine: return "Sketch line"
        }
    }
}

extension Feature {
    var icon: String {
        switch kind {
        case .sketch: "pencil.and.outline"; case .plane: "square.dashed"; case .extrude: "square.stack.3d.up"; case .revolve: "arrow.triangle.2.circlepath"; case .sweep: "point.topleft.down.to.point.bottomright.curvepath"; case .loft: "trapezoid.and.line.vertical"
        case .primitive: "cube"; case .hole: "circle.circle"; case .thread: "bolt"; case .fillet: "rectangle.roundedtop"; case .chamfer: "octagon"; case .shell: "square.dashed.inset.filled"; case .draft: "trapezoid.and.line.horizontal"
        case .offsetFace: "arrow.up.and.down.square"; case .deleteFace: "eraser"; case .pattern: "square.grid.3x3"; case .combine: "square.on.square"; case .split: "square.split.1x2"; case .move: "arrow.up.and.down.and.arrow.left.and.right"; case .removeBody: "trash"; case .importFile: "square.and.arrow.down"
        }
    }
    var canEdit: Bool { switch kind { case .removeBody, .importFile: false; default: true } }
}

struct TimelineBar: View {
    @ObservedObject var w: Workspace
    @State private var renaming: Feature?
    @State private var name = ""
    var body: some View {
        let f = w.design.features, m = w.design.marker ?? f.count
        if !f.isEmpty {
            ScrollViewReader { r in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(f.enumerated()), id: \.element.id) { i, q in
                            if i == m { marker }
                            Menu {
                                if let e = w.errors[q.id] { Text(e) }
                                if q.canEdit { Button("Edit", systemImage: "pencil") { w.edit(q.id) } }
                                if q.isSketch { Button(w.design.hiddenSketches.contains(q.id) ? "Show Sketch" : "Hide Sketch", systemImage: "eye") { w.change { $0.hiddenSketches.formSymmetricDifference([q.id]) } } }
                                Button("Rename", systemImage: "character.cursor.ibeam") { name = q.name; renaming = q }
                                Button(q.suppressed ? "Turn On" : "Turn Off", systemImage: "power") { w.change { $0.features[i].suppressed.toggle() } }
                                Button("Go Back to Here", systemImage: "backward.end") { w.change { $0.marker = i + 1 == f.count ? nil : i + 1 } }
                                Button("Delete", systemImage: "trash", role: .destructive) { w.delete(q.id) }
                            } label: {
                                Image(systemName: q.icon).font(.system(size: 16)).frame(width: 38, height: 34)
                                    .background(w.errors[q.id] != nil ? Color.red.opacity(0.35) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8)).opacity(q.suppressed || i >= m ? 0.35 : 1)
                            }.foregroundStyle(.primary).accessibilityLabel(q.name + (w.errors[q.id] != nil ? ", has a problem" : ""))
                        }
                        if m == f.count { marker }
                    }.padding(.horizontal, 10).padding(.vertical, 5)
                }.background(.ultraThinMaterial).onChange(of: f.count) { _, _ in withAnimation { r.scrollTo("marker", anchor: .trailing) } }
            }
            .alert("Rename Step", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { if let q = renaming, !name.isEmpty { let n = name; w.change { d in if let i = d.features.firstIndex(where: { $0.id == q.id }) { d.features[i].name = n } } } }
            }
        }
    }
    private var marker: some View {
        Button { w.change { $0.marker = nil } } label: { RoundedRectangle(cornerRadius: 2).fill(.orange).frame(width: 4, height: 34).padding(.horizontal, 5) }.id("marker").accessibilityLabel("Timeline marker. Activate to go to the end")
    }
}
