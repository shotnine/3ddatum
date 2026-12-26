import DatumCore
import SwiftUI
import UniformTypeIdentifiers

/// Draws the sketch over the 3D view and takes the touches: one finger or Pencil draws, two fingers move the paper.
struct SketchCanvas: UIViewRepresentable {
    @ObservedObject var m: SketchModel
    @ObservedObject var camera: Camera
    func makeUIView(context: Context) -> CanvasView { CanvasView(m) }
    func updateUIView(_ v: CanvasView, context: Context) { v.setNeedsDisplay() }
}

final class CanvasView: UIView, UIGestureRecognizerDelegate {
    let m: SketchModel
    private var from: CGPoint?, last = CGPoint.zero, far = false, twoFingers = false
    /// What a held mouse button does instead of drawing.
    private enum Steer { case turn, slide }
    private var steer: Steer?
    init(_ m: SketchModel) {
        self.m = m
        super.init(frame: .zero)
        isOpaque = false; isMultipleTouchEnabled = true; contentMode = .redraw
        let two = UIPanGestureRecognizer(target: self, action: #selector(pan)); two.minimumNumberOfTouches = 2; two.allowedScrollTypesMask = .continuous
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(zoom))
        for g in [two, pinch] as [UIGestureRecognizer] { g.delegate = self; g.cancelsTouchesInView = true; addGestureRecognizer(g) }
        Mouse.wheel(self, #selector(wheel)); addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
    }
    required init?(coder: NSCoder) { fatalError() }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { true }
    @objc private func pan(_ g: UIPanGestureRecognizer) { let t = g.translation(in: self); g.setTranslation(.zero, in: self); m.w.camera.pan(t.x, t.y) }
    @objc private func wheel(_ g: UIPanGestureRecognizer) { Mouse.zoom(g, m.w.camera) }
    @objc private func hover(_ g: UIHoverGestureRecognizer) { m.hover(g.state == .began || g.state == .changed ? m.paper(g.location(in: self)) : nil) }
    @objc private func zoom(_ g: UIPinchGestureRecognizer) { m.w.camera.zoom(g.scale, at: g.location(in: self)); g.scale = 1 }

    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) {
        // Only touches on the paper count: the other hand may be holding a lock button.
        if (e?.touches(for: self)?.count ?? 1) > 1 { if from != nil { m.cancelled(); from = nil }; twoFingers = true; return }
        guard let p = t.first?.location(in: self) else { return }
        twoFingers = false; from = p; last = p; far = false
        let b = e?.buttonMask ?? []
        steer = b.contains(Mouse.middle) ? .slide : b.contains(.secondary) ? (m.flat ? .slide : .turn) : nil
        if steer != nil { return }
        m.keys(e?.modifierFlags ?? [])
        m.began(m.paper(p))
    }
    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) {
        guard let a = from, !twoFingers, let p = t.first?.location(in: self) else { return }
        if !far, hypot(p.x - a.x, p.y - a.y) < 9 { return }
        far = true
        if steer != nil || m.turning {
            m.w.camera.stop()
            if steer == .slide { m.w.camera.pan(p.x - last.x, p.y - last.y) } else { m.w.camera.orbit(p.x - last.x, p.y - last.y) }
            last = p; return
        }
        m.keys(e?.modifierFlags ?? [])
        m.moved(m.paper(p))
    }
    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) {
        guard from != nil, !twoFingers, let p = t.first?.location(in: self) else { from = nil; steer = nil; return }
        from = nil
        if steer != nil { steer = nil; return }
        m.ended(m.paper(p), moved: far)
    }
    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { if from != nil { m.cancelled() }; from = nil; steer = nil }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        let s = m.s
        func line(_ l: [Vec2], _ color: UIColor, _ width: CGFloat, dash: [CGFloat] = []) {
            guard l.count > 1 else { return }
            c.setStrokeColor(color.cgColor); c.setLineWidth(width); c.setLineDash(phase: 0, lengths: dash); c.setLineCap(.round)
            c.beginPath(); c.addLines(between: l.map(m.screen)); c.strokePath()
        }
        // Grid and axes.
        let g = m.gridStep, a = m.paper(CGPoint(x: 0, y: bounds.height)), b = m.paper(CGPoint(x: bounds.width, y: 0))
        if !m.flat {
            // A patch of squared paper around the middle of the view, lying in the model.
            if !m.edgeOn {
                let mid = m.paper(CGPoint(x: bounds.midX, y: bounds.midY)), n = 35
                let i0 = Int((mid.x / g).rounded()), j0 = Int((mid.y / g).rounded()), x0 = Double(i0 - n) * g, x1 = Double(i0 + n) * g, y0 = Double(j0 - n) * g, y1 = Double(j0 + n) * g
                for i in (i0 - n)...(i0 + n) { let x = Double(i) * g; line([Vec2(x, y0), Vec2(x, y1)], .gray.withAlphaComponent(i % 5 == 0 ? 0.28 : 0.12), 0.5) }
                for j in (j0 - n)...(j0 + n) { let y = Double(j) * g; line([Vec2(x0, y), Vec2(x1, y)], .gray.withAlphaComponent(j % 5 == 0 ? 0.28 : 0.12), 0.5) }
                if y0 < 0, y1 > 0 { line([Vec2(x0, 0), Vec2(x1, 0)], .systemRed.withAlphaComponent(0.6), 1) }
                if x0 < 0, x1 > 0 { line([Vec2(0, y0), Vec2(0, y1)], .systemGreen.withAlphaComponent(0.6), 1) }
            }
        } else if (b.x - a.x) / g < 400 {
            for (k, faint) in [(g, true), (g * 5, false)] {
                c.setStrokeColor(UIColor.gray.withAlphaComponent(faint ? 0.12 : 0.28).cgColor); c.setLineWidth(0.5); c.setLineDash(phase: 0, lengths: [])
                c.beginPath()
                var x = (a.x / k).rounded(.up) * k; while x < b.x { let q = m.screen(Vec2(x, 0)).x; c.move(to: CGPoint(x: q, y: 0)); c.addLine(to: CGPoint(x: q, y: bounds.height)); x += k }
                var y = (a.y / k).rounded(.up) * k; while y < b.y { let q = m.screen(Vec2(0, y)).y; c.move(to: CGPoint(x: 0, y: q)); c.addLine(to: CGPoint(x: bounds.width, y: q)); y += k }
                c.strokePath()
            }
        }
        if m.flat { line([Vec2(a.x, 0), Vec2(b.x, 0)], .systemRed.withAlphaComponent(0.6), 1); line([Vec2(0, a.y), Vec2(0, b.y)], .systemGreen.withAlphaComponent(0.6), 1) }

        // Free curves are blue, fully defined ones take the label colour, impossible ones are red.
        for q in s.curves {
            let on = m.curves.contains(q.id), bad = m.report.failing.contains(q.id), free = m.report.looseCurves.contains(q.id)
            let color: UIColor = on ? .systemOrange : bad ? .systemRed : q.source != nil ? .systemPurple : free ? .systemBlue : .label
            line(s.polyline(q), color, on ? 4 : 2.2, dash: q.construction ? [7, 5] : [])
        }
        for t in s.texts { for seg in t.outline { line(Sketch.flatten(seg).map(t.placed), m.texts.contains(t.id) ? .systemOrange : .label, 1.6) } }
        if let k = m.locked {
            let d = k.result.dir, far = hypot(bounds.width, bounds.height) * m.w.camera.scale * 3
            line([k.from - d * far, k.from + d * far], (abs(d.y) < 1e-9 ? UIColor.systemRed : abs(d.x) < 1e-9 ? .systemGreen : .systemOrange).withAlphaComponent(0.8), 1.2, dash: [6, 5])
        }
        for l in m.ghost { line(l, .systemOrange, 2) }
        if m.taps.count > 1 && m.tool == .spline { line(m.taps.map(s.pos), .systemOrange, 1, dash: [3, 3]) }
        for p in s.points {
            let q = m.screen(p.p), on = m.points.contains(p.id) || m.taps.contains(p.id), r: CGFloat = on ? 6 : p.id == 0 ? 4.5 : 3.5
            c.setFillColor((on ? UIColor.systemOrange : p.id == 0 ? .systemRed : m.report.loosePoints.contains(p.id) ? .systemBlue : .label).cgColor)
            c.fillEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r))
        }
        // Constraint marks and dimensions.
        var stack: [String: Int] = [:]
        for k in s.constraints {
            if k.kind.isDimension {
                guard let l = m.label(k) else { continue }
                let bad = m.report.failing.contains(k.id)
                for q in l.lines { line(q, (bad ? UIColor.systemRed : .secondaryLabel).withAlphaComponent(0.7), 0.8) }
                text(l.text, m.screen(l.at), bad ? .systemRed : k.driven ? .secondaryLabel : .label, box: true)
            } else if let mark = Self.marks[k.kind] {
                let at: Vec2 = if let q = k.curves.first.flatMap(s.curve), k.kind != .pointOn, k.kind != .midpoint { { let l = s.polyline(q); return l.count == 2 ? (l[0] + l[1]) / 2 : l[l.count / 3] }() } else { k.points.first.map(s.pos) ?? .zero }
                let p = m.screen(at), key = "\(Int(p.x / 6)),\(Int(p.y / 6))", n = stack[key, default: 0]; stack[key] = n + 1
                text(mark, CGPoint(x: p.x + 11 + CGFloat(n) * 13, y: p.y - 11), m.report.failing.contains(k.id) ? .systemRed : .systemTeal, box: false)
            }
        }
        if let (p, k) = m.snap {
            let q = m.screen(p)
            c.setStrokeColor(UIColor.systemOrange.cgColor); c.setLineWidth(1.5); c.setLineDash(phase: 0, lengths: [])
            switch k {
            case .point: c.stroke(CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18))
            case .mid: c.beginPath(); c.addLines(between: [CGPoint(x: q.x, y: q.y - 11), CGPoint(x: q.x + 10, y: q.y + 7), CGPoint(x: q.x - 10, y: q.y + 7)]); c.closePath(); c.strokePath()
            case .onCurve: c.strokeEllipse(in: CGRect(x: q.x - 9, y: q.y - 9, width: 18, height: 18))
            default: c.strokeEllipse(in: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6))
            }
            // The finger covers the end, so its size is written above.
            if let l = m.ghost.first, l.count > 1, let s0 = l.first { text(m.w.text(m.tool == .line ? (p - s0).length : 0) + (m.locked.map { $0.kind == .angle ? "  \(Int(abs($0.result.degrees)))°" : "" } ?? ""), CGPoint(x: q.x, y: q.y - 58), .systemOrange, box: true, hide: m.tool != .line) }
        }
    }
    static let marks: [SketchConstraint.Kind: String] = [.horizontal: "—", .vertical: "|", .parallel: "∥", .perpendicular: "⊥", .tangent: "⌒", .equal: "=", .midpoint: "△", .pointOn: "•", .concentric: "◎", .collinear: "⋯", .symmetric: "⋈"]
    private func text(_ t: String, _ p: CGPoint, _ color: UIColor, box: Bool, hide: Bool = false) {
        if hide { return }
        let a: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: box ? 13 : 11, weight: .semibold), .foregroundColor: color], n = t as NSString, z = n.size(withAttributes: a)
        let r = CGRect(x: p.x - z.width / 2, y: p.y - z.height / 2, width: z.width, height: z.height)
        if box { UIColor.systemBackground.withAlphaComponent(0.85).setFill(); UIBezierPath(roundedRect: r.insetBy(dx: -5, dy: -2), cornerRadius: 5).fill() }
        n.draw(in: r, withAttributes: a)
    }
}

extension SketchConstraint.Kind {
    var title: String {
        switch self {
        case .pointOn: "On Curve"; case .distance: "Dimension"; case .distanceX: "Width"; case .distanceY: "Height"; default: rawValue.capitalized
        }
    }
    var icon: String {
        switch self {
        case .horizontal: "arrow.left.and.right"; case .vertical: "arrow.up.and.down"; case .parallel: "equal"; case .perpendicular: "angle"; case .tangent: "circle.and.line.horizontal"; case .equal: "equal.square"
        case .midpoint: "arrowtriangle.up"; case .pointOn: "point.topleft.down.to.point.bottomright.curvepath"; case .concentric: "target"; case .collinear: "ellipsis"; case .symmetric: "arrow.left.and.right.righttriangle.left.righttriangle.right"
        case .distance, .distanceX, .distanceY: "ruler"; case .radius, .diameter: "circle.lefthalf.filled"; case .angle: "angle"
        }
    }
}

/// The controls around the canvas.
struct SketchControls: View {
    @ObservedObject var m: SketchModel
    @Binding var away: Bool
    @State private var importing = false
    var body: some View {
        VStack(spacing: 8) {
            Text(m.note ?? status).font(.footnote).multilineTextAlignment(.center).padding(.horizontal, 12).padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule()).foregroundStyle(m.note != nil || !m.report.solved ? .red : .secondary)
            HStack(alignment: .top) {
                Spacer()
                VStack(spacing: 6) {
                    if !m.flat { ViewCube(camera: m.w.camera, fit: { m.w.fit += 1 }) }
                    Button { m.flat.toggle() } label: { Label(m.flat ? "3D" : "Flat", systemImage: m.flat ? "rotate.3d" : "square").font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 8).background(.ultraThinMaterial, in: Capsule()) }
                        .foregroundStyle(.primary).accessibilityLabel(m.flat ? "Draw in the 3D view" : "Look straight at the sketch")
                }
            }.padding(.horizontal, 12)
            Spacer(minLength: 0)
            if [.select, .line, .rectangle, .centerRectangle, .polygon, .slot, .ellipse].contains(m.tool) {
                HStack(spacing: 10) { HoldButton(m: m, kind: .axis); HoldButton(m: m, kind: .angle); Spacer() }.padding(.horizontal, 14)
            }
            if m.tool == .spline, m.taps.count > 1 { Button("Finish Spline") { m.finishSpline(closed: false) }.buttonStyle(.borderedProminent) }
            if m.tool == .polygon { Stepper("\(m.sides) sides", value: $m.sides, in: 3...64).fixedSize().padding(8).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10)) }
            if !m.points.isEmpty || !m.curves.isEmpty || !m.texts.isEmpty { selectionBar }
            Tuck(away: $away) { toolBar }
        }
        .padding(.vertical, 8)
        .sheet(item: $m.prompt) { SketchPrompt(m: m, prompt: $0).presentationDetents([.height(300), .medium]) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "dxf") ?? .data, .data]) { if case .success(let u) = $0 { m.importDXF(u) } }
    }
    private var status: String {
        if !m.report.solved { return "Some constraints can't be met together" }
        if m.s.curves.isEmpty { return m.tool.hint }
        if m.tool == .select && m.report.freedom == 0 { return "Fully defined" }
        return m.tool.hint
    }
    private var selectionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(m.choices, id: \.self) { k in chip(k.title, k.icon) { m.apply(k) } }
                if !m.curves.isEmpty { chip("Construction", "line.diagonal.arrow") { m.toggleConstruction() }; chip("Mirror", "arrow.left.and.right") { m.tool = .mirror } }
                if m.texts.count == 1, let t = m.s.texts.first(where: { m.texts.contains($0.id) }) { chip("Edit Text", "pencil") { m.prompt = .text(t.at, t.id) } }
                ForEach(m.attached) { k in chip("Remove \(k.kind.title)", "xmark") { m.change { $0.remove(constraints: [k.id]) } } }
                chip("Delete", "trash", .red) { m.deleteSelection() }
            }.padding(.horizontal, 10)
        }
    }
    private func chip(_ t: String, _ i: String, _ c: Color = .primary, _ f: @escaping () -> Void) -> some View {
        Button(action: f) { Label(t, systemImage: i).font(.subheadline.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 9).background(.ultraThinMaterial, in: Capsule()) }.foregroundStyle(c)
    }
    private var toolBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(SketchModel.Tool.allCases) { t in
                    Button { m.tool = t } label: {
                        VStack(spacing: 3) { Image(systemName: t.icon).font(.system(size: 19)).frame(height: 22); Text(t.title).font(.system(size: 10)).lineLimit(1) }
                            .frame(minWidth: 54).padding(.vertical, 7).background(m.tool == t ? Color.orange.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    }.foregroundStyle(m.tool == t ? .orange : .primary).accessibilityAddTraits(m.tool == t ? .isSelected : [])
                }
                Divider().frame(height: 36)
                Toggle(isOn: $m.construction) { Label("Construction", systemImage: "line.diagonal.arrow").labelStyle(.iconOnly) }.toggleStyle(.button).accessibilityLabel("Draw construction lines")
                Toggle(isOn: $m.snapToGrid) { Label("Grid", systemImage: "grid").labelStyle(.iconOnly) }.toggleStyle(.button).accessibilityLabel("Snap to grid")
                Button { importing = true } label: { Image(systemName: "square.and.arrow.down").padding(8) }.accessibilityLabel("Import DXF")
            }.padding(.horizontal, 8)
        }.padding(.vertical, 4).background(.ultraThinMaterial)
    }
}

struct SketchPrompt: View {
    @ObservedObject var m: SketchModel
    let prompt: SketchModel.Prompt
    @State private var text = ""
    @State private var height = "10"
    @State private var angle = "0"
    @State private var font = "Helvetica-Bold"
    @State private var wrong: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                switch prompt {
                case .text:
                    TextField("Text", text: $text)
                    ExprField("Height", $height, m.env, m.w.design.unit); ExprField("Angle", $angle, m.env, m.w.design.unit, .angle)
                    Picker("Font", selection: $font) { ForEach(["Helvetica-Bold", "Helvetica", "Futura-Bold", "GillSans-Bold", "Courier-Bold", "Georgia-Bold", "AvenirNext-Heavy", "ChalkboardSE-Bold", "Copperplate-Bold", "Didot-Bold", "MarkerFelt-Wide", "Menlo-Bold"], id: \.self) { Text($0.replacingOccurrences(of: "-", with: " ")).tag($0) } }
                case .dimension(let c, let isNew):
                    ExprField(c.kind.title, $text, m.env, m.w.design.unit, c.kind == .angle ? .angle : .length, focus: true, submit: done)
                    if !isNew {
                        Button("Delete Dimension", role: .destructive) { m.change { $0.remove(constraints: [c.id]) }; dismiss() }
                    }
                case .fillet: ExprField("Radius", $text, m.env, m.w.design.unit, focus: true, submit: done)
                case .offset: ExprField("Distance", $text, m.env, m.w.design.unit, focus: true, submit: done); Text("Use a negative distance to go inwards.").font(.footnote).foregroundStyle(.secondary)
                }
                if let w = wrong { Text(w).foregroundStyle(.red).font(.footnote) }
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) }; ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            switch prompt {
            case .dimension(let c, _): text = c.driven ? m.number(m.s.measure(c), c.kind) : c.expr ?? ""
            case .fillet, .offset: text = m.w.design.unit == .inch ? "0.125" : "3"
            case .text(_, let id): if let t = m.s.texts.first(where: { $0.id == id }) { text = t.text; font = t.font; height = m.w.text(t.height, unit: false); angle = String(t.angle * 180 / .pi) } else { height = m.w.design.unit == .inch ? "0.5" : "10" }
            }
        }
    }
    private var title: String { switch prompt { case .dimension: "Dimension"; case .fillet: "Round Corner"; case .offset: "Offset"; case .text: "Text" } }
    private func done() {
        m.note = nil
        var ok = false
        switch prompt {
        case .dimension(let c, let isNew): ok = m.setDimension(c, text, isNew: isNew)
        case .fillet(let p): ok = m.change { try $0.fillet(corner: p, text, m.env) }
        case .offset(let c): ok = m.change { try $0.offset(c, text, m.env) }
        case .text(let p, let id):
            if let h = try? m.env.value(height), h > 0, let a = try? m.env.value(angle, .angle), !text.isEmpty { m.setText(p, id, text, height: h, font: font, angle: a * .pi / 180); ok = m.note == nil } else { m.note = "Check the text and its size." }
        }
        if ok { dismiss() } else { wrong = m.note }
    }
}

/// A field for a value or a formula, with the result shown beside it.
struct ExprField: View {
    let title: String; @Binding var text: String; let env: Evaluator; let unit: LengthUnit; let kind: Evaluator.Kind; let focus: Bool; let submit: (() -> Void)?
    @FocusState private var on: Bool
    init(_ t: String, _ b: Binding<String>, _ e: Evaluator, _ u: LengthUnit, _ k: Evaluator.Kind = .length, focus: Bool = false, submit: (() -> Void)? = nil) { title = t; _text = b; env = e; unit = u; kind = k; self.focus = focus; self.submit = submit }
    private var result: (String, Bool)? {
        do {
            let v = try env.value(text, kind)
            if Double(text) != nil { return (kind == .length ? unit.rawValue : kind == .angle ? "°" : "", true) }
            return ("= " + String(format: "%.4g", kind == .length ? v / unit.mm : v) + (kind == .length ? " \(unit.rawValue)" : kind == .angle ? "°" : ""), true)
        } catch { return (text.isEmpty ? "" : "?", false) }
    }
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            TextField(title, text: $text).multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                .focused($on).onSubmit { submit?() }.frame(maxWidth: 150)
            if let r = result { Text(r.0).foregroundStyle(r.1 ? Color.secondary : .red).font(.footnote) }
        }
        .onAppear { if focus { DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { on = true } } }
    }
}
