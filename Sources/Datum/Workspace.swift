import DatumCore
import SwiftUI

/// Something picked in the 3D view.
struct Pick: Hashable {
    enum Item: Hashable { case face(Int), edge(Int), vertex(Int), body, region(UUID, Int), plane(UUID), origin(PlaneRef), sketchLine(UUID, Int) }
    var body: String = ""
    var item: Item
}

/// What the 3D view shows for one body.
struct BodyView: Identifiable, @unchecked Sendable {
    var id: String
    var shape: Shape
    var display: Shape.Display
    var lo: SIMD3<Float>, hi: SIMD3<Float>
}
/// A visible body or scan and its outer size.
struct Piece: Identifiable { var id: String; var name: String; var extent: Extent; var scan: UUID? }
struct RegionView: @unchecked Sendable { var sketch: UUID; var index: Int; var display: Shape.Display }

/// One open design: its timeline, the solids it makes, the selection and the tool in use.
@MainActor final class Workspace: ObservableObject {
    let url: URL
    @Published private(set) var design: Design
    @Published private(set) var state = ModelState()
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var env = Evaluator()
    @Published private(set) var bodies: [BodyView] = []
    @Published private(set) var regions: [RegionView] = []
    @Published private(set) var meshes: [UUID: TriMesh] = [:]
    @Published private(set) var working = false
    @Published var selection: [Pick] = []
    @Published var editing: Editing?
    @Published var sketching: UUID?
    @Published var problem: String?
    @Published var wasCrashed = false
    /// Hides everything above this plane.
    @Published var section: Frame?
    @Published var stress: StressView?
    @Published var toolpath: Milling?
    @Published var fit = 0
    let camera = Camera()

    /// A step whose settings are open. `isNew` steps go away on Cancel.
    struct Editing: Equatable { var id: UUID; var isNew: Bool; var before: Design; var field: Field? }
    /// The input that taps in the 3D view go to.
    enum Field: Equatable { case profiles, axis, axis2, path, edges, faces, toFace, plane, plane2, bodies, tools, target, spots, face, features
        var showsBefore: Bool { ![.profiles, .path, .axis].contains(self) }
    }
    struct StressView { var study: StressStudy; var body: String; var exaggerate: Double }

    private let builder: Builder
    private let queue = DispatchQueue(label: "datum.kernel", qos: .userInitiated)
    private var past: [Design] = [], future: [Design] = []
    private var pending = false, running = false
    private var shown: [ObjectIdentifier: BodyView] = [:]
    var files: URL { url.appendingPathComponent("files", isDirectory: true) }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    private var flag: URL { url.appendingPathComponent(".rebuilding") }

    init(_ u: URL) throws {
        url = u
        var d = try Store.load(u)
        d.name = u.deletingPathExtension().lastPathComponent
        design = d
        builder = Builder(files: u.appendingPathComponent("files"))
        // The kernel is C++ and can crash on rare shapes. If it did last time, stop before the last step.
        if FileManager.default.fileExists(atPath: flag.path) {
            wasCrashed = true
            if !design.features.isEmpty { design.marker = max(0, (design.marker ?? design.features.count) - 1) }
        }
        loadMeshes()
        rebuild(fitting: true)
    }

    // MARK: Changing the design

    /// Applies a change with undo. Changes made while a step is open become one undo step when it closes.
    func change(_ f: (inout Design) -> Void) {
        var d = design
        f(&d)
        guard d != design else { return }
        if editing == nil && sketching == nil { past.append(design); if past.count > 100 { past.removeFirst() }; future = [] }
        design = d
        save(); rebuild()
    }
    func undo() { guard editing == nil, sketching == nil, let d = past.popLast() else { return }; future.append(design); design = d; selection = []; loadMeshes(); save(); rebuild() }
    func redo() { guard editing == nil, sketching == nil, let d = future.popLast() else { return }; past.append(design); design = d; selection = []; loadMeshes(); save(); rebuild() }
    private func remember(_ d: Design) { guard d != design else { return }; past.append(d); future = [] }
    func save() { do { try Store.save(design, url) } catch { problem = "The design couldn't be saved: \(error.localizedDescription)" } }

    func add(_ name: String, _ k: Feature.Kind, field: Field?) {
        guard editing == nil else { return }
        let before = design
        let n = design.features.filter { $0.name.hasPrefix(name) }.count + 1
        let f = Feature(name: "\(name) \(n)", kind: k)
        editing = Editing(id: f.id, isNew: true, before: before, field: field)
        change { d in let at = d.marker ?? d.features.count; d.features.insert(f, at: at); if d.marker != nil { d.marker = at + 1 } }
        selection = []
    }
    func edit(_ id: UUID) {
        guard editing == nil, sketching == nil, let i = design.features.firstIndex(where: { $0.id == id }) else { return }
        if design.features[i].isSketch { startSketch(id, isNew: false); return }
        editing = Editing(id: id, isNew: false, before: design, field: nil)
        // Show the model as it was at this step, with the step's own result as a preview.
        if design.marker != i + 1 { change { $0.marker = i + 1 } }
        selection = []
    }
    func finish(keep: Bool) {
        guard let e = editing else { return }
        editing = nil; selection = []
        if keep {
            if !e.isNew { design.marker = e.before.marker }
            remember(e.before)
        } else { design = e.before }
        save(); rebuild()
    }
    func setField(_ f: Field?) { guard editing != nil, editing!.field != f else { return }; editing!.field = f; highlight(); rebuild() }
    /// Marks what the open step already uses.
    func highlight() {
        guard let f = current, let field = editing?.field else { if editing != nil { selection = [] }; return }
        func profiles(_ l: [ProfileRef]) -> [Pick] {
            l.compactMap { p in
                switch p {
                case .face(let r): return pick(r)
                case .area(let id, let curves, let at):
                    guard let k = state.sketches[id], let g = k.regions, let i = Builder.match(g, curves, k.frame.to3D(at)) else { return nil }
                    return Pick(item: .region(id, i))
                }
            }
        }
        func bodies(_ l: [String]) -> [Pick] { l.map { Pick(body: $0, item: .body) } }
        switch (f.kind, field) {
        case (.extrude(let k), .profiles): selection = profiles(k.profiles)
        case (.extrude(let k), .toFace): selection = k.to.flatMap(pick).map { [$0] } ?? []
        case (.revolve(let k), .profiles): selection = profiles(k.profiles)
        case (.sweep(let k), .profiles): selection = profiles(k.profiles)
        case (.loft(let k), .profiles): selection = profiles(k.profiles)
        case (.fillet(let k), _), (.chamfer(let k), _): selection = k.edges.compactMap(pick)
        case (.shell(let k), .faces), (.draft(let k), .faces), (.offsetFace(let k), .faces), (.deleteFace(let k), .faces): selection = k.faces.compactMap(pick)
        case (.thread(let k), _): selection = k.face.flatMap(pick).map { [$0] } ?? []
        case (.pattern(let k), .bodies): selection = bodies(k.bodies)
        case (.combine(let k), .target): selection = bodies(k.target.map { [$0] } ?? [])
        case (.combine(let k), .tools): selection = bodies(k.tools)
        case (.split(let k), .bodies): selection = bodies(k.bodies)
        case (.move(let k), .bodies): selection = bodies(k.bodies)
        default: selection = []
        }
    }
    var current: Feature? { editing.flatMap { design.feature($0.id) } }
    func update(_ id: UUID, _ k: Feature.Kind) { change { d in if let i = d.features.firstIndex(where: { $0.id == id }) { d.features[i].kind = k } } }

    private var sketchBefore: Design?
    @Published private(set) var sketchIsNew = false
    func startSketch(_ id: UUID, isNew: Bool, before: Design? = nil) {
        guard let i = design.features.firstIndex(where: { $0.id == id }) else { return }
        sketchBefore = before ?? design; sketchIsNew = isNew
        sketching = id; selection = []
        if design.marker != i + 1 { change { $0.marker = i + 1 } }
    }
    func newSketch(on p: PlaneRef) {
        guard sketching == nil, editing == nil else { return }
        let before = design, n = design.features.filter(\.isSketch).count + 1
        let f = Feature(name: "Sketch \(n)", kind: .sketch(SketchFeature(plane: p)))
        sketching = f.id
        change { d in let at = d.marker ?? d.features.count; d.features.insert(f, at: at); if d.marker != nil { d.marker = at + 1 } }
        startSketch(f.id, isNew: true, before: before)
    }
    func finishSketch(_ s: Sketch) {
        guard let id = sketching, let b = sketchBefore else { return }
        sketching = nil; sketchBefore = nil
        if let i = design.features.firstIndex(where: { $0.id == id }), case .sketch(var k) = design.features[i].kind { k.sketch = s; design.features[i].kind = .sketch(k) }
        if s.curves.isEmpty && s.texts.isEmpty && s.points.count < 2 && sketchIsNew { design = b; save(); rebuild(); return }
        // New steps go before the marker, so an earlier marker moves along by one.
        design.marker = b.marker.map { sketchIsNew ? $0 + 1 : $0 }
        remember(b); save(); rebuild()
    }

    func delete(_ id: UUID) { change { d in guard let i = d.features.firstIndex(where: { $0.id == id }) else { return }; d.features.remove(at: i); if let m = d.marker, m > i { d.marker = m - 1 } } }
    func style(_ body: String) -> BodyStyle { design.styles[body] ?? BodyStyle() }
    func name(_ body: String) -> String {
        if let n = design.styles[body]?.name { return n }
        return "Body \((state.bodies.firstIndex { $0.id == body } ?? 0) + 1)"
    }
    func restyle(_ body: String, _ f: (inout BodyStyle) -> Void) { change { d in var s = d.styles[body] ?? BodyStyle(); f(&s); d.styles[body] = s } }
    var visible: [Body] { state.bodies.filter { !style($0.id).hidden } }

    // MARK: Sizes

    private var scanSizes: [UUID: Extent] = [:]
    /// Everything visible, with its size.
    var pieces: [Piece] {
        let solids = bodies.filter { !style($0.id).hidden && $0.lo != $0.hi }.map { Piece(id: $0.id, name: name($0.id), extent: Extent(lo: Finger.f($0.lo), hi: Finger.f($0.hi))) }
        let scans = design.meshes.filter { !$0.hidden }.compactMap { m -> Piece? in
            if scanSizes[m.id] == nil, let q = meshes[m.id] { scanSizes[m.id] = Extent(m.transform == .identity ? q : q.applying(m.transform)) }
            return scanSizes[m.id].map { Piece(id: m.id.uuidString, name: m.name, extent: $0, scan: m.id) }
        }
        return solids + scans
    }
    /// The bodies something is selected on, or else everything visible.
    var focus: (name: String, extent: Extent)? {
        let all = pieces, on = Set(selection.map(\.body)), some = all.filter { on.contains($0.id) }, l = some.isEmpty ? all : some
        guard let e = Extent.around(l.map(\.extent)) else { return nil }
        return (l.count == 1 && all.count > 1 ? l[0].name : l.count < all.count ? "\(l.count) bodies" : design.name, e)
    }
    static let sizeChanged = Notification.Name("datum.size")
    /// Keeps the size next to the design, so the home screen can show it without rebuilding.
    private func noteSize() {
        guard editing == nil, sketching == nil, !pending, design.meshes.allSatisfy({ $0.hidden || meshes[$0.id] != nil }) else { return }
        let u = url.appendingPathComponent(Store.sizeFile), old = try? Data(contentsOf: u)
        if let e = Extent.around(pieces.map(\.extent)) {
            let k = JSONEncoder(); k.outputFormatting = .sortedKeys
            guard let d = try? k.encode(Store.Size(extent: e, unit: design.unit)), d != old else { return }
            try? d.write(to: u, options: .atomic)
        } else if old != nil { try? FileManager.default.removeItem(at: u) } else { return }
        NotificationCenter.default.post(name: Self.sizeChanged, object: nil)
    }

    // MARK: Rebuilding

    func rebuild(fitting: Bool = false) {
        if running { pending = true; return }
        running = true; working = true
        var shownDesign = design
        // While edges or faces are being picked, show the model as it was before this step.
        if let e = editing, let f = e.field, f.showsBefore, let i = shownDesign.features.firstIndex(where: { $0.id == e.id }) { shownDesign.features[i].suppressed = true }
        let d = shownDesign, b = builder, old = shown, mark = flag
        queue.async {
            try? Data().write(to: mark)
            let r = b.rebuild(d)
            var views: [BodyView] = []
            for q in r.state.bodies {
                if var v = old[ObjectIdentifier(q.shape)] { v.id = q.id; views.append(v); continue }
                let (lo, hi) = q.shape.bounds ?? (.zero, .zero)
                guard let m = try? q.shape.display(linear: max(0.005, min(0.5, (hi - lo).length / 1500))) else { continue }
                views.append(BodyView(id: q.id, shape: q.shape, display: m, lo: SIMD3(Float(lo.x), Float(lo.y), Float(lo.z)), hi: SIMD3(Float(hi.x), Float(hi.y), Float(hi.z))))
            }
            var areas: [RegionView] = []
            for (id, s) in r.state.sketches { if let g = s.regions { for i in g.items.indices.prefix(400) { if let m = try? g.body(i).display(linear: 0.1) { areas.append(RegionView(sketch: id, index: i, display: m)) } } } }
            try? FileManager.default.removeItem(at: mark)
            let v = views, a = areas
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.running = false
                self.state = r.state; self.errors = r.errors; self.env = r.env; self.bodies = v; self.regions = a
                self.shown = Dictionary(v.map { (ObjectIdentifier($0.shape), $0) }, uniquingKeysWith: { a, _ in a })
                self.selection.removeAll { !self.exists($0) }
                if self.stress != nil, !v.contains(where: { $0.id == self.stress!.body }) { self.stress = nil }
                if self.editing != nil { self.highlight() }
                if fitting { self.fit += 1 }
                if self.pending { self.pending = false; self.rebuild() } else { self.working = false; self.noteSize() }
            } }
        }
    }
    private func exists(_ p: Pick) -> Bool {
        switch p.item {
        case .face(let i): (state.body(p.body)?.faceCount ?? 0) > i
        case .edge(let i): (state.body(p.body)?.edgeCount ?? 0) > i
        case .vertex(let i): (state.body(p.body)?.vertexCount ?? 0) > i
        case .body: state.body(p.body) != nil
        case .region(let s, let i): (state.sketches[s]?.regions?.items.count ?? 0) > i
        case .plane(let id): state.planes[id] != nil
        case .origin: true
        case .sketchLine(let s, let c): state.sketches[s]?.sketch.curve(c) != nil
        }
    }
    /// Runs kernel work off the main thread, in turn with rebuilding.
    func offMain<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in queue.async { c.resume(with: Swift.Result { try f() }) } }
    }

    // MARK: Meshes

    func loadMeshes() {
        let have = Set(meshes.keys), want = design.meshes.filter { !have.contains($0.id) }, dir = files
        for m in want {
            Task.detached(priority: .userInitiated) {
                let r = Swift.Result { try TriMesh.read(dir.appendingPathComponent(m.file)) }
                await MainActor.run { switch r { case .success(let q): self.meshes[m.id] = q; if self.bodies.isEmpty { self.fit += 1 }; if !self.running { self.noteSize() }; case .failure(let e): self.problem = "\(m.name): \(e.localizedDescription)" } }
            }
        }
    }
    func addMesh(_ m: TriMesh, name: String) throws {
        let n = "\(Store.clean(name))-\(UUID().uuidString.prefix(6)).ply"
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try m.ply().write(to: files.appendingPathComponent(n))
        let item = MeshItem(name: name, file: n)
        meshes[item.id] = m
        change { $0.meshes.append(item) }
        fit += 1
    }
    /// Swaps in an edited mesh under a new file, so undo can bring the old one back.
    func replaceMesh(_ id: UUID, with m: TriMesh) throws {
        guard let i = design.meshes.firstIndex(where: { $0.id == id }) else { return }
        let old = design.meshes[i], n = "\(Store.clean(old.name))-\(UUID().uuidString.prefix(6)).ply"
        try m.ply().write(to: files.appendingPathComponent(n))
        var item = MeshItem(name: old.name, file: n); item.transform = old.transform
        meshes[item.id] = m
        change { $0.meshes[i] = item }
    }

    // MARK: Selection to references

    func ref(_ p: Pick) -> Ref? {
        guard let s = state.body(p.body) else { return nil }
        switch p.item { case .face(let i): return s.ref(.face, i, body: p.body); case .edge(let i): return s.ref(.edge, i, body: p.body); case .vertex(let i): return s.ref(.vertex, i, body: p.body); default: return nil }
    }
    func pick(_ r: Ref) -> Pick? {
        guard let (b, i) = Builder.find(r, in: state) else { return nil }
        return Pick(body: state.bodies[b].id, item: r.part == .face ? .face(i) : r.part == .edge ? .edge(i) : r.part == .vertex ? .vertex(i) : .body)
    }
    func profile(_ p: Pick) -> ProfileRef? {
        switch p.item {
        case .region(let s, let i):
            guard let k = state.sketches[s], let r = k.regions?.items[i] else { return nil }
            return .area(sketch: s, curves: r.curves, point: k.frame.to2D(r.point))
        case .face(let i): return state.body(p.body)?.face(i)?.kind == .plane ? ref(p).map { .face($0) } : nil
        default: return nil
        }
    }
    func plane(_ p: Pick) -> PlaneRef? {
        switch p.item {
        case .origin(let r): return r
        case .plane(let id): return .feature(id)
        case .face(let i): return state.body(p.body)?.face(i)?.kind == .plane ? ref(p).map { .face($0) } : nil
        case .region(let s, _): return .feature(s)
        default: return nil
        }
    }
    func axis(_ p: Pick) -> AxisRef? {
        switch p.item {
        case .edge(let i): guard let k = state.body(p.body)?.edge(i)?.kind, k != .spline else { return nil }; return ref(p).map { .edge($0) }
        case .face(let i): guard let k = state.body(p.body)?.face(i)?.kind, k != .other else { return nil }; return ref(p).map { .face($0) }
        case .sketchLine(let s, let c): return .line(sketch: s, curve: c)
        default: return nil
        }
    }
    func text(_ mm: Double, unit: Bool = true) -> String {
        let v = mm / design.unit.mm, s = String(format: design.unit == .inch || design.unit == .ft || design.unit == .m ? "%.4f" : "%.3f", v)
        let t = s.contains(".") ? s.replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) : s
        return (t == "-0" ? "0" : t) + (unit ? " \(design.unit.rawValue)" : "")
    }
}

/// SwiftUI has a Shape of its own; here the name means a solid.
typealias Shape = DatumCore.Shape
