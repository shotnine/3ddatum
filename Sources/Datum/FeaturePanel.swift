import DatumCore
import SwiftUI

/// Settings of the open step, over the live preview.
struct FeaturePanel: View {
    @ObservedObject var w: Workspace
    @State private var small = false
    /// Where the panel has been dragged to, from its place at the bottom.
    @State private var place = CGSize.zero
    @State private var pull = CGSize.zero
    private var drag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { pull = $0.translation }
            .onEnded { g in
                let z = w.camera.size, d = g.translation, x = place.width + d.width, y = place.height + d.height
                withAnimation(.snappy(duration: 0.2)) {
                    pull = .zero
                    // Pulled down past the bottom, only its title stays.
                    if place.height + d.height > 40 { small = true; place = .zero }
                    else if small, place == .zero, d.height < -24, abs(d.width) < 40 { small = false }
                    else { place = CGSize(width: min(z.width / 2, max(-z.width / 2, x)), height: min(0, max(-(z.height - 220), y))) }
                }
            }
    }
    var body: some View {
        if let f = w.current {
            VStack(spacing: 0) {
              VStack(spacing: 0) {
                Grabber().padding(.top, 6)
                HStack {
                    Button("Cancel", role: .cancel) { w.finish(keep: false) }
                    Spacer()
                    Button { withAnimation { small.toggle() } } label: { HStack(spacing: 4) { Text(f.name).font(.headline); Image(systemName: small ? "chevron.up" : "chevron.down").font(.caption) } }.foregroundStyle(.primary)
                    Spacer()
                    Button("OK") { w.finish(keep: true) }.buttonStyle(.borderedProminent).disabled(w.working)
                }.padding(.horizontal, 14).padding(.vertical, 8)
              }.contentShape(Rectangle()).gesture(drag)
                if let e = w.errors[f.id], w.editing?.field == nil || !(w.editing!.field!.showsBefore) { Label(e, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.red).padding(.horizontal, 14).padding(.bottom, 6).frame(maxWidth: .infinity, alignment: .leading) }
                if !small { ScrollView { VStack(spacing: 10) { fields(f) }.padding(.horizontal, 14).padding(.bottom, 14) }.frame(maxHeight: 300).fixedSize(horizontal: false, vertical: true) }
            }.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18)).padding(.horizontal, 6)
                .offset(x: place.width + pull.width, y: place.height + pull.height)
        }
    }
    private func bind<T, V>(_ x: T, _ p: WritableKeyPath<T, V>, _ make: @escaping (T) -> Feature.Kind) -> Binding<V> {
        let id = w.editing!.id
        return Binding(get: { x[keyPath: p] }, set: { var q = x; q[keyPath: p] = $0; w.update(id, make(q)) })
    }
    private func value(_ t: String, _ b: Binding<String>, _ k: Evaluator.Kind = .length) -> some View { ScrubField(title: t, text: b, env: w.env, unit: w.design.unit, kind: k) }
    private func input(_ t: String, _ f: Workspace.Field, _ now: String?) -> some View {
        let on = w.editing?.field == f
        return Button { w.setField(on ? nil : f) } label: {
            HStack { Text(t); Spacer(); Text(on ? now ?? "Tap in the model" : now ?? "None").foregroundStyle(now == nil ? .red : .secondary); Image(systemName: on ? "scope" : "hand.tap").foregroundStyle(on ? .orange : .secondary) }
                .padding(.horizontal, 12).padding(.vertical, 9).background(on ? Color.orange.opacity(0.18) : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
        }.foregroundStyle(.primary)
    }
    private func count(_ n: Int, _ s: String) -> String? { n == 0 ? nil : n == 1 ? "1 \(s)" : "\(n) \(s)s" }
    private func op(_ b: Binding<SolidOp>) -> some View {
        Picker("Result", selection: b) { Text("New").tag(SolidOp.newBody); Text("Join").tag(SolidOp.join); Text("Cut").tag(SolidOp.cut); Text("Intersect").tag(SolidOp.intersect) }.pickerStyle(.segmented)
    }
    private func plane(_ p: PlaneRef?) -> String? {
        switch p { case nil: nil; case .xy: "Top"; case .xz: "Front"; case .yz: "Right"; case .face: "Face"; case .feature(let id): w.design.feature(id)?.name ?? "Missing" }
    }
    private func axis(_ a: AxisRef?) -> String? { switch a { case nil: nil; case .x: "X axis"; case .y: "Y axis"; case .z: "Z axis"; case .line: "Sketch line"; case .edge: "Edge"; case .face: "Face's axis" } }
    private func axisMenu(_ b: Binding<AxisRef?>) -> some View {
        HStack { ForEach([("X", AxisRef.x), ("Y", .y), ("Z", .z)], id: \.0) { n, a in Button(n) { b.wrappedValue = a; w.setField(nil) }.buttonStyle(.bordered).tint(b.wrappedValue == a ? .orange : .secondary) } }
    }
    private func planeMenu(_ b: Binding<PlaneRef>) -> some View {
        HStack { ForEach([("Top", PlaneRef.xy), ("Front", .xz), ("Right", .yz)], id: \.0) { n, a in Button(n) { b.wrappedValue = a; w.setField(nil) }.buttonStyle(.bordered).tint(b.wrappedValue == a ? .orange : .secondary) } }
    }

    @ViewBuilder private func fields(_ f: Feature) -> some View {
        switch f.kind {
        case .extrude(let x):
            let m = { Feature.Kind.extrude($0) }
            input("Profile", .profiles, count(x.profiles.count, "area"))
            if x.extent == .distance { value("Distance", bind(x, \.distance, m)); if x.side == .two { value("Other side", bind(x, \.distance2, m)) } }
            if x.extent == .toFace { input("To face", .toFace, x.to == nil ? nil : "Face") }
            Picker("Extent", selection: bind(x, \.extent, m)) { Text("Distance").tag(ExtrudeFeature.Extent.distance); Text("Through All").tag(ExtrudeFeature.Extent.all); Text("To Face").tag(ExtrudeFeature.Extent.toFace) }.pickerStyle(.segmented)
            if x.extent != .toFace { Picker("Side", selection: bind(x, \.side, m)) { Text("One Side").tag(ExtrudeFeature.Side.one); Text("Symmetric").tag(ExtrudeFeature.Side.symmetric); Text("Two Sides").tag(ExtrudeFeature.Side.two) }.pickerStyle(.segmented) }
            op(bind(x, \.op, m))
            // Turning round usually means cutting instead of adding.
            Toggle("Flip direction", isOn: Binding(get: { x.flip }, set: { var q = x; q.flip = $0; if q.op == .join { q.op = .cut } else if q.op == .cut { q.op = .join }; w.update(f.id, .extrude(q)) }))
            value("Taper", bind(x, \.taper, m), .angle); value("Start offset", bind(x, \.startOffset, m))
        case .revolve(let x):
            let m = { Feature.Kind.revolve($0) }
            input("Profile", .profiles, count(x.profiles.count, "area")); input("Axis", .axis, axis(x.axis)); axisMenu(bind(x, \.axis, m))
            value("Angle", bind(x, \.angle, m), .angle); Toggle("Symmetric", isOn: bind(x, \.symmetric, m)); op(bind(x, \.op, m))
        case .sweep(let x):
            input("Profile", .profiles, count(x.profiles.count, "area")); input("Path", .path, x.path.flatMap { w.design.feature($0)?.name })
            Menu("Choose path sketch") { ForEach(w.design.features.filter { $0.isSketch && $0.id != f.id }) { s in Button(s.name) { var q = x; q.path = s.id; q.curves = []; w.update(f.id, .sweep(q)); w.setField(nil) } } }
            op(bind(x, \.op) { .sweep($0) })
        case .loft(let x):
            input("Profiles, in order", .profiles, count(x.profiles.count, "area")); Toggle("Straight sides", isOn: bind(x, \.ruled) { .loft($0) }); op(bind(x, \.op) { .loft($0) })
        case .plane(let x):
            let m = { Feature.Kind.plane($0) }
            input(x.mode == .middle ? "First plane" : "From", .plane, plane(x.base))
            if x.mode != .middle { planeMenu(bind(x, \.base, m)) }
            if x.mode == .middle { input("Second plane", .plane2, plane(x.second)) }
            if x.mode == .angle { input("Around", .axis, axis(x.axis)); axisMenu(bind(x, \.axis, m)) }
            if x.mode != .middle { value(x.mode == .angle ? "Angle" : "Distance", bind(x, \.value, m), x.mode == .angle ? .angle : .length) }
        case .primitive(let x):
            let m = { Feature.Kind.primitive($0) }, n: [String] = switch x.kind { case .box: ["Length", "Width", "Height"]; case .cylinder: ["Diameter", "Height"]; case .cone: ["Bottom diameter", "Top diameter", "Height"]; case .sphere: ["Diameter"]; case .torus: ["Ring diameter", "Tube diameter"]; case .coil: ["Diameter", "Height", "Pitch", "Wire size"] }
            ForEach(Array(n.enumerated()), id: \.offset) { i, t in value(t, bind(x, [\PrimitiveFeature.a, \.b, \.c, \.d][i], m)) }
            input("On", .plane, plane(x.plane)); value("X", bind(x, \.x, m)); value("Y", bind(x, \.y, m)); value("Up", bind(x, \.z, m)); op(bind(x, \.op, m))
        case .hole(let x):
            let m = { Feature.Kind.hole($0) }
            input("Positions", .spots, x.sketch != nil ? w.design.feature(x.sketch!)?.name : count(x.spots.count, "hole"))
            if let i = x.spots.indices.last, x.sketch == nil {
                HStack { Text("Last at").foregroundStyle(.secondary); Text("\(w.text(x.spots[i].x, unit: false)), \(w.text(x.spots[i].y))").monospacedDigit(); Spacer() }.font(.footnote)
            }
            Menu("Use points of a sketch") { ForEach(w.design.features.filter(\.isSketch)) { s in Button(s.name) { var q = x; q.sketch = s.id; q.spots = []; w.update(f.id, .hole(q)); w.setField(nil) } } }
            Menu("Screw size") { ForEach(Screw.all, id: \.name) { s in Button(s.name) { var q = x; q.diameter = s.clear; q.headDiameter = x.style == .countersink ? s.sink : s.head; q.headDepth = s.headHeight; w.update(f.id, .hole(q)) } } }
            Picker("Style", selection: bind(x, \.style, m)) { Text("Simple").tag(HoleFeature.Style.simple); Text("Counterbore").tag(HoleFeature.Style.counterbore); Text("Countersink").tag(HoleFeature.Style.countersink) }.pickerStyle(.segmented)
            value("Diameter", bind(x, \.diameter, m)); Toggle("Through", isOn: bind(x, \.through, m)); if !x.through { value("Depth", bind(x, \.depth, m)); value("Tip angle", bind(x, \.tip, m), .angle) }
            if x.style != .simple { value("Head diameter", bind(x, \.headDiameter, m)) }; if x.style == .counterbore { value("Head depth", bind(x, \.headDepth, m)) }; if x.style == .countersink { value("Head angle", bind(x, \.sinkAngle, m), .angle) }
        case .thread(let x):
            let m = { Feature.Kind.thread($0) }
            input("Round face", .face, x.face == nil ? nil : "Face"); value("Pitch", bind(x, \.pitch, m)); value("Clearance", bind(x, \.clearance, m)); value("Length", bind(x, \.length, m)); Toggle("Left-handed", isOn: bind(x, \.left, m))
            Text("Leave the length empty to thread the whole face. Clearance helps printed threads fit.").font(.footnote).foregroundStyle(.secondary)
        case .fillet(let x): input("Edges", .edges, count(x.edges.count, "edge")); value("Radius", bind(x, \.size) { .fillet($0) })
        case .chamfer(let x): input("Edges", .edges, count(x.edges.count, "edge")); value("Distance", bind(x, \.size) { .chamfer($0) })
        case .shell(let x): input("Open faces", .faces, count(x.faces.count, "face") ?? "None: hollow"); value("Wall", bind(x, \.size) { .shell($0) })
        case .draft(let x): input("Faces", .faces, count(x.faces.count, "face")); input("Fixed at", .plane, plane(x.neutral)); value("Angle", bind(x, \.size) { .draft($0) }, .angle)
        case .offsetFace(let x): input("Faces", .faces, count(x.faces.count, "face")); value("Distance", bind(x, \.size) { .offsetFace($0) })
        case .deleteFace(let x): input("Faces", .faces, count(x.faces.count, "face")); Text("The faces around the gap grow to close it.").font(.footnote).foregroundStyle(.secondary)
        case .pattern(let x):
            let m = { Feature.Kind.pattern($0) }
            input("Bodies", .bodies, count(x.bodies.count, "body") ?? (x.features.isEmpty ? nil : "None"))
            Menu(x.features.isEmpty ? "Repeat steps instead" : "Steps: " + x.features.compactMap { w.design.feature($0)?.name }.joined(separator: ", ")) {
                ForEach(w.design.features.filter { repeatable($0) && $0.id != f.id }) { s in Button { var q = x; Taps.toggle(&q.features, s.id); if !q.features.isEmpty { q.bodies = [] }; w.update(f.id, .pattern(q)); w.setField(nil) } label: { if x.features.contains(s.id) { Label(s.name, systemImage: "checkmark") } else { Text(s.name) } } }
            }
            switch x.kind {
            case .line:
                input("Direction", .axis, axis(x.axis)); value("Count", bind(x, \.count, m), .number); value("Spacing", bind(x, \.spacing, m))
                input("Second direction", .axis2, axis(x.axis2)); value("Second count", bind(x, \.count2, m), .number); value("Second spacing", bind(x, \.spacing2, m))
            case .circle: input("Around", .axis, axis(x.axis)); axisMenu(Binding(get: { x.axis }, set: { var q = x; q.axis = $0 ?? .z; w.update(f.id, .pattern(q)) })); value("Count", bind(x, \.count, m), .number); value("Angle", bind(x, \.angle, m), .angle)
            case .mirror: input("Mirror plane", .plane, plane(x.mirror)); planeMenu(bind(x, \.mirror, m))
            }
            if !x.bodies.isEmpty { Toggle("Join copies", isOn: bind(x, \.join, m)) }
        case .combine(let x):
            input("Keep", .target, x.target.map(w.name)); input("With", .tools, count(x.tools.count, "body")); Picker("Operation", selection: bind(x, \.op) { .combine($0) }) { Text("Join").tag(Shape.Op.join); Text("Cut").tag(Shape.Op.cut); Text("Intersect").tag(Shape.Op.intersect) }.pickerStyle(.segmented); Toggle("Keep the other bodies", isOn: bind(x, \.keep) { .combine($0) })
        case .split(let x): input("Bodies", .bodies, count(x.bodies.count, "body")); input("Along", .plane, plane(x.plane)); planeMenu(bind(x, \.plane) { .split($0) })
        case .move(let x):
            let m = { Feature.Kind.move($0) }
            input("Bodies", .bodies, count(x.bodies.count, "body")); value("X", bind(x, \.x, m)); value("Y", bind(x, \.y, m)); value("Z", bind(x, \.z, m))
            value("Turn", bind(x, \.angle, m), .angle); input("Around", .axis, axis(x.axis)); value("Scale", bind(x, \.scale, m), .number); Toggle("Make a copy", isOn: bind(x, \.copy, m))
        case .sketch, .removeBody, .importFile: EmptyView()
        }
    }
    private func repeatable(_ f: Feature) -> Bool { switch f.kind { case .extrude, .revolve, .sweep, .loft, .primitive, .hole, .thread: true; default: false } }
}

struct Screw {
    var name: String, clear: String, head: String, headHeight: String, sink: String
    /// Close clearance holes and socket heads (ISO 273 / ISO 4762), and countersunk heads (ISO 10642).
    static let all = [
        Screw(name: "M2", clear: "2.4 mm", head: "4.4 mm", headHeight: "2 mm", sink: "4.4 mm"), Screw(name: "M2.5", clear: "2.9 mm", head: "5.5 mm", headHeight: "2.5 mm", sink: "5.5 mm"),
        Screw(name: "M3", clear: "3.4 mm", head: "6.5 mm", headHeight: "3 mm", sink: "6.72 mm"), Screw(name: "M4", clear: "4.5 mm", head: "8 mm", headHeight: "4 mm", sink: "8.96 mm"),
        Screw(name: "M5", clear: "5.5 mm", head: "10 mm", headHeight: "5 mm", sink: "11.2 mm"), Screw(name: "M6", clear: "6.6 mm", head: "11 mm", headHeight: "6 mm", sink: "13.44 mm"),
        Screw(name: "M8", clear: "9 mm", head: "15 mm", headHeight: "8 mm", sink: "17.92 mm"), Screw(name: "M10", clear: "11 mm", head: "18 mm", headHeight: "10 mm", sink: "22.4 mm"),
        Screw(name: "¼ in", clear: "0.266 in", head: "0.4375 in", headHeight: "0.25 in", sink: "0.531 in"),
    ]
}

/// A value field that can also be changed by dragging across its name.
struct ScrubField: View {
    let title: String; @Binding var text: String; let env: Evaluator; let unit: LengthUnit; let kind: Evaluator.Kind
    @State private var from: Double?
    @State private var draft: String?
    @FocusState private var on: Bool
    private var plain: Double? { Double(text) }
    private var result: (String, Bool) {
        let t = draft ?? text
        guard !t.isEmpty else { return ("", true) }
        guard let v = try? env.value(t, kind) else { return ("?", false) }
        if Double(t) != nil { return (kind == .length ? unit.rawValue : kind == .angle ? "°" : "", true) }
        return ("= " + String(format: "%.4g", kind == .length ? v / unit.mm : v), true)
    }
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) { Text(title); if plain != nil { Image(systemName: "arrow.left.and.right").font(.caption2).foregroundStyle(.tertiary) }; Spacer(minLength: 0) }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 6).onChanged { g in
                    guard let v = from ?? plain else { return }
                    if from == nil { from = v }
                    let step = kind == .number ? 1 : kind == .angle ? 1 : unit == .inch ? 1 / 16.0 : unit == .mm ? 0.5 : 0.05
                    let q = v + (g.translation.width / 8).rounded() * step
                    text = String(format: "%g", (q * 1e4).rounded() / 1e4)
                }.onEnded { _ in from = nil })
            TextField("", text: Binding(get: { draft ?? text }, set: { draft = $0 })).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never).focused($on)
                .frame(maxWidth: 130).padding(.horizontal, 8).padding(.vertical, 6).background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
                .onSubmit(commit).onChange(of: on) { _, f in if !f { commit() } }.accessibilityLabel(title)
            Text(result.0).font(.footnote).foregroundStyle(result.1 ? Color.secondary : .red).frame(minWidth: 26, alignment: .leading)
        }
    }
    private func commit() { if let d = draft { text = d.trimmingCharacters(in: .whitespaces); draft = nil } }
}
