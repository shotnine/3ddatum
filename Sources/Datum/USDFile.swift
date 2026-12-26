#if canImport(DatumCore)
import DatumCore
#endif
import ModelIO
import SceneKit
#if canImport(UIKit)
import UIKit
private typealias PlatformColor = UIColor
#else
import AppKit
private typealias PlatformColor = NSColor
#endif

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

enum USDFile {
    /// Writes bodies in millimetres with +Z up as a USDZ in metres with +Y up.
    static func write(_ l: [(positions: [SIMD3<Float>], normals: [SIMD3<Float>], triangles: [UInt32], rgb: SIMD3<Float>)], to u: URL) throws {
        let s = SCNScene()
        for b in l {
            let g = geometry(b.positions.map { SIMD3($0.x, $0.z, -$0.y) / 1000 }, b.normals.map { SIMD3($0.x, $0.z, -$0.y) }, b.triangles), k = SCNMaterial()
            k.lightingModel = .physicallyBased; k.diffuse.contents = PlatformColor(red: CGFloat(b.rgb.x), green: CGFloat(b.rgb.y), blue: CGFloat(b.rgb.z), alpha: 1); k.roughness.contents = 0.5
            g.materials = [k]; s.rootNode.addChildNode(SCNNode(geometry: g))
        }
        guard s.write(to: u, options: nil, delegate: nil, progressHandler: nil) else { throw Failure("The USDZ file couldn't be written") }
    }
    static func geometry(_ p: [SIMD3<Float>], _ n: [SIMD3<Float>], _ t: [UInt32], colors: [SIMD3<Float>]? = nil) -> SCNGeometry {
        func src(_ a: [SIMD3<Float>], _ s: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            a.withUnsafeBytes { SCNGeometrySource(data: Data($0), semantic: s, vectorCount: a.count, usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 16) }
        }
        var l = [src(p, .vertex), src(n, .normal)]
        if let c = colors { l.append(src(c, .color)) }
        return SCNGeometry(sources: l, elements: [SCNGeometryElement(data: t.withUnsafeBytes { Data($0) }, primitiveType: .triangles, primitiveCount: t.count / 3, bytesPerIndex: 4)])
    }
}
