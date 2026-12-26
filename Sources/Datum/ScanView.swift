import ARKit
import DatumCore
import ModelIO
import RealityKit
import _RealityKit_SwiftUI
import SceneKit
import SwiftUI

/// Picks a way to scan, then hands back a mesh in millimetres with +Z up.
struct ScanView: View {
    var done: (TriMesh, String, URL?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode?
    enum Mode: Hashable { case photo, depth(DepthScanner.Range), front }
    static var hasLiDAR: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Object, best detail", "camera.aperture", "Walk around an object while the camera takes photos. Makes a colored model with fine detail. For things from a mug to a chair.", ObjectCaptureSession.isSupported, .photo)
                } footer: { if !ObjectCaptureSession.isSupported { Text("This needs an iPhone or iPad Pro with LiDAR.") } }
                Section("LiDAR, instant") {
                    ForEach(DepthScanner.Range.allCases, id: \.self) { r in row(r.title, r.icon, r.about, Self.hasLiDAR, .depth(r)) }
                }
                Section("Front camera") { row("Face or small object", "face.smiling", "Uses the Face ID sensor at 20 to 60 cm. Keep the subject still and move the phone around it.", ARFaceTrackingConfiguration.isSupported && ARFaceTrackingConfiguration.supportsWorldTracking, .front) }
                Section { Text("LiDAR is good for size and rough shape: expect errors of about 5 to 10 mm. Object capture is usually finer. Check important sizes with calipers.").font(.footnote).foregroundStyle(.secondary) }
            }
            .navigationTitle("3D Scan").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fullScreenCover(item: Binding(get: { mode.map { Wrapped(m: $0) } }, set: { mode = $0?.m })) { x in
                switch x.m {
                case .photo: ObjectScanView { m, u in mode = nil; dismiss(); done(m, "Scan", u) }
                case .depth(let r): DepthScanView(range: r, front: false) { m in mode = nil; dismiss(); done(m, "Scan", nil) }
                case .front: DepthScanView(range: .small, front: true) { m in mode = nil; dismiss(); done(m, "Scan", nil) }
                }
            }
        }
    }
    struct Wrapped: Identifiable { var m: Mode; var id: Mode { m } }
    private func row(_ t: String, _ i: String, _ about: String, _ ok: Bool, _ m: Mode) -> some View {
        Button { mode = m } label: { HStack(spacing: 14) { Image(systemName: i).font(.title2).frame(width: 34); VStack(alignment: .leading, spacing: 3) { Text(t).font(.headline); Text(about).font(.footnote).foregroundStyle(.secondary) } } }.disabled(!ok).foregroundStyle(.primary)
    }
}

// MARK: Depth fusion

final class DepthScanner: NSObject, ObservableObject, ARSessionDelegate, @unchecked Sendable {
    enum Range: CaseIterable, Hashable {
        case small, medium, large, room
        var title: String { switch self { case .small: "Small, up to 40 cm"; case .medium: "Medium, up to 1.2 m"; case .large: "Large, up to 3 m"; case .room: "Room" } }
        var icon: String { switch self { case .small: "cube"; case .medium: "chair"; case .large: "sofa"; case .room: "house" } }
        var about: String { switch self { case .small: "3 mm grid. Point at the object, then circle it."; case .medium: "5 mm grid."; case .large: "10 mm grid."; case .room: "20 mm grid. Walk slowly along the walls." } }
        var voxel: Float { switch self { case .small: 0.003; case .medium: 0.005; case .large: 0.01; case .room: 0.02 } }
        var half: Float? { switch self { case .small: 0.22; case .medium: 0.65; case .large: 1.6; case .room: nil } }
        var far: Float { switch self { case .small: 1; case .medium: 2; case .large: 4; case .room: 5 } }
    }
    let range: Range, front: Bool, session = ARSession()
    @Published var running = false
    @Published var message = "Point at the middle of the object and press Start."
    @Published var preview: TriMesh?
    @Published var pictures = 0
    private let queue = DispatchQueue(label: "datum.scan", qos: .userInitiated), lock = NSLock()
    private var volume: ScanVolume, busy = false, active = false, lastMesh = Date.distantPast, wait = 1.2, lastPose: simd_float4x4?

    init(_ r: Range, front: Bool) {
        range = r; self.front = front
        volume = ScanVolume(voxel: front ? 0.002 : r.voxel, maxBlocks: 22_000)
        super.init()
        session.delegate = self; session.delegateQueue = DispatchQueue(label: "datum.ar")
    }
    func open() {
        session.delegate = self
        if front {
            let c = ARFaceTrackingConfiguration(); c.isWorldTrackingEnabled = true; c.isLightEstimationEnabled = false
            session.run(c, options: [.resetTracking, .removeExistingAnchors])
        } else {
            let c = ARWorldTrackingConfiguration(); c.frameSemantics = .sceneDepth; c.environmentTexturing = .none; c.isAutoFocusEnabled = true
            session.run(c, options: [.resetTracking, .removeExistingAnchors])
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }
    func close() { lock.withLock { active = false }; session.pause(); UIApplication.shared.isIdleTimerDisabled = false }
    func start() {
        guard let f = session.currentFrame else { message = "The camera isn't ready yet."; return }
        if volume.box == nil, let h = front ? 0.25 : range.half {
            guard let p = picture(f, far: 6), let z = centre(p) else { message = "No distance reading in the middle. Move a little closer."; return }
            let c = p.t + p.r.2 * (z + h * 0.5)
            queue.sync { volume.box = (c - h, c + h) }
        }
        lock.withLock { active = true; lastPose = nil }
        running = true; message = "Move slowly around it. Cover the top and all sides."
    }
    func pause() { lock.withLock { active = false }; running = false; message = "Paused. Continue, or finish the scan." }
    func reset() { pause(); queue.async { self.volume = ScanVolume(voxel: self.volume.voxel, maxBlocks: 22_000) }; preview = nil; pictures = 0; message = "Point at the middle of the object and press Start." }

    private func centre(_ p: ScanVolume.Picture) -> Float? {
        var l: [Float] = []
        for v in (p.height / 2 - 8)...(p.height / 2 + 8) { for u in (p.width / 2 - 8)...(p.width / 2 + 8) { let z = p.depth[v * p.width + u]; if z > 0.05 { l.append(z) } } }
        return l.count > 40 ? l.sorted()[l.count / 2] : nil
    }

    func session(_ s: ARSession, didFailWithError e: Error) {
        let denied = (e as? ARError)?.code == .cameraUnauthorized
        lock.withLock { active = false }
        DispatchQueue.main.async { self.running = false; self.message = denied ? "Datum may not use the camera. Allow it in Settings › Apps › Datum." : "The camera stopped: \(e.localizedDescription)" }
    }
    func session(_ s: ARSession, didUpdate f: ARFrame) {
        let go = lock.withLock { () -> Bool in guard active, !busy else { return false }; busy = true; return true }
        guard go else { return }
        func skip(_ m: String?) { lock.withLock { busy = false }; if let m { DispatchQueue.main.async { if self.running, self.message != m { self.message = m } } } }
        guard case .normal = f.camera.trackingState else { skip("Tracking is lost. Go back to a part you already scanned."); return }
        // Wait until the camera has moved a little, and skip pictures blurred by fast motion.
        if let l = lastPose {
            let d = simd_length(simd_make_float3(f.camera.transform.columns.3 - l.columns.3)), a = simd_dot(simd_make_float3(f.camera.transform.columns.2), simd_make_float3(l.columns.2))
            if d < 0.004 && a > 0.9999 { skip(nil); return }
            if d > 0.12 { lastPose = f.camera.transform; skip("Slower, please."); return }
        }
        lastPose = f.camera.transform
        guard let p = picture(f, far: front ? 0.8 : range.far) else { skip(nil); return }
        let far = front ? 0.8 : range.far
        queue.async {
            self.volume.add(p, near: self.front ? 0.12 : 0.2, far: far)
            var m: TriMesh?
            if Date().timeIntervalSince(self.lastMesh) > self.wait { let t = Date(); m = self.volume.mesh(); self.wait = max(1.2, Date().timeIntervalSince(t) * 5); self.lastMesh = Date() }
            let full = self.volume.isFull
            self.lock.withLock { self.busy = false }
            DispatchQueue.main.async { self.pictures += 1; if let m { self.preview = m }; if full { self.message = "Memory for this scan is full. Finish it, or start over with a larger size." } else if self.running, self.message.hasPrefix("Tracking") || self.message.hasPrefix("Slower") { self.message = "Move slowly around it. Cover the top and all sides." } }
        }
    }

    /// Copies depth and colour out of a frame.
    private func picture(_ f: ARFrame, far: Float) -> ScanVolume.Picture? {
        let map: CVPixelBuffer, sure: CVPixelBuffer?
        if front {
            guard let d = f.capturedDepthData else { return nil }
            map = (d.depthDataType == kCVPixelFormatType_DepthFloat32 ? d : d.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)).depthDataMap; sure = nil
        } else { guard let d = f.sceneDepth else { return nil }; map = d.depthMap; sure = d.confidenceMap }
        CVPixelBufferLockBaseAddress(map, .readOnly); defer { CVPixelBufferUnlockBaseAddress(map, .readOnly) }
        // The front sensor is sharper than needed, so take every second value.
        let k = front ? 2 : 1, w = CVPixelBufferGetWidth(map) / k, h = CVPixelBufferGetHeight(map) / k, row = CVPixelBufferGetBytesPerRow(map)
        guard let base = CVPixelBufferGetBaseAddress(map) else { return nil }
        var depth = [Float](repeating: 0, count: w * h)
        for v in 0..<h { let r = (base + v * k * row).assumingMemoryBound(to: Float32.self); for u in 0..<w { let z = r[u * k]; depth[v * w + u] = z.isFinite && z < far ? z : 0 } }
        if let c = sure {
            CVPixelBufferLockBaseAddress(c, .readOnly); defer { CVPixelBufferUnlockBaseAddress(c, .readOnly) }
            if let b = CVPixelBufferGetBaseAddress(c), CVPixelBufferGetWidth(c) == w { let r = CVPixelBufferGetBytesPerRow(c); for v in 0..<h { let q = (b + v * r).assumingMemoryBound(to: UInt8.self); for u in 0..<w where q[u] < 1 { depth[v * w + u] = 0 } } }
        }
        var color: [SIMD3<UInt8>] = []
        let im = f.capturedImage
        CVPixelBufferLockBaseAddress(im, .readOnly); defer { CVPixelBufferUnlockBaseAddress(im, .readOnly) }
        if CVPixelBufferGetPlaneCount(im) >= 2, let yb = CVPixelBufferGetBaseAddressOfPlane(im, 0), let cb = CVPixelBufferGetBaseAddressOfPlane(im, 1) {
            let iw = CVPixelBufferGetWidth(im), ih = CVPixelBufferGetHeight(im), yr = CVPixelBufferGetBytesPerRowOfPlane(im, 0), cr = CVPixelBufferGetBytesPerRowOfPlane(im, 1)
            color.reserveCapacity(w * h)
            for v in 0..<h { for u in 0..<w {
                let x = min(iw - 1, (2 * u + 1) * iw / (2 * w)), y = min(ih - 1, (2 * v + 1) * ih / (2 * h))
                let Y = Float(yb.load(fromByteOffset: y * yr + x, as: UInt8.self)), o = (y / 2) * cr + (x / 2) * 2
                let B = Float(cb.load(fromByteOffset: o, as: UInt8.self)) - 128, R = Float(cb.load(fromByteOffset: o + 1, as: UInt8.self)) - 128
                func c(_ q: Float) -> UInt8 { UInt8(max(0, min(255, q))) }
                color.append(SIMD3(c(Y + 1.402 * R), c(Y - 0.344 * B - 0.714 * R), c(Y + 1.772 * B)))
            } }
        }
        let i = f.camera.intrinsics, sx = Float(w) / Float(f.camera.imageResolution.width), sy = Float(h) / Float(f.camera.imageResolution.height), t = f.camera.transform
        func col(_ c: SIMD4<Float>) -> SIMD3<Float> { SIMD3(c.x, c.y, c.z) }
        return .init(width: w, height: h, depth: depth, color: color, fx: i[0][0] * sx, fy: i[1][1] * sy, cx: i[2][0] * sx, cy: i[2][1] * sy, r: (col(t.columns.0), -col(t.columns.1), -col(t.columns.2)), t: col(t.columns.3))
    }

    func finish(_ f: @escaping (TriMesh?) -> Void) {
        pause(); message = "Making the mesh…"
        queue.async {
            var m = self.volume.mesh(minWeight: 3)
            m = m.keepingLargeParts(self.range == .room ? 0.02 : 0.05).smoothed(2)
            let out = m.triangleCount > 100 ? m.uprightMillimetres() : nil
            DispatchQueue.main.async { f(out) }
        }
    }
}

extension TriMesh {
    /// ARKit works in metres with +Y up; designs use millimetres with +Z up, standing on the ground plane.
    func uprightMillimetres() -> TriMesh {
        var m = self
        m.positions = positions.map { SIMD3($0.x, -$0.z, $0.y) * 1000 }
        let (a, b) = m.bounds, o = SIMD3((a.x + b.x) / 2, (a.y + b.y) / 2, a.z)
        m.positions = m.positions.map { $0 - o }
        return m
    }
}

struct DepthScanView: View {
    @StateObject private var s: DepthScanner
    var done: (TriMesh) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var finishing = false
    @State private var failed = false
    init(range: DepthScanner.Range, front: Bool, done: @escaping (TriMesh) -> Void) { _s = StateObject(wrappedValue: DepthScanner(range, front: front)); self.done = done }
    var body: some View {
        ZStack {
            ScanCamera(s: s).ignoresSafeArea()
            if !s.running && s.pictures == 0 { Image(systemName: "viewfinder").font(.system(size: 90, weight: .ultraLight)).foregroundStyle(.white.opacity(0.9)).accessibilityHidden(true) }
            VStack {
                HStack { Button("Cancel") { dismiss() }.buttonStyle(.bordered).tint(.white); Spacer(); if s.pictures > 0 { Text("\(s.preview?.triangleCount ?? 0) triangles").font(.footnote.monospacedDigit()).foregroundStyle(.white) } }
                Text(failed ? "Not enough was scanned. Get closer and cover more sides." : s.message).font(.subheadline).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.55), in: Capsule()).multilineTextAlignment(.center)
                Spacer()
                HStack(spacing: 26) {
                    if s.pictures > 0 && !s.running { Button("Start Over") { failed = false; s.reset() }.buttonStyle(.bordered).tint(.white) }
                    Button { failed = false; s.running ? s.pause() : s.start() } label: { ZStack { Circle().stroke(.white, lineWidth: 5).frame(width: 74, height: 74); if s.running { RoundedRectangle(cornerRadius: 6).fill(.red).frame(width: 30, height: 30) } else { Circle().fill(.red).frame(width: 60, height: 60) } } }.accessibilityLabel(s.running ? "Pause" : "Start")
                    if s.pictures > 0 && !s.running { Button("Finish") { finishing = true; s.finish { m in finishing = false; if let m { done(m) } else { failed = true } } }.buttonStyle(.borderedProminent) }
                }.padding(.bottom, 20).disabled(finishing)
            }.padding(.horizontal)
            if finishing { ProgressView().controlSize(.large).tint(.white) }
        }.onAppear { s.open() }.onDisappear { s.close() }.statusBarHidden()
    }
}
struct ScanCamera: UIViewRepresentable {
    @ObservedObject var s: DepthScanner
    final class Coordinator { let node = SCNNode(); var count = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> ARSCNView { let v = ARSCNView(); v.session = s.session; v.automaticallyUpdatesLighting = false; v.autoenablesDefaultLighting = true; v.scene.rootNode.addChildNode(context.coordinator.node); return v }
    func updateUIView(_ v: ARSCNView, context: Context) {
        let c = context.coordinator
        guard let m = s.preview else { c.node.geometry = nil; c.count = 0; return }
        guard m.triangles.count != c.count else { return }
        c.count = m.triangles.count
        guard !m.triangles.isEmpty else { c.node.geometry = nil; return }
        let g = ViewportView.geometry(m.positions, m.normals, m.triangles), t = SCNMaterial()
        t.lightingModel = .lambert; t.diffuse.contents = UIColor.systemOrange; t.transparency = 0.6; t.isDoubleSided = true; g.materials = [t]
        c.node.geometry = g
    }
}

// MARK: Object capture

@MainActor final class ObjectScanner: ObservableObject {
    @Published var session: ObjectCaptureSession?
    @Published var progress: Double?
    @Published var problem: String?
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("capture-\(UUID().uuidString)")
    private var work: Task<Void, Never>?
    var images: URL { folder.appendingPathComponent("images") }
    func open() {
        guard session == nil else { return }
        do {
            for d in ["images", "steps"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(d), withIntermediateDirectories: true) }
            var c = ObjectCaptureSession.Configuration(); c.checkpointDirectory = folder.appendingPathComponent("steps")
            let s = ObjectCaptureSession(); s.start(imagesDirectory: images, configuration: c); session = s
            UIApplication.shared.isIdleTimerDisabled = true
        } catch { problem = error.localizedDescription }
    }
    func close() { work?.cancel(); session?.cancel(); session = nil; UIApplication.shared.isIdleTimerDisabled = false; try? FileManager.default.removeItem(at: folder) }
    func build(_ f: @escaping (TriMesh, URL) -> Void) {
        guard work == nil else { return }
        session = nil; progress = 0
        let from = images, steps = folder.appendingPathComponent("steps"), out = FileManager.default.temporaryDirectory.appendingPathComponent("Scan-\(UUID().uuidString.prefix(6)).usdz")
        work = Task {
            do {
                var c = PhotogrammetrySession.Configuration(); c.checkpointDirectory = steps
                let p = try PhotogrammetrySession(input: from, configuration: c)
                try p.process(requests: [.modelFile(url: out, detail: .reduced)])
                for try await o in p.outputs {
                    switch o {
                    case .requestProgress(_, let x): progress = x
                    case .requestError(_, let e): throw e
                    case .processingCancelled: return
                    case .processingComplete:
                        let m = try await Task.detached { try TriMesh.usd(out).uprightMillimetres() }.value
                        f(m, out); return
                    default: break
                    }
                }
            } catch { if !Task.isCancelled { problem = "The model couldn't be made: \(error.localizedDescription)" }; progress = nil }
        }
    }
}

struct ObjectScanView: View {
    var done: (TriMesh, URL) -> Void
    @StateObject private var s = ObjectScanner()
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let p = s.progress {
                VStack(spacing: 16) { ProgressView(value: p).frame(width: 240); Text("Making the model, \(Int(p * 100))%").foregroundStyle(.white); Text("Keep Datum open. This takes a few minutes.").font(.footnote).foregroundStyle(.gray) }
            } else if let q = s.session { ObjectCaptureView(session: q).ignoresSafeArea(); ObjectScanControls(q: q, build: { s.build(done) }) }
            if let e = s.problem { Text(e).foregroundStyle(.white).padding().background(.red.opacity(0.7), in: RoundedRectangle(cornerRadius: 12)).padding() }
            VStack { HStack { Button("Cancel") { dismiss() }.buttonStyle(.bordered).tint(.white); Spacer() }; Spacer() }.padding(.horizontal)
        }.onAppear { s.open() }.onDisappear { s.close() }.environment(\.colorScheme, .dark)
    }
}
struct ObjectScanControls: View {
    /// ObjectCaptureSession is observable, so reading it here keeps the controls current.
    var q: ObjectCaptureSession
    var build: () -> Void
    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Text(hint).font(.subheadline).foregroundStyle(.white).multilineTextAlignment(.center).padding(.horizontal, 14).padding(.vertical, 8).background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
            switch q.state {
            case .ready: Button("Find Object") { _ = q.startDetecting() }.buttonStyle(.borderedProminent).controlSize(.large)
            case .detecting: HStack { Button("Try Again") { q.resetDetection() }.buttonStyle(.bordered).tint(.white); Button("Start Capture") { q.startCapturing() }.buttonStyle(.borderedProminent) }.controlSize(.large)
            case .capturing:
                Text("\(q.numberOfShotsTaken) of \(q.maximumNumberOfInputImages) photos").font(.footnote.monospacedDigit()).foregroundStyle(.white)
                HStack {
                    if q.userCompletedScanPass { Button("Another Height") { q.beginNewScanPass() }.buttonStyle(.bordered).tint(.white); if !q.feedback.contains(.objectNotFlippable) { Button("Flip Object") { q.beginNewScanPassAfterFlip() }.buttonStyle(.bordered).tint(.white) } }
                    Button("Finish") { q.finish() }.buttonStyle(.borderedProminent).disabled(q.numberOfShotsTaken < 10)
                }.controlSize(.large)
            default: EmptyView()
            }
        }.padding(.bottom, 24).padding(.horizontal)
        .task { for await x in q.stateUpdates { if case .completed = x { build(); return } } }
    }
    private var hint: String {
        if case .failed(let e) = q.state { return e.localizedDescription }
        for (f, t) in [(ObjectCaptureSession.Feedback.movingTooFast, "Slower, please."), (.objectTooClose, "Move back a little."), (.objectTooFar, "Move closer."), (.environmentTooDark, "It's too dark here."), (.environmentLowLight, "More light would help."), (.outOfFieldOfView, "Aim at the object.")] where q.feedback.contains(f) { return t }
        switch q.state {
        case .initializing: return "Starting the camera…"
        case .ready: return "Put the object in the middle, with space to walk around it."
        case .detecting: return "Adjust the box so it holds the whole object."
        case .capturing: return q.userCompletedScanPass ? "All around. Add another height, flip the object to scan underneath, or finish." : "Walk slowly around the object until the ring is full."
        case .finishing: return "Saving the photos…"
        default: return ""
        }
    }
}

extension TriMesh {
    /// Reads USDZ and other Model I/O files, turning textures into point colours. Keeps the file's own units.
    static func usd(_ u: URL) throws -> TriMesh {
        let a = MDLAsset(url: u)
        a.loadTextures()
        var out = TriMesh()
        for case let m as MDLMesh in a.childObjects(of: MDLMesh.self) {
            let t = MDLTransform.globalTransform(with: m, atTime: 0)
            guard let p = m.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3) else { continue }
            let uv = m.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2)
            var q = TriMesh()
            for i in 0..<m.vertexCount { let v = (p.dataStart + i * p.stride).assumingMemoryBound(to: Float.self), w = t * SIMD4(v[0], v[1], v[2], 1); q.positions.append(SIMD3(w.x, w.y, w.z)) }
            var colors = [SIMD3<UInt8>](repeating: SIMD3(184, 160, 128), count: m.vertexCount), colored = false
            for case let s as MDLSubmesh in m.submeshes ?? [] {
                let b = s.indexBuffer(asIndexType: .uInt32), map = b.map(), ix = map.bytes.assumingMemoryBound(to: UInt32.self), n = s.indexCount
                switch s.geometryType {
                case .triangles: for i in 0..<(n / 3 * 3) { q.triangles.append(ix[i]) }
                case .quads: for i in stride(from: 0, to: n - 3, by: 4) { q.triangles += [ix[i], ix[i + 1], ix[i + 2], ix[i], ix[i + 2], ix[i + 3]] }
                default: continue
                }
                guard let uv, let tex = s.material?.property(with: .baseColor)?.textureSamplerValue?.texture, let d = tex.texelDataWithBottomLeftOrigin(), tex.channelEncoding == .uInt8 else { continue }
                let w = Int(tex.dimensions.x), h = Int(tex.dimensions.y), c = Int(tex.channelCount), row = tex.rowStride
                guard c >= 3, w > 0, h > 0 else { continue }
                colored = true
                d.withUnsafeBytes { px in for i in 0..<n {
                    let v = Int(ix[i]), f = (uv.dataStart + v * uv.stride).assumingMemoryBound(to: Float.self)
                    guard f[0].isFinite, f[1].isFinite else { continue }
                    let x = min(w - 1, max(0, Int((f[0] - floor(f[0])) * Float(w)))), y = min(h - 1, max(0, Int((f[1] - floor(f[1])) * Float(h)))), o = y * row + x * c
                    if o + 2 < px.count { colors[v] = SIMD3(px[o], px[o + 1], px[o + 2]) }
                } }
            }
            if colored { q.colors = colors }
            if out.positions.isEmpty { out = q } else { out.append(q) }
        }
        guard !out.triangles.isEmpty else { throw Failure("There is no mesh in this file") }
        let (lo, hi) = out.bounds
        return out.welded(max(1e-6, simd_length(hi - lo) * 1e-6))
    }
}
