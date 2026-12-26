import DatumCore
import QuickLook
import _QuickLook_SwiftUI
import SceneKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: Browser

struct BrowserView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: (String, Bool)?
    @State private var name = ""
    @State private var mesh: MeshItem?
    var body: some View {
        NavigationStack {
            GlassList {
                Section("Bodies") {
                    if w.state.bodies.isEmpty { Text("Nothing solid yet").foregroundStyle(.secondary) }
                    ForEach(w.state.bodies) { b in
                        HStack {
                            let c = w.style(b.id).look.rgb
                            Circle().fill(Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z))).frame(width: 14, height: 14)
                            Button(w.name(b.id)) { w.selection = [Pick(body: b.id, item: .body)]; dismiss() }.foregroundStyle(.primary)
                            Spacer()
                            eye(w.style(b.id).hidden) { w.restyle(b.id) { $0.hidden.toggle() } }
                        }.swipeActions { Button("Rename") { name = w.name(b.id); renaming = (b.id, true) } }
                    }
                }
                Section("Sketches") {
                    ForEach(w.design.features.filter(\.isSketch)) { s in
                        HStack {
                            Button(s.name) { dismiss(); w.edit(s.id) }.foregroundStyle(.primary)
                            if let k = w.state.sketches[s.id], k.report.freedom == 0, k.report.solved { Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Fully defined") }
                            Spacer()
                            if let k = w.state.sketches[s.id] { ShareLink(item: ExportFile(name: "\(s.name).dxf", data: Data(k.sketch.dxf().utf8)), preview: SharePreview("\(s.name).dxf")) { Image(systemName: "square.and.arrow.up") }.buttonStyle(.borderless) }
                            eye(w.design.hiddenSketches.contains(s.id)) { w.change { $0.hiddenSketches.formSymmetricDifference([s.id]) } }
                        }
                    }
                }
                if !w.design.meshes.isEmpty {
                    Section("Scans and Meshes") {
                        ForEach(w.design.meshes) { m in
                            HStack {
                                Button { mesh = m } label: { VStack(alignment: .leading) { Text(m.name); Text("\(w.meshes[m.id]?.triangleCount ?? 0) triangles").font(.caption).foregroundStyle(.secondary) } }.foregroundStyle(.primary)
                                Spacer()
                                eye(m.hidden) { w.change { d in if let i = d.meshes.firstIndex(where: { $0.id == m.id }) { d.meshes[i].hidden.toggle() } } }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Browser").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            .navigationDestination(item: $mesh) { MeshView(w: w, id: $0.id, close: { dismiss() }) }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) { TextField("Name", text: $name); Button("Cancel", role: .cancel) {}; Button("Rename") { if let r = renaming, !name.isEmpty { let n = name; w.restyle(r.0) { $0.name = n } } } }
        }
    }
    private func eye(_ hidden: Bool, _ f: @escaping () -> Void) -> some View { Button(action: f) { Image(systemName: hidden ? "eye.slash" : "eye") }.buttonStyle(.borderless).foregroundStyle(hidden ? .secondary : .primary).accessibilityLabel(hidden ? "Show" : "Hide") }
}

/// Clean-up for scans, and the way from a scan to a solid.
struct MeshView: View {
    @ObservedObject var w: Workspace
    @State var id: UUID
    var close: () -> Void
    @State private var busy = false
    @State private var message: String?
    @State private var share = 25.0
    @State private var height = 0.0
    @State private var known = ""
    @State private var crop = 0.0
    private var item: MeshItem? { w.design.meshes.first { $0.id == id } }
    private var mesh: TriMesh? { w.meshes[id] }
    var body: some View {
        GlassList {
            if let m = mesh {
                let b = m.bounds, d = b.1 - b.0
                Section {
                    if let e = Extent(m) { SizeRows(name: item?.name ?? "Scan", extent: e, unit: w.design.unit) }
                    LabeledContent("Triangles", value: "\(m.triangleCount)")
                    if let t = message { Text(t).font(.footnote).foregroundStyle(.orange) }
                }
                Section {
                    act("Remove Table or Floor", "square.3.layers.3d.bottom.filled") { q in
                        let (a, b) = q.bounds, tol = simd_length(b - a) * 0.006
                        guard let p = q.mainPlane(tolerance: tol), p.share > 0.08 else { throw Failure("No flat surface was found under the scan") }
                        // Stand the object on its former table, then cut just above it.
                        let up = Vec3(0, 0, 1), ax = DatumCore.cross(p.frame.z, up), an = acos(max(-1, min(1, DatumCore.dot(p.frame.z, up))))
                        let t = Transform.move(p.frame.o * -1).then(ax.length > 1e-9 ? .rotate(an, about: .zero, ax) : an > 1 ? .rotate(.pi, about: .zero, Vec3(1, 0, 0)) : .identity)
                        return q.applying(t).cropped(above: Frame(o: Vec3(0, 0, Double(tol) * 1.2))).keepingLargeParts(0.1).centred()
                    }
                    act("Close All Holes", "bandage") { $0.welded(1e-3).keepingLargeParts(0.02).fillingHoles() }
                    act("Keep Only the Biggest Part", "scope") { $0.keepingLargeParts(0.999) }
                    act("Smooth", "wand.and.stars") { $0.smoothed(3) }
                    VStack(alignment: .leading) { Slider(value: $share, in: 2...90) { Text("Triangles to keep") }; HStack { let s = share; act("Simplify to \(Int(s))%", "triangle") { $0.simplified(to: max(200, Int(Double($0.triangleCount) * s / 100))) } } }
                } header: { Text("Clean Up") }
                Section("Place") {
                    HStack { ForEach([("X", Vec3(1, 0, 0)), ("Y", Vec3(0, 1, 0)), ("Z", Vec3(0, 0, 1))], id: \.0) { n, a in Button("Turn \(n)") { run { $0.applying(.rotate(.pi / 2, about: .zero, a)).centred() } }.buttonStyle(.bordered) } }
                    act("Center on the Origin", "dot.scope") { $0.centred() }
                    HStack { Text("True height"); TextField(w.text(Double(d.z), unit: false), text: $known).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation); Button("Scale") { guard let v = try? w.env.value(known), v > 0 else { message = "Enter the measured height."; return }; let k = v / Double(d.z); run { $0.applying(.scale(k, about: .zero)) }; known = "" }.buttonStyle(.bordered) }
                    HStack { Text("Cut off the bottom"); Slider(value: $crop, in: 0...max(0.1, Double(d.z) * 0.95)); Text(w.text(crop)).font(.footnote.monospacedDigit()); Button("Cut") { let h = Double(b.0.z) + crop; run { $0.cropped(above: Frame(o: Vec3(0, 0, h))) }; crop = 0 }.buttonStyle(.bordered) }
                }
                Section {
                    Button { solid(m) } label: { Label("Make a Solid Body", systemImage: "cube") }
                } footer: { Text("The scan becomes a body you can cut, join and measure like any other. It is closed and simplified to about 6,000 triangles first. The scan itself stays.") }
                Section("Export") {
                    ForEach(["stl", "obj", "ply"], id: \.self) { e in ShareLink(item: ExportFile(name: "\(item?.name ?? "Scan").\(e)", make: { e == "stl" ? m.stl() : e == "obj" ? m.obj() : m.ply() }), preview: SharePreview("\(item?.name ?? "Scan").\(e)")) { Label(e.uppercased(), systemImage: "square.and.arrow.up") } }
                    if let f = item?.file, case let u = w.files.appendingPathComponent(f).deletingPathExtension().appendingPathExtension("usdz"), FileManager.default.fileExists(atPath: u.path) { ShareLink("USDZ with textures", item: u) }
                }
                Section { Button("Delete Scan", systemImage: "trash", role: .destructive) { let i = id; w.change { $0.meshes.removeAll { $0.id == i } }; close() } }
            } else { ProgressView() }
        }.disabled(busy).overlay { if busy { ProgressView().controlSize(.large) } }.navigationTitle(item?.name ?? "Scan")
    }
    private func act(_ t: String, _ i: String, _ f: @escaping @Sendable (TriMesh) throws -> TriMesh) -> some View { Button { run(f) } label: { Label(t, systemImage: i) } }
    private func run(_ f: @escaping @Sendable (TriMesh) throws -> TriMesh) {
        guard let m = mesh, let at = w.design.meshes.firstIndex(where: { $0.id == id }) else { return }
        busy = true; message = nil
        Task {
            do {
                let q = try await Task.detached(priority: .userInitiated) { try f(m) }.value
                guard !q.triangles.isEmpty else { throw Failure("Nothing would be left") }
                try w.replaceMesh(id, with: q); id = w.design.meshes[at].id
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
    private func solid(_ m: TriMesh) {
        busy = true; message = nil
        let n = item?.name ?? "Scan", dir = w.files
        Task {
            do {
                let f = "\(Store.clean(n))-solid-\(UUID().uuidString.prefix(6)).stl"
                try await Task.detached(priority: .userInitiated) {
                    let q = m.welded(1e-3).keepingLargeParts(0.05).fillingHoles().simplified(to: 6000)
                    guard q.isClosed else { throw Failure("The scan can't be closed. Try Smooth or Simplify first.") }
                    try q.stl().write(to: dir.appendingPathComponent(f))
                }.value
                w.change { d in d.features.insert(Feature(name: n, kind: .importFile(ImportFeature(file: f, isMesh: true))), at: d.marker ?? d.features.count); if let k = d.marker { d.marker = k + 1 }; if let i = d.meshes.firstIndex(where: { $0.id == id }) { d.meshes[i].hidden = true } }
                close()
            } catch { message = error.localizedDescription }
            busy = false
        }
    }
}
extension TriMesh {
    func centred() -> TriMesh { let (a, b) = bounds, o = SIMD3((a.x + b.x) / 2, (a.y + b.y) / 2, a.z); var m = self; m.positions = positions.map { $0 - o }; return m }
}

// MARK: Parameters and settings

struct ParametersView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var expr = ""
    @State private var wrong: String?
    var body: some View {
        NavigationStack {
            GlassList {
                Section {
                    ForEach(w.design.parameters) { p in
                        HStack {
                            Text(p.name).font(.body.monospaced())
                            Spacer()
                            CommitField(text: p.expr) { t in w.change { d in if let i = d.parameters.firstIndex(where: { $0.id == p.id }) { d.parameters[i].expr = t } } }.frame(maxWidth: 140)
                            if let e = w.env.problems[p.name] { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityLabel(e) } else if let v = w.env.values[p.name] { Text(w.text(v)).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }.onDelete { i in w.change { $0.parameters.remove(atOffsets: i) } }
                    HStack {
                        TextField("New name", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never).font(.body.monospaced())
                        TextField("Value", text: $expr).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never).frame(maxWidth: 130)
                        Button("Add", action: add).disabled(name.isEmpty || expr.isEmpty)
                    }
                    if let e = wrong { Text(e).font(.footnote).foregroundStyle(.red) }
                } footer: { Text("Use these names in any size, for example “width / 2 + 3 mm”. Works with sqrt, sin, cos, tan, min, max, round and pi.") }
            }.navigationTitle("Parameters").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
    private func add() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard Evaluator.validName(n) else { wrong = "Names start with a letter and use only letters, numbers and _. Units and functions can't be names."; return }
        guard !w.design.parameters.contains(where: { $0.name == n }) else { wrong = "There is already a parameter called “\(n)”."; return }
        do { _ = try w.env.value(expr); w.change { $0.parameters.append(Parameter(name: n, expr: expr)) }; name = ""; expr = ""; wrong = nil } catch { wrong = error.localizedDescription }
    }
}
struct CommitField: View {
    let text: String; let done: (String) -> Void
    @State private var draft: String?
    @FocusState private var on: Bool
    var body: some View {
        TextField("", text: Binding(get: { draft ?? text }, set: { draft = $0 })).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never).focused($on)
            .onSubmit(commit).onChange(of: on) { _, f in if !f { commit() } }.onDisappear(perform: commit)
    }
    private func commit() { if let d = draft, d != text { done(d) }; draft = nil }
}
struct DesignSettings: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            GlassForm {
                Picker("Units", selection: Binding(get: { w.design.unit }, set: { u in w.change { $0.unit = u }; UserDefaults.standard.set(u.rawValue, forKey: "unit") })) { ForEach(LengthUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                Section { Text("Sizes written without a unit are read in the new unit. Write “10 mm” or “1 in” to keep a size the same in any unit.").font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("Design Settings").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
}

// MARK: Looks

struct LookView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    private var ids: [String] { let s = Set(w.selection.map(\.body)).filter { !$0.isEmpty }; return s.isEmpty ? w.visible.map(\.id) : s.sorted() }
    private static let colors: [(String, SIMD3<Float>, Float, Float)] = [("Grey", SIMD3(0.62, 0.66, 0.71), 0.1, 0.55), ("White", SIMD3(0.94, 0.94, 0.93), 0, 0.6), ("Black", SIMD3(0.12, 0.12, 0.13), 0, 0.5), ("Red", SIMD3(0.8, 0.15, 0.13), 0, 0.45), ("Orange", SIMD3(0.95, 0.48, 0.1), 0, 0.45), ("Yellow", SIMD3(0.96, 0.8, 0.2), 0, 0.45), ("Green", SIMD3(0.2, 0.6, 0.3), 0, 0.45), ("Blue", SIMD3(0.15, 0.4, 0.82), 0, 0.45), ("Steel", SIMD3(0.7, 0.72, 0.74), 0.9, 0.25), ("Brass", SIMD3(0.83, 0.68, 0.33), 0.9, 0.25), ("Copper", SIMD3(0.8, 0.5, 0.35), 0.9, 0.25), ("Wood", SIMD3(0.72, 0.53, 0.34), 0, 0.8)]
    private func set(_ f: @escaping (inout BodyStyle) -> Void) { let l = ids; w.change { d in for i in l { var s = d.styles[i] ?? BodyStyle(); f(&s); d.styles[i] = s } } }
    var body: some View {
        NavigationStack {
            GlassForm {
                Section(ids.count == 1 ? w.name(ids[0]) : "\(ids.count) bodies") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 46))], spacing: 12) {
                        ForEach(Self.colors, id: \.0) { c in Button { set { $0.look = Appearance(rgb: c.1, metal: c.2, rough: c.3, opacity: $0.look.opacity) } } label: { Circle().fill(Color(red: Double(c.1.x), green: Double(c.1.y), blue: Double(c.1.z))).frame(width: 40, height: 40).overlay(Circle().stroke(.gray.opacity(0.4))) }.buttonStyle(.plain).accessibilityLabel(c.0) }
                    }.padding(.vertical, 4)
                    if let i = ids.first {
                        ColorPicker("Other color", selection: Binding(get: { let c = w.style(i).look.rgb; return Color(red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }, set: { c in var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0; UIColor(c).getRed(&r, green: &g, blue: &b, alpha: nil); set { $0.look.rgb = SIMD3(Float(r), Float(g), Float(b)) } }), supportsOpacity: false)
                        Toggle("See-through", isOn: Binding(get: { w.style(i).look.opacity < 1 }, set: { v in set { $0.look.opacity = v ? 0.35 : 1 } }))
                        Picker("Material", selection: Binding(get: { w.style(i).material }, set: { v in set { $0.material = v } })) { ForEach(Material.all) { Text($0.id).tag($0.id) } }
                        let kg = ids.reduce(0.0) { $0 + (w.state.body($1)?.mass()?.volume ?? 0) * Material.named(w.style($1).material).density / 1000 }
                        LabeledContent("Weight", value: kg >= 1000 ? String(format: "%.2f kg", kg / 1000) : String(format: "%.1f g", kg))
                    }
                }
            }.navigationTitle("Material and Color").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
}

// MARK: Measuring

struct MeasureView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    private func part(_ p: Pick) -> (Shape, Shape.Part, Int)? { guard let s = w.state.body(p.body) else { return nil }; switch p.item { case .face(let i): return (s, .face, i); case .edge(let i): return (s, .edge, i); case .vertex(let i): return (s, .vertex, i); case .body: return (s, .body, 0); default: return nil } }
    private func dir(_ p: Pick) -> Vec3? { guard let s = w.state.body(p.body) else { return nil }; switch p.item { case .face(let i): guard let f = s.face(i) else { return nil }; return f.kind == .plane ? f.normal : f.kind == .other ? nil : f.axisD; case .edge(let i): return s.edge(i).flatMap { $0.kind == .line ? $0.dir : nil }; default: return nil } }
    private func area(_ v: Double) -> String { String(format: "%.5g", v / pow(w.design.unit.mm, 2)) + " \(w.design.unit.rawValue)²" }
    private func point(_ p: Vec3) -> String { "\(w.text(p.x, unit: false)), \(w.text(p.y, unit: false)), \(w.text(p.z, unit: false))" }
    var body: some View {
        NavigationStack {
            GlassList {
                if w.selection.isEmpty { Text("Tap one or two faces, edges or corners in the model.").foregroundStyle(.secondary) }
                if w.selection.count == 2, let a = part(w.selection[0]), let b = part(w.selection[1]) {
                    Section("Between") {
                        if let d = Shape.distance(a.0, a.1, a.2, b.0, b.1, b.2) { LabeledContent("Shortest distance", value: w.text(d.0)); let v = d.2 - d.1; LabeledContent("X, Y, Z", value: point(Vec3(abs(v.x), abs(v.y), abs(v.z)))) }
                        if let u = dir(w.selection[0]), let v = dir(w.selection[1]) { let k = acos(max(-1, min(1, abs(DatumCore.dot(u, v))))) * 180 / .pi; LabeledContent("Angle", value: String(format: "%.2f°", mixed ? 90 - k : k)) }
                        if let p = centre(w.selection[0]), let q = centre(w.selection[1]) { LabeledContent("Center to center", value: w.text((p - q).length)) }
                    }
                }
                ForEach(Array(w.selection.enumerated()), id: \.offset) { _, p in
                    if let s = w.state.body(p.body) { Section(w.name(p.body)) {
                        switch p.item {
                        case .face(let i): if let f = s.face(i) { LabeledContent("Area", value: area(f.area)); if f.kind == .cylinder || f.kind == .sphere { LabeledContent("Diameter", value: w.text(f.radius * 2)) } }
                        case .edge(let i): if let e = s.edge(i) { LabeledContent("Length", value: w.text(e.length)); if e.kind == .circle || e.kind == .arc { LabeledContent("Diameter", value: w.text(e.radius * 2)); LabeledContent("Center", value: point(e.center)) } }
                        case .vertex(let i): if let v = s.vertex(i) { LabeledContent("Position", value: point(v)) }
                        default: EmptyView()
                        }
                    } }
                }
                ForEach(w.visible) { b in
                    if let m = b.shape.mass() { DisclosureGroup("\(w.name(b.id)): size and weight") {
                        let d = m.hi - m.lo, mat = Material.named(w.style(b.id).material), g = m.volume * mat.density / 1000
                        LabeledContent("Size", value: "\(w.text(d.x, unit: false)) × \(w.text(d.y, unit: false)) × \(w.text(d.z))"); LabeledContent("Volume", value: String(format: "%.5g", m.volume / pow(w.design.unit.mm, 3)) + " \(w.design.unit.rawValue)³"); LabeledContent("Surface", value: area(m.area))
                        LabeledContent("Weight in \(mat.id)", value: g >= 1000 ? String(format: "%.2f kg", g / 1000) : String(format: "%.2f g", g)); LabeledContent("Center of mass", value: point(m.center))
                    } }
                }
                if w.visible.count > 1 { Overlaps(w: w) }
            }.navigationTitle("Measure").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { w.selection = []; dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
    /// A face is described by its normal and an edge by its direction, a quarter turn apart.
    private var mixed: Bool { func flat(_ p: Pick) -> Bool { if case .face(let i) = p.item { w.state.body(p.body)?.face(i)?.kind == .plane } else { false } }; return flat(w.selection[0]) != flat(w.selection[1]) }
    private func centre(_ p: Pick) -> Vec3? { guard let s = w.state.body(p.body) else { return nil }; switch p.item { case .face(let i): guard let f = s.face(i), f.kind != .other, f.kind != .plane else { return nil }; return f.center; case .edge(let i): guard let e = s.edge(i), e.kind == .circle || e.kind == .arc else { return nil }; return e.center; default: return nil } }
}
/// Finds bodies that take up the same space.
struct Overlaps: View {
    @ObservedObject var w: Workspace
    @State private var found: [String]?
    @State private var busy = false
    var body: some View {
        Section("Overlaps") {
            Button(busy ? "Checking…" : "Check for Overlapping Bodies") {
                busy = true; let l = w.visible.map { ($0.shape, w.name($0.id)) }, u = w.design.unit
                Task { found = try? await w.offMain { var out: [String] = []; for i in l.indices { for j in (i + 1)..<max(i + 1, l.count) { if let v = try? l[i].0.combine(.intersect, [l[j].0]).mass()?.volume, v > 1e-3 { out.append("\(l[i].1) and \(l[j].1): " + String(format: "%.4g", v / pow(u.mm, 3)) + " \(u.rawValue)³") } } }; return out }; busy = false }
            }.disabled(busy)
            if let f = found { if f.isEmpty { Text("No bodies overlap.").foregroundStyle(.secondary) } else { ForEach(f, id: \.self) { Text($0) } } }
        }
    }
}

struct SectionSetup: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(spacing: 18) {
            Text("Cut the view open").font(.headline)
            HStack { ForEach([("Top", Frame.xy), ("Front", Frame.xz), ("Right", Frame.yz)], id: \.0) { n, f in Button(n) { w.section = f.moved(middle(f)); dismiss() }.buttonStyle(.borderedProminent) } }
            if let p = w.selection.first.flatMap(w.plane), let f = try? Builder.frame(p, w.state) { Button("At the Selected Plane") { w.section = f; dismiss() }.buttonStyle(.bordered) }
            if w.section != nil { Button("Turn Off") { w.section = nil; dismiss() }.buttonStyle(.bordered) }
            Text("This only changes the view, not the model.").font(.footnote).foregroundStyle(.secondary)
        }.padding()
    }
    private func middle(_ f: Frame) -> Double { let r = SectionBar.range(w, f); return (r.lowerBound + r.upperBound) / 2 }
}
struct SectionBar: View {
    @ObservedObject var w: Workspace
    static func range(_ w: Workspace, _ f: Frame) -> ClosedRange<Double> {
        var a = Double.infinity, b = -a
        for q in w.bodies { for i in 0..<8 { let h = DatumCore.dot(Vec3(Double(i & 1 == 0 ? q.lo.x : q.hi.x), Double(i & 2 == 0 ? q.lo.y : q.hi.y), Double(i & 4 == 0 ? q.lo.z : q.hi.z)), f.z); a = min(a, h); b = max(b, h) } }
        return a < b ? a...b : -50...50
    }
    var body: some View {
        if let f = w.section {
            let r = Self.range(w, f), at = DatumCore.dot(f.o, f.z)
            HStack {
                Image(systemName: "square.bottomhalf.filled")
                Slider(value: Binding(get: { min(r.upperBound, max(r.lowerBound, at)) }, set: { w.section = f.moved($0 - at) }), in: r)
                Button { w.section = Frame(o: f.o, x: f.x, z: f.z * -1) } label: { Image(systemName: "arrow.left.arrow.right") }.accessibilityLabel("Show the other side")
                Button { w.section = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Turn off")
            }.padding(12).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14)).padding(.horizontal)
        }
    }
}

// MARK: Stress

struct StressSetup: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var held: [Pick] = []
    @State private var pushed: [Pick] = []
    @State private var newtons = "100"
    @State private var direction = 0
    @State private var fine = 40.0
    @State private var busy = false
    @State private var wrong: String?
    @State private var gravity = false
    private var body_: String? { (held + pushed).first?.body ?? w.visible.first?.id }
    var body: some View {
        NavigationStack {
            GlassForm {
                Section {
                    pickRow("Held faces", $held); pickRow("Pushed faces", $pushed)
                } footer: { Text("Select faces in the model behind this sheet, then tap Use Selection.") }
                Section {
                    HStack { Text("Force"); TextField("100", text: $newtons).multilineTextAlignment(.trailing).keyboardType(.decimalPad); Text("N").foregroundStyle(.secondary) }
                    Picker("Direction", selection: $direction) { Text("Into the face").tag(0); Text("Away from the face").tag(1); Text("Down").tag(2); Text("Up").tag(3); Text("+X").tag(4); Text("−X").tag(5); Text("+Y").tag(6); Text("−Y").tag(7) }
                    Toggle("Include the part's own weight", isOn: $gravity)
                    if let b = body_ { Picker("Material", selection: Binding(get: { w.style(b).material }, set: { v in w.restyle(b) { $0.material = v } })) { ForEach(Material.all) { Text($0.id).tag($0.id) } } }
                    Picker("Detail", selection: $fine) { Text("Quick").tag(25.0); Text("Normal").tag(40.0); Text("Fine").tag(65.0) }.pickerStyle(.segmented)
                }
                if let e = wrong { Text(e).foregroundStyle(.red) }
                Section { Button { run() } label: { HStack { Text("Run Study"); if busy { Spacer(); ProgressView() } } }.disabled(busy || held.isEmpty || pushed.isEmpty) } footer: { Text("This is an estimate for comparing ideas. Don't rely on it where someone could get hurt. Printed parts are weaker between layers.") }
            }.navigationTitle("Stress Study").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
    private func pickRow(_ t: String, _ b: Binding<[Pick]>) -> some View {
        HStack { Text(t); Spacer(); Text(b.wrappedValue.isEmpty ? "None" : "\(b.wrappedValue.count)").foregroundStyle(.secondary); Button("Use Selection") { b.wrappedValue = w.selection.filter { if case .face = $0.item { true } else { false } }; w.selection = [] }.buttonStyle(.bordered).disabled(!w.selection.contains { if case .face = $0.item { true } else { false } }) }
    }
    private func run() {
        guard let id = body_, let v = w.bodies.first(where: { $0.id == id }) else { return }
        guard (held + pushed).allSatisfy({ $0.body == id }) else { wrong = "All faces must be on one body."; return }
        guard let n = Double(newtons.replacingOccurrences(of: ",", with: ".")), n >= 0 else { wrong = "Enter the force in newtons."; return }
        func tris(_ l: [Pick]) -> [Vec3] { let f = Set(l.compactMap { p -> Int32? in if case .face(let i) = p.item { Int32(i) } else { nil } }); return v.display.triangleFace.enumerated().filter { f.contains($0.element) }.flatMap { i, _ in (0..<3).map { Finger.f(v.display.positions[Int(v.display.triangles[3 * i + $0])]) } } }
        var d = Vec3.zero
        if direction < 2 { for p in pushed { if case .face(let i) = p.item, let f = v.shape.face(i) { d += f.normal * f.area } }; d = d.unit * (direction == 0 ? -1 : 1); if d.length < 0.5 { wrong = "These faces point different ways. Pick a fixed direction."; return } }
        else { d = [Vec3(0, 0, -1), Vec3(0, 0, 1), Vec3(1, 0, 0), Vec3(-1, 0, 0), Vec3(0, 1, 0), Vec3(0, -1, 0)][direction - 2] }
        let h = tris(held), p = tris(pushed), m = Material.named(w.style(id).material), s = v.shape, res = Int(fine), g = gravity ? Vec3(0, 0, -9.81) : .zero, F = d * n
        busy = true; wrong = nil
        Task {
            do {
                let r = try await w.offMain { let b = s.bounds ?? (.zero, .zero); return try StressStudy(s.triMesh(linear: (b.1 - b.0).length / 1500), held: h, pushed: p, force: F, gravity: g, material: m, resolution: res) }
                guard r.converged else { throw Failure("The study didn't settle. Try another detail level, or check that the held and pushed faces are connected.") }
                let size = (Finger.f(v.hi) - Finger.f(v.lo)).length
                w.stress = .init(study: r, body: id, exaggerate: r.maxShift > 0 ? min(1000, max(1, size * 0.05 / r.maxShift)) : 1); w.selection = []; dismiss()
            } catch { wrong = error.localizedDescription }
            busy = false
        }
    }
}
struct StressLegend: View {
    @ObservedObject var w: Workspace
    let view: Workspace.StressView
    var body: some View {
        let y = Material.named(w.style(view.body).material).yield, s = view.study, safe = y / max(s.maxStress, 1e-9)
        VStack(spacing: 8) {
            HStack { Text(safe >= 2 ? "Holds with room to spare" : safe >= 1 ? "Close to its limit" : "Would bend or break").font(.headline).foregroundStyle(safe >= 2 ? .green : safe >= 1 ? .orange : .red); Spacer(); Button { w.stress = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("Close study") }
            LinearGradient(colors: [.blue, .cyan, .green, .yellow, .red], startPoint: .leading, endPoint: .trailing).frame(height: 8).clipShape(Capsule())
            HStack { Text("0"); Spacer(); Text("Yields at \(String(format: "%.0f", y)) MPa") }.font(.caption).foregroundStyle(.secondary)
            HStack { Text("Highest \(String(format: "%.3g", s.maxStress)) MPa"); Spacer(); Text("Moves \(String(format: "%.3g", s.maxShift)) mm"); Spacer(); Text("Safety \(safe > 99 ? "> 99" : String(format: "%.1f", safe))×") }.font(.footnote.monospacedDigit())
            Text("Bending is shown \(String(format: "%.0f", view.exaggerate)) times larger.").font(.caption2).foregroundStyle(.secondary)
        }.padding(14).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(.horizontal)
    }
}

// MARK: Export

/// Made only when the share sheet asks for it.
struct ExportFile: Transferable, Sendable {
    var name: String
    var make: @Sendable () throws -> Data
    init(name: String, data: Data) { self.name = name; make = { data } }
    init(name: String, make: @escaping @Sendable () throws -> Data) { self.name = name; self.make = make }
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { f in
            let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true); try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            let q = u.appendingPathComponent(f.name.replacingOccurrences(of: "/", with: "-")); try f.make().write(to: q); return SentTransferredFile(q)
        }
    }
}
struct SharedURL: Identifiable { var url: URL; var id: URL { url } }
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL; var subject: String?
    /// Shares the file as usual, and gives mail a subject with the size in it.
    final class Item: NSObject, UIActivityItemSource {
        let url: URL, subject: String
        init(_ u: URL, _ s: String) { url = u; subject = s }
        func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
        func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { url }
        func activityViewController(_ c: UIActivityViewController, subjectForActivityType t: UIActivity.ActivityType?) -> String { subject }
    }
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [subject.map { Item(url, $0) as Any } ?? url], applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}

struct ExportView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var wrong: String?
    @State private var share: SharedURL?
    @State private var look: URL?
    @State private var quality = 0.05
    @AppStorage("sizeInName") private var sizeInName = false
    private struct Kind { var ext: String, title: String, about: String }
    private let kinds = [Kind(ext: "3mf", title: "3MF", about: "3D printing, with colors and names"), Kind(ext: "stl", title: "STL", about: "3D printing"), Kind(ext: "step", title: "STEP", about: "Exact solids for Fusion, SolidWorks, FreeCAD"), Kind(ext: "igs", title: "IGES", about: "Exact surfaces for older CAD"), Kind(ext: "obj", title: "OBJ", about: "Blender and other 3D apps"), Kind(ext: "usdz", title: "USDZ", about: "AR and Apple devices")]
    var body: some View {
        NavigationStack {
            GlassList {
                Section { ForEach(kinds, id: \.ext) { k in Button { run(k.ext) { share = SharedURL(url: $0) } } label: { HStack { VStack(alignment: .leading) { Text(k.title).font(.headline); Text(k.about).font(.footnote).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "square.and.arrow.up") } }.foregroundStyle(.primary) } }
                if let e = whole {
                    Section("Size") { SizeRows(name: w.design.name, extent: e, unit: w.design.unit); Toggle("Add the size to the file name", isOn: $sizeInName) }
                }
                Picker("Mesh detail", selection: $quality) { Text("Draft").tag(0.2); Text("Normal").tag(0.05); Text("Fine").tag(0.01) }.pickerStyle(.segmented)
                Section { Button("See It in Your Room", systemImage: "arkit") { run("usdz") { look = $0 } } }
                if let e = wrong { Text(e).foregroundStyle(.red) }
                Section { Text("Visible bodies are exported in millimeters.").font(.footnote).foregroundStyle(.secondary) }
            }.disabled(busy || w.visible.isEmpty).overlay { if busy { ProgressView().controlSize(.large) } else if w.visible.isEmpty { ContentUnavailableView("Nothing to Export", systemImage: "cube.transparent", description: Text("Make a solid body first. Scans are exported from the Browser.")) } }
            .navigationTitle("Export").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            .sheet(item: $share) { ShareSheet(url: $0.url, subject: whole.map { "\(w.design.name), \($0.both(w.design.unit))" }) }.quickLookPreview($look)
        }
    }
    /// Only bodies are exported here, so scans don't count.
    private var whole: Extent? { Extent.around(w.pieces.filter { $0.scan == nil }.map(\.extent)) }
    private func run(_ ext: String, _ done: @escaping (URL) -> Void) {
        let l = w.visible.map { (shape: $0.shape, name: w.name($0.id), rgb: w.style($0.id).look.rgb) }, q = quality, e = whole, unit = w.design.unit
        let n = w.design.name + (sizeInName ? e.map { " \($0.tag(unit))" } ?? "" : "")
        busy = true; wrong = nil
        Task {
            do {
                let u = try await w.offMain { () -> URL in
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let u = dir.appendingPathComponent("\(n).\(ext)")
                    func meshes() throws -> [(name: String, mesh: TriMesh, rgb: SIMD3<Float>)] { try l.map { ($0.name, try $0.shape.triMesh(linear: q, angular: q < 0.02 ? 0.1 : 0.25), $0.rgb) } }
                    func one() throws -> TriMesh { try meshes().reduce(into: TriMesh()) { $0.append($1.mesh) } }
                    switch ext {
                    case "step": try Shape.writeSTEP(l, to: u.path)
                    case "igs": try Shape.writeIGES(l.map(\.shape), to: u.path)
                    case "3mf": try TriMesh.threeMF(meshes()).write(to: u)
                    case "stl": try one().stl().write(to: u)
                    case "obj": try one().obj().write(to: u)
                    default:
                        try USDFile.write(l.map { ($0.shape, $0.rgb) }.map { b in let d = try b.0.display(linear: q); return (d.positions, d.normals, d.triangles, b.1) }, to: u)
                    }
                    return u
                }
                done(u)
            } catch { wrong = error.localizedDescription }
            busy = false
        }
    }
}

struct DrawingView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: DrawingSheet?
    @State private var paper = Locale.current.measurementSystem == .us ? DrawingSheet.Paper.letter : .a4
    @State private var angle = Locale.current.measurementSystem == .us ? DrawingSheet.Angle.third : .first
    @State private var hidden = true
    @State private var wrong: String?
    private struct Key: Equatable { var p: DrawingSheet.Paper, a: DrawingSheet.Angle, h: Bool }
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let s = sheet { Canvas { c, z in c.withCGContext { Self.draw(s, $0, scale: z.width / s.size.x) } }.aspectRatio(s.size.x / s.size.y, contentMode: .fit).background(.white).border(.gray.opacity(0.4)).padding() }
                else if let e = wrong { Text(e).foregroundStyle(.red).padding() } else { ProgressView("Drawing…").frame(maxHeight: 240).padding() }
                GlassForm {
                    Picker("Paper", selection: $paper) { ForEach(DrawingSheet.Paper.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Picker("Views", selection: $angle) { ForEach(DrawingSheet.Angle.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    Toggle("Hidden lines", isOn: $hidden)
                    if let s = sheet {
                        let n = w.design.name
                        ShareLink(item: ExportFile(name: "\(n).pdf", data: Self.pdf(s)), preview: SharePreview("\(n).pdf")) { Label("PDF", systemImage: "square.and.arrow.up") }
                        ShareLink(item: ExportFile(name: "\(n).dxf", data: Data(s.dxf().utf8)), preview: SharePreview("\(n).dxf")) { Label("DXF", systemImage: "square.and.arrow.up") }
                        ShareLink(item: ExportFile(name: "\(n).svg", data: Data(s.svg().utf8)), preview: SharePreview("\(n).svg")) { Label("SVG", systemImage: "square.and.arrow.up") }
                    }
                }
            }.navigationTitle("Drawing").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            .task(id: Key(p: paper, a: angle, h: hidden)) {
                sheet = nil; wrong = nil
                let l = w.visible.map(\.shape), n = w.design.name, u = w.design.unit, p = paper, a = angle, h = hidden, d = Date().formatted(.iso8601.year().month().day())
                do { let s = try await w.offMain { try DrawingSheet(l, title: n, unit: u, paper: p, angle: a, hidden: h, date: d) }; if !Task.isCancelled { sheet = s } } catch { wrong = error.localizedDescription }
            }
        }
    }
    static func draw(_ s: DrawingSheet, _ c: CGContext, scale k: CGFloat) {
        func p(_ v: Vec2) -> CGPoint { CGPoint(x: v.x * k, y: (s.size.y - v.y) * k) }
        c.setStrokeColor(UIColor.black.cgColor); c.setLineCap(.round); c.setLineJoin(.round)
        for i in s.items {
            switch i {
            case .line(let l, let st): c.setLineWidth(DrawingSheet.width(st) * k); c.setLineDash(phase: 0, lengths: st == .hidden ? [2 * k, k] : []); c.beginPath(); c.addLines(between: l.map(p)); c.strokePath()
            case .text(let t, let at, let h, let mid, let a):
                let n = NSAttributedString(string: t, attributes: [.font: UIFont.systemFont(ofSize: h * 1.35 * k), .foregroundColor: UIColor.black]), z = n.size(), q = p(at)
                c.saveGState(); c.translateBy(x: q.x, y: q.y); c.rotate(by: -a)
                UIGraphicsPushContext(c); n.draw(at: CGPoint(x: mid ? -z.width / 2 : 0, y: -z.height * 0.8)); UIGraphicsPopContext(); c.restoreGState()
            }
        }
    }
    static func pdf(_ s: DrawingSheet) -> Data { let k = 72 / 25.4; return UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: s.size.x * k, height: s.size.y * k)).pdfData { $0.beginPage(); draw(s, $0.cgContext, scale: k) } }
}

struct MillingView: View {
    @ObservedObject var w: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var s = MillingView.saved
    @State private var busy = false
    @State private var wrong: String?
    static var saved: Milling.Setup { UserDefaults.standard.data(forKey: "milling").flatMap { try? JSONDecoder().decode(Milling.Setup.self, from: $0) } ?? Milling.Setup() }
    private func num(_ t: String, _ b: Binding<Double>, _ u: String) -> some View { HStack { Text(t); Spacer(); TextField(t, value: b, format: .number.precision(.fractionLength(0...3))).multilineTextAlignment(.trailing).keyboardType(.decimalPad).frame(maxWidth: 100); Text(u).foregroundStyle(.secondary).frame(minWidth: 52, alignment: .leading) } }
    var body: some View {
        NavigationStack {
            GlassForm {
                Section("Tool") { Picker("Shape", selection: $s.cutter) { Text("Flat").tag(Milling.Cutter.flat); Text("Ball").tag(Milling.Cutter.ball) }.pickerStyle(.segmented); num("Diameter", $s.diameter, "mm"); num("Speed", $s.rpm, "rpm"); num("Feed", $s.feed, "mm/min"); num("Plunge", $s.plunge, "mm/min") }
                Section("Roughing") { Toggle("Clear material", isOn: $s.rough); num("Depth per pass", $s.stepDown, "mm"); num("Step over", $s.stepOver, "× tool"); num("Leave", $s.leave, "mm") }
                Section("Finishing") { Toggle("Follow the surface", isOn: $s.finish); num("Line spacing", $s.finishStep, "mm") }
                Section("Stock") { num("Extra on each side", $s.margin, "mm"); num("Safe height", $s.safe, "mm") }
                if let e = wrong { Text(e).foregroundStyle(.red) }
                Section {
                    Button { run() } label: { HStack { Text("Make Toolpath"); if busy { Spacer(); ProgressView() } } }.disabled(busy)
                    if let t = w.toolpath { LabeledContent("Cutting time", value: "about \(max(1, Int(t.seconds / 60))) min"); let n = w.design.name; ShareLink(item: ExportFile(name: "\(n).nc", make: { Data(t.gcode(name: n).utf8) }), preview: SharePreview("\(n).nc")) { Label("G-code", systemImage: "square.and.arrow.up") } }
                } footer: { Text("Cuts the first visible body from above, with zero at the center of the stock's top. It doesn't know your clamps, holder or tool length: check the file in a simulator and run it above the stock first.") }
            }.navigationTitle("CNC Toolpath").navigationBarTitleDisplayMode(.inline).toolbar { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
    }
    private func run() {
        guard let b = w.visible.first?.shape else { return }
        let q = s; busy = true; wrong = nil; w.toolpath = nil
        UserDefaults.standard.set(try? JSONEncoder().encode(q), forKey: "milling")
        Task { do { w.toolpath = try await w.offMain { try Milling(b.triMesh(linear: 0.02), q) } } catch { wrong = error.localizedDescription }; busy = false }
    }
}
