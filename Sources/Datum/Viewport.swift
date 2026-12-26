import DatumCore
import SceneKit
import SwiftUI

/// Finds what is under a finger.
@MainActor enum Finger {
    static func f(_ v: SIMD3<Float>) -> Vec3 { Vec3(Double(v.x), Double(v.y), Double(v.z)) }
    static func hit(_ d: Shape.Display, _ o: Vec3, _ dir: Vec3, limit: Double = .infinity) -> (t: Double, tri: Int)? {
        let fo = SIMD3<Float>(Float(o.x), Float(o.y), Float(o.z)), fd = SIMD3<Float>(Float(dir.x), Float(dir.y), Float(dir.z))
        var best: (Double, Int)?
        d.positions.withUnsafeBufferPointer { p in d.triangles.withUnsafeBufferPointer { t in
            for i in 0..<(t.count / 3) {
                let a = p[Int(t[3 * i])], e1 = p[Int(t[3 * i + 1])] - a, e2 = p[Int(t[3 * i + 2])] - a
                let h = simd_cross(fd, e2), det = simd_dot(e1, h)
                if abs(det) < 1e-12 { continue }
                let s = fo - a, u = simd_dot(s, h) / det
                if u < 0 || u > 1 { continue }
                let q = simd_cross(s, e1), v = simd_dot(fd, q) / det
                if v < 0 || u + v > 1 { continue }
                let r = Double(simd_dot(e2, q) / det)
                if r > 0, r < best?.0 ?? limit { best = (r, i) }
            }
        } }
        return best.map { ($0.0, $0.1) }
    }
    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> (Double, Double) {
        let u = Vec2(b.x - a.x, b.y - a.y), v = Vec2(p.x - a.x, p.y - a.y), l = DatumCore.dot(u, u), t = l > 0 ? max(0, min(1, DatumCore.dot(u, v) / l)) : 0
        return ((v - u * t).length, t)
    }

    enum Want { case anything, faces, edges, profiles, planes, axes, bodies }

    static func pick(_ w: Workspace, at p: CGPoint, want: Want) -> Pick? {
        let cam = w.camera, (o, dir) = cam.ray(p), hidden = { (id: String) in w.style(id).hidden }
        var near = Double.infinity, face: Pick?
        let cut = w.section
        for b in w.bodies where !hidden(b.id) {
            // Quick test against the bounding box first.
            let lo = f(b.lo) - 0.01, hi = f(b.hi) + 0.01
            let inv = 1 / dir, t1 = (lo - o) * inv, t2 = (hi - o) * inv
            let a = pointwiseMin(t1, t2).max(), z = pointwiseMax(t1, t2).min()
            if a.isFinite, z.isFinite, a > z { continue }
            var from = o, base = 0.0
            // With a section on, look only below the cutting plane.
            if let c = cut, c.height(o) > 0, let q = c.hit(o, dir) { from = q; base = (q - o).length }
            if let h = hit(b.display, from, dir), h.t + base < near { near = h.t + base; face = Pick(body: b.id, item: .face(Int(b.display.triangleFace[h.tri]))) }
        }
        let depthOf = { (q: Vec3) in DatumCore.dot(q - o, dir) }
        if want == .bodies { return face.map { Pick(body: $0.body, item: .body) } }

        // Edges and corners win over faces when the finger is close to them.
        if want == .anything || want == .edges || want == .axes {
            var best = want == .edges ? 26.0 : 13.0, e: Pick?, at = 0.0
            let slack = 6 * cam.scale + 0.01
            for b in w.bodies where !hidden(b.id) {
                for (i, l) in b.display.edges.enumerated() where l.count > 1 {
                    var prev = cam.project(f(l[0]))
                    for k in 1..<l.count {
                        let q = cam.project(f(l[k])); defer { prev = q }
                        guard let a = prev, let z = q else { continue }
                        let (d, t) = distance(p, a.0, z.0)
                        guard d < best else { continue }
                        let m = f(l[k - 1]) + (f(l[k]) - f(l[k - 1])) * t
                        // Not if it's behind the face in front.
                        guard depthOf(m) < near + slack * 3 || near == .infinity, cut.map({ $0.height(m) <= 1e-6 }) ?? true else { continue }
                        best = d; e = Pick(body: b.id, item: .edge(i)); at = depthOf(m)
                    }
                }
            }
            _ = at
            if want == .anything {
                var bv = 14.0, v: Pick?
                for b in w.bodies where !hidden(b.id) { for i in 0..<b.shape.vertexCount { if let q = b.shape.vertex(i), let s = cam.project(q) { let d = hypot(s.0.x - p.x, s.0.y - p.y); if d < bv, depthOf(q) < near + slack * 3 { bv = d; v = Pick(body: b.id, item: .vertex(i)) } } } }
                if let v { return v }
            }
            if want == .axes || want == .anything {
                for (id, s) in w.state.sketches where !w.design.hiddenSketches.contains(id) { for c in s.sketch.curves where c.isLine {
                    let l = s.sketch.polyline(c).map { cam.project(s.frame.to3D($0)) }
                    if let a = l[0], let b = l[1] { let d = distance(p, a.0, b.0).0; if d < best { best = d; e = Pick(item: .sketchLine(id, c.id)) } }
                } }
            }
            if let e { if case .edge = e.item { return e }; if want == .axes || face == nil { return e } }
            if want == .edges { return nil }
        }
        // Sketch areas: a little in front of anything they lie on.
        if want == .anything || want == .profiles || want == .planes {
            var r: Pick?, small = Double.infinity
            for g in w.regions where !w.design.hiddenSketches.contains(g.sketch) {
                guard let h = hit(g.display, o, dir), h.t < near + 0.05 + 2 * cam.scale || want == .profiles, let a = w.state.sketches[g.sketch]?.regions?.items[g.index].area, a < small else { continue }
                small = a; r = Pick(item: .region(g.sketch, g.index))
            }
            if let r { return r }
        }
        if let face { return face }
        if want == .planes || want == .anything {
            var best = Double.infinity, r: Pick?
            for (id, fr) in w.state.planes { if let q = fr.hit(o, dir), abs(fr.to2D(q).x) < planeSize(w), abs(fr.to2D(q).y) < planeSize(w), depthOf(q) < best { best = depthOf(q); r = Pick(item: .plane(id)) } }
            if want == .planes || w.bodies.isEmpty { for (pr, fr) in [(PlaneRef.xy, Frame.xy), (.xz, .xz), (.yz, .yz)] {
                if let q = fr.hit(o, dir) { let u = fr.to2D(q), s = planeSize(w); if u.x > 0, u.y > 0, u.x < s, u.y < s, depthOf(q) < best { best = depthOf(q); r = Pick(item: .origin(pr)) } }
            } }
            return r
        }
        return nil
    }
    static func planeSize(_ w: Workspace) -> Double { 90 * w.camera.scale }
}

struct Viewport: UIViewRepresentable {
    @ObservedObject var w: Workspace
    @ObservedObject var camera: Camera
    var onTap: (CGPoint) -> Void
    var showOrigin: Bool

    func makeUIView(context: Context) -> ViewportView { let v = ViewportView(w); v.onTap = onTap; return v }
    func updateUIView(_ v: ViewportView, context: Context) { v.onTap = onTap; v.showOrigin = showOrigin; v.sync() }
}

final class ViewportView: UIView, UIGestureRecognizerDelegate {
    let w: Workspace
    let scn = SCNView()
    var onTap: ((CGPoint) -> Void)?
    var showOrigin = false
    private let cam = SCNNode(), lamp = SCNNode(), world = SCNNode(), extra = SCNNode()
    private let picked = CAShapeLayer(), lines = CAShapeLayer(), grid = CAShapeLayer()
    private var nodes: [String: (key: Int, node: SCNNode)] = [:], areas: [String: SCNNode] = [:], meshNodes: [UUID: (key: Int, node: SCNNode)] = [:]
    private var areaKey = 0, faceKey = 0, pathKey = 0
    private let faceGlow = SCNNode(), pathNode = SCNNode()
    private var lastFit = 0

    init(_ w: Workspace) {
        self.w = w
        super.init(frame: .zero)
        let s = SCNScene()
        scn.scene = s; scn.antialiasingMode = .multisampling4X; scn.backgroundColor = .clear; backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.11, alpha: 1) : UIColor(red: 0.90, green: 0.92, blue: 0.94, alpha: 1) }
        scn.isPlaying = false; scn.rendersContinuously = false; scn.isUserInteractionEnabled = false
        addSubview(scn)
        cam.camera = SCNCamera(); s.rootNode.addChildNode(cam); scn.pointOfView = cam
        lamp.light = SCNLight(); lamp.light!.type = .directional; lamp.light!.intensity = 750; lamp.eulerAngles = SCNVector3(-0.5, 0.35, 0); cam.addChildNode(lamp)
        let amb = SCNNode(); amb.light = SCNLight(); amb.light!.type = .ambient; amb.light!.intensity = 420; s.rootNode.addChildNode(amb)
        for n in [world, extra, faceGlow, pathNode] { s.rootNode.addChildNode(n) }
        for l in [grid, lines, picked] { l.fillColor = nil; l.lineCap = .round; l.lineJoin = .round; layer.addSublayer(l) }
        layer.insertSublayer(grid, below: scn.layer)
        let one = UIPanGestureRecognizer(target: self, action: #selector(orbit)); one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: self, action: #selector(pan)); two.minimumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(zoom))
        let twice = UITapGestureRecognizer(target: self, action: #selector(fitAll)); twice.numberOfTapsRequired = 2; twice.numberOfTouchesRequired = 1
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        // Trackpads and mice on iPad: scroll pans.
        two.allowedScrollTypesMask = .all
        for g in [one, two, pinch, twice, tap] as [UIGestureRecognizer] { g.delegate = self; addGestureRecognizer(g) }
        isAccessibilityElement = true; accessibilityLabel = "3D view"
    }
    required init?(coder: NSCoder) { fatalError() }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool { !(a is UITapGestureRecognizer) && !(b is UITapGestureRecognizer) }

    override func layoutSubviews() {
        super.layoutSubviews()
        scn.frame = bounds
        for l in [grid, lines, picked] { l.frame = bounds }
        w.camera.size = bounds.size
        moveCamera()
    }
    @objc private func orbit(_ g: UIPanGestureRecognizer) { let t = g.translation(in: self); g.setTranslation(.zero, in: self); w.camera.stop(); if w.camera.locked == nil { w.camera.orbit(t.x, t.y) } }
    @objc private func pan(_ g: UIPanGestureRecognizer) { let t = g.translation(in: self); g.setTranslation(.zero, in: self); w.camera.stop(); w.camera.pan(t.x, t.y) }
    @objc private func zoom(_ g: UIPinchGestureRecognizer) { w.camera.stop(); w.camera.zoom(g.scale, at: g.location(in: self)); g.scale = 1 }
    @objc private func tapped(_ g: UITapGestureRecognizer) { onTap?(g.location(in: self)) }
    @objc private func fitAll() { fitNow() }

    func fitNow() {
        var lo = Vec3(repeating: .infinity), hi = -lo
        func take(_ a: SIMD3<Float>, _ b: SIMD3<Float>) { lo = pointwiseMin(lo, Finger.f(a)); hi = pointwiseMax(hi, Finger.f(b)) }
        for b in w.bodies where !w.style(b.id).hidden { take(b.lo, b.hi) }
        for m in w.design.meshes where !m.hidden { if let q = w.meshes[m.id] { let b = q.applying(m.transform).bounds; take(b.0, b.1) } }
        for r in w.regions where lo.x > hi.x || w.bodies.isEmpty { for p in r.display.positions { take(p, p) } }
        if lo.x > hi.x { lo = Vec3(repeating: -40); hi = Vec3(repeating: 40) }
        w.camera.fit(lo, hi)
    }

    // MARK: Keeping the picture up to date

    private static func hash(_ f: (inout Hasher) -> Void) -> Int { var h = Hasher(); f(&h); return h.finalize() }

    func sync() {
        SCNTransaction.begin(); SCNTransaction.animationDuration = 0
        syncBodies(); syncMeshes(); syncAreas(); syncGlow(); syncPath(); moveCamera()
        SCNTransaction.commit()
        if w.fit != lastFit, bounds.width > 0 { lastFit = w.fit; fitNow() }
        scn.setNeedsDisplay()
    }

    nonisolated static func geometry(_ p: [SIMD3<Float>], _ n: [SIMD3<Float>], _ t: [UInt32], colors: [SIMD3<Float>]? = nil) -> SCNGeometry {
        func src(_ a: [SIMD3<Float>], _ s: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            a.withUnsafeBytes { SCNGeometrySource(data: Data($0), semantic: s, vectorCount: a.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 16) }
        }
        var l = [src(p, .vertex), src(n, .normal)]
        if let c = colors { l.append(src(c, .color)) }
        return SCNGeometry(sources: l, elements: [SCNGeometryElement(data: t.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: t.count / 3, bytesPerIndex: 4)])
    }
    static func wires(_ l: [[SIMD3<Float>]], _ color: UIColor) -> SCNGeometry? {
        var p: [SIMD3<Float>] = [], i: [UInt32] = []
        for q in l where q.count > 1 { let b = UInt32(p.count); p += q; for k in 1..<UInt32(q.count) { i += [b + k - 1, b + k] } }
        guard !i.isEmpty else { return nil }
        let s = p.withUnsafeBytes { SCNGeometrySource(data: Data($0), semantic: .vertex, vectorCount: p.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 16) }
        let g = SCNGeometry(sources: [s], elements: [SCNGeometryElement(data: i.withUnsafeBytes { Data($0) }, primitiveType: .line, primitiveCount: i.count / 2, bytesPerIndex: 4)])
        let m = SCNMaterial(); m.lightingModel = .constant; m.diffuse.contents = color; g.materials = [m]
        return g
    }
    /// Drops what lies above the section plane.
    private static let cutter = """
    #pragma arguments
    float4 cutPlane;
    float cutOn;
    #pragma body
    if (cutOn > 0.5) { float4 wp = scn_frame.inverseViewTransform * float4(_surface.position, 1.0); if (dot(wp.xyz, cutPlane.xyz) > cutPlane.w) { discard_fragment(); } }
    """
    private func applySection(_ g: SCNGeometry?) {
        guard let m = g?.firstMaterial else { return }
        if w.section != nil, m.shaderModifiers == nil { m.shaderModifiers = [.surface: Self.cutter] }
        guard m.shaderModifiers != nil else { return }
        let f = w.section ?? .xy
        m.setValue(NSValue(scnVector4: SCNVector4(f.z.x, f.z.y, f.z.z, DatumCore.dot(f.o, f.z) + 1e-4)), forKey: "cutPlane")
        m.setValue(NSNumber(value: w.section == nil ? 0 : 1), forKey: "cutOn")
    }

    static func heat(_ t: Float) -> SIMD3<Float> {
        let x = max(0, min(1, t)) * 4
        return SIMD3(max(0, min(1, x - 2)), x < 3 ? min(1, x) : 4 - x, max(0, min(1, 2 - x)))
    }

    private func syncBodies() {
        var seen = Set<String>()
        for b in w.bodies {
            seen.insert(b.id)
            let st = w.style(b.id), stress = w.stress?.body == b.id ? w.stress : nil
            let key = Self.hash { $0.combine(ObjectIdentifier(b.shape)); $0.combine(st); $0.combine(stress?.exaggerate); $0.combine(stress?.study.maxStress) }
            if nodes[b.id]?.key != key {
                nodes[b.id]?.node.removeFromParentNode()
                let n = SCNNode()
                var pos = b.display.positions, colors: [SIMD3<Float>]?
                if let s = stress {
                    let limit = Float(Material.named(st.material).yield)
                    colors = pos.map { Self.heat(Float(s.study.stress(at: Finger.f($0))) / limit) }
                    pos = pos.map { $0 + s.study.shift(at: Finger.f($0)) * Float(s.exaggerate) }
                }
                let g = Self.geometry(pos, b.display.normals, b.display.triangles, colors: colors), m = SCNMaterial(), c = st.look.rgb
                m.lightingModel = .blinn
                m.diffuse.contents = stress != nil ? UIColor.white : UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
                m.specular.contents = UIColor(white: CGFloat(0.12 + 0.6 * st.look.metal), alpha: 1); m.shininess = CGFloat(1 - st.look.rough) * 0.6 + 0.02
                m.transparency = CGFloat(st.look.opacity); m.isDoubleSided = true
                g.materials = [m]
                n.geometry = g
                if stress == nil, let e = Self.wires(b.display.edges, UIColor(white: 0.08, alpha: 1)) { let k = SCNNode(geometry: e); k.name = "edges"; k.renderingOrder = 1; n.addChildNode(k) }
                world.addChildNode(n)
                nodes[b.id] = (key, n)
            }
            let n = nodes[b.id]!.node
            n.isHidden = st.hidden
            n.opacity = w.sketching != nil ? 0.45 : 1
            applySection(n.geometry); for k in n.childNodes { applySection(k.geometry) }
        }
        for (id, n) in nodes where !seen.contains(id) { n.node.removeFromParentNode(); nodes[id] = nil }
    }
    private func syncMeshes() {
        var seen = Set<UUID>()
        for m in w.design.meshes {
            guard let q = w.meshes[m.id] else { continue }
            seen.insert(m.id)
            let key = Self.hash { $0.combine(q.positions.count); $0.combine(q.triangles.count) }
            if meshNodes[m.id]?.key != key {
                meshNodes[m.id]?.node.removeFromParentNode()
                let hasColor = q.colors.count == q.positions.count
                let g = Self.geometry(q.positions, q.normals, q.triangles, colors: hasColor ? q.colors.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) / 255 } : nil), t = SCNMaterial()
                t.lightingModel = .lambert; t.diffuse.contents = hasColor ? UIColor.white : UIColor(red: 0.72, green: 0.63, blue: 0.5, alpha: 1); t.isDoubleSided = true
                g.materials = [t]
                let n = SCNNode(geometry: g); extra.addChildNode(n); meshNodes[m.id] = (key, n)
            }
            let n = meshNodes[m.id]!.node, t = m.transform.m.map(Float.init)
            n.simdTransform = simd_float4x4(columns: (SIMD4(t[0], t[4], t[8], 0), SIMD4(t[1], t[5], t[9], 0), SIMD4(t[2], t[6], t[10], 0), SIMD4(t[3], t[7], t[11], 1)))
            n.isHidden = m.hidden; n.opacity = w.sketching != nil ? 0.45 : 1
            applySection(n.geometry)
        }
        for (id, n) in meshNodes where !seen.contains(id) { n.node.removeFromParentNode(); meshNodes[id] = nil }
    }
    private func syncAreas() {
        let sel = Set(w.selection)
        let key = Self.hash { h in
            for r in w.regions { h.combine(r.sketch); h.combine(r.index); h.combine(r.display.positions.count); h.combine(r.display.positions.first) }
            h.combine(w.design.hiddenSketches); h.combine(sel); h.combine(w.sketching)
        }
        guard key != areaKey else { return }
        areaKey = key
        areas.values.forEach { $0.removeFromParentNode() }; areas = [:]
        for r in w.regions where !w.design.hiddenSketches.contains(r.sketch) && r.sketch != w.sketching {
            let on = sel.contains(Pick(item: .region(r.sketch, r.index)))
            let g = Self.geometry(r.display.positions, r.display.normals, r.display.triangles), m = SCNMaterial()
            m.lightingModel = .constant; m.diffuse.contents = on ? UIColor.systemOrange : UIColor.systemBlue; m.transparency = on ? 0.55 : 0.16; m.isDoubleSided = true; m.writesToDepthBuffer = false
            g.materials = [m]
            let n = SCNNode(geometry: g); n.renderingOrder = 5; extra.addChildNode(n); areas["\(r.sketch)\(r.index)"] = n
        }
    }
    /// Tints selected faces.
    private func syncGlow() {
        let key = Self.hash { h in h.combine(w.selection); for b in w.bodies { h.combine(ObjectIdentifier(b.shape)) } }
        guard key != faceKey else { return }
        faceKey = key
        faceGlow.childNodes.forEach { $0.removeFromParentNode() }
        for b in w.bodies {
            let whole = w.selection.contains(Pick(body: b.id, item: .body))
            let f = Set(w.selection.compactMap { p -> Int32? in if p.body == b.id, case .face(let i) = p.item { Int32(i) } else { nil } })
            guard whole || !f.isEmpty else { continue }
            var t: [UInt32] = []
            for (i, q) in b.display.triangleFace.enumerated() where whole || f.contains(q) { t += b.display.triangles[(3 * i)..<(3 * i + 3)] }
            let lift = simd_length(b.hi - b.lo) * 0.0004
            let g = Self.geometry(zip(b.display.positions, b.display.normals).map { $0 + $1 * lift }, b.display.normals, t), m = SCNMaterial()
            m.lightingModel = .constant; m.diffuse.contents = UIColor.systemOrange; m.transparency = 0.5; m.isDoubleSided = true; m.writesToDepthBuffer = false; g.materials = [m]
            let n = SCNNode(geometry: g); n.renderingOrder = 6; faceGlow.addChildNode(n)
        }
    }
    private func syncPath() {
        let key = Self.hash { $0.combine(w.toolpath?.moves.count); $0.combine(w.toolpath?.setup) }
        guard key != pathKey else { return }
        pathKey = key
        pathNode.childNodes.forEach { $0.removeFromParentNode() }
        guard let t = w.toolpath else { return }
        var cut: [[SIMD3<Float>]] = [], fast: [[SIMD3<Float>]] = [], last = SIMD3<Float>(0, 0, Float(t.setup.safe))
        for m in t.moves { let p = SIMD3<Float>(Float(m.p.x), Float(m.p.y), Float(m.p.z)); if m.rapid { fast.append([last, p]) } else { cut.append([last, p]) }; last = p }
        for (l, c) in [(cut, UIColor.systemBlue), (fast, UIColor.systemRed)] { if let g = Self.wires(l, c) { pathNode.addChildNode(SCNNode(geometry: g)) } }
    }
    func placePath(_ o: Vec3) { pathNode.simdPosition = SIMD3(Float(o.x), Float(o.y), Float(o.z)) }

    private func moveCamera() {
        guard bounds.width > 0 else { return }
        let c = w.camera, a = c.axes, e = c.eye, k = cam.camera!
        func v(_ p: Vec3) -> SIMD4<Float> { SIMD4(Float(p.x), Float(p.y), Float(p.z), 0) }
        cam.simdTransform = simd_float4x4(columns: (v(a.right), v(a.up), v(a.back), SIMD4(Float(e.x), Float(e.y), Float(e.z), 1)))
        let persp = c.perspective && c.locked == nil
        k.usesOrthographicProjection = !persp
        k.orthographicScale = c.scale * bounds.height / 2
        k.projectionDirection = .vertical; k.fieldOfView = Camera.fov * 180 / .pi
        // Depth precision is limited, so the range follows the zoom.
        if persp { k.zNear = max(0.01, c.distance * 0.02); k.zFar = c.distance * 60 } else { let r = max(3000, c.scale * 4000); k.zNear = max(1, c.distance - r); k.zFar = c.distance + r }
        if let t = w.toolpath, let b = w.bodies.first(where: { $0.id == pathBody }) ?? w.bodies.first { _ = t; placePath(Vec3(Double(b.lo.x + b.hi.x) / 2, Double(b.lo.y + b.hi.y) / 2, Double(b.hi.z))) }
        drawOverlay()
    }
    var pathBody: String? { w.toolpath == nil ? nil : w.visible.first?.id }

    /// Selected edges, sketches, planes and the origin, drawn on top.
    private func drawOverlay() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let cam = w.camera, sel = UIBezierPath(), ln = UIBezierPath(), gr = UIBezierPath()
        func stroke(_ l: [Vec3], _ p: UIBezierPath, close: Bool = false) {
            var on = false
            for q in l { guard let s = cam.project(q)?.0, abs(s.x) < 1e5, abs(s.y) < 1e5 else { on = false; continue }; if on { p.addLine(to: s) } else { p.move(to: s); on = true } }
            if close && on { p.close() }
        }
        for p in w.selection {
            switch p.item {
            case .edge(let i): if let b = w.bodies.first(where: { $0.id == p.body }), i < b.display.edges.count { stroke(b.display.edges[i].map(Finger.f), sel) }
            case .vertex(let i): if let q = w.state.body(p.body)?.vertex(i), let s = cam.project(q)?.0 { sel.move(to: CGPoint(x: s.x + 6, y: s.y)); sel.addArc(withCenter: s, radius: 6, startAngle: 0, endAngle: 2 * .pi, clockwise: true) }
            case .sketchLine(let id, let c): if let s = w.state.sketches[id], let k = s.sketch.curve(c) { stroke(s.sketch.polyline(k).map(s.frame.to3D), sel) }
            case .plane, .origin: if let r = w.plane(p), let f = try? Builder.frame(r, w.state) { stroke(square(f, full: p.item != .origin(r)), sel, close: true) }
            default: break
            }
        }
        for (id, s) in w.state.sketches where !w.design.hiddenSketches.contains(id) && id != w.sketching {
            for c in s.sketch.curves where !c.construction { stroke(s.sketch.polyline(c, steps: 48).map(s.frame.to3D), ln) }
        }
        for (_, f) in w.state.planes where w.sketching == nil { stroke(square(f, full: true), ln, close: true) }
        if showOrigin || (w.bodies.isEmpty && w.design.meshes.isEmpty && w.sketching == nil && w.state.sketches.isEmpty) { for f in [Frame.xy, .xz, .yz] { stroke(square(f, full: false), ln, close: true) } }
        // Ground grid.
        if cam.locked == nil {
            let step = pow(10, (log10(cam.scale * 60)).rounded(.up)), n = 10
            for i in -n...n { let v = Double(i) * step, e = Double(n) * step; stroke([Vec3(v, -e, 0), Vec3(v, e, 0)], gr); stroke([Vec3(-e, v, 0), Vec3(e, v, 0)], gr) }
        }
        picked.path = sel.cgPath; picked.strokeColor = UIColor.systemOrange.cgColor; picked.lineWidth = 3.5
        lines.path = ln.cgPath; lines.strokeColor = UIColor.systemBlue.resolvedColor(with: traitCollection).cgColor; lines.lineWidth = 1.2
        grid.path = gr.cgPath; grid.strokeColor = UIColor.gray.withAlphaComponent(0.25).cgColor; grid.lineWidth = 0.5
        CATransaction.commit()
    }
    private func square(_ f: Frame, full: Bool) -> [Vec3] {
        let s = Finger.planeSize(w), a = full ? -s : 0
        return [Vec2(a, a), Vec2(s, a), Vec2(s, s), Vec2(a, s)].map(f.to3D)
    }
    func snapshot() -> UIImage { scn.snapshot() }
}
