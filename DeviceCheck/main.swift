import AppKit
import ModelIO
import SceneKit

// Runs on macOS: USDZ files as the app writes and reads them, and the material that cuts the view open.
var bad = 0
func check(_ ok: Bool, _ s: String) { print(ok ? "✓ \(s)" : "✗ \(s)"); if !ok { bad += 1 } }
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("datum-\(getpid())"); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

// A 40 × 20 × 10 mm block, out and back in.
let c: [SIMD3<Float>] = (0..<8).map { SIMD3($0 & 1 == 0 ? -20 : 20, $0 & 2 == 0 ? -10 : 10, $0 & 4 == 0 ? 0 : 10) }
let q: [[Int]] = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
var p: [SIMD3<Float>] = [], n: [SIMD3<Float>] = [], t: [UInt32] = []
for f in q { let b = UInt32(p.count), m = simd_normalize(simd_cross(c[f[1]] - c[f[0]], c[f[2]] - c[f[0]])); for i in f { p.append(c[i]); n.append(m) }; t += [b, b + 1, b + 2, b, b + 2, b + 3] }
do {
    let u = dir.appendingPathComponent("block.usdz"); try USDFile.write([(p, n, t, SIMD3(1, 0.5, 0))], to: u)
    let m = try TriMesh.usd(u).uprightMillimetres(), (a, b) = m.bounds, d = b - a
    check(simd_length(d - SIMD3(40, 20, 10)) < 0.01, "USDZ keeps size and direction: \(d)")
    check(m.isClosed && abs(m.volume - 8000) < 1, "USDZ block is solid: \(m.volume)")
} catch { check(false, "USDZ: \(error)") }

// A sheet with a texture whose four quarters differ, like a scan's.
do {
    let img = NSImage(size: NSSize(width: 64, height: 64)); img.lockFocus()
    for (x, y, k) in [(0, 0, NSColor.red), (32, 0, .green), (0, 32, .blue), (32, 32, .white)] { k.setFill(); NSRect(x: x, y: y, width: 32, height: 32).fill() }
    img.unlockFocus()
    var P: [SIMD3<Float>] = [], N: [SIMD3<Float>] = [], T: [CGPoint] = [], I: [UInt32] = []
    for j in 0...8 { for i in 0...8 { P.append(SIMD3(Float(i) / 8, Float(j) / 8, 0)); N.append(SIMD3(0, 0, 1)); T.append(CGPoint(x: Double(i) / 8, y: 1 - Double(j) / 8)) } }
    for j in 0..<8 { for i in 0..<8 { let a = UInt32(j * 9 + i); I += [a, a + 1, a + 10, a, a + 10, a + 9] } }
    let g = SCNGeometry(sources: [SCNGeometrySource(vertices: P.map { SCNVector3($0) }), SCNGeometrySource(normals: N.map { SCNVector3($0) }), SCNGeometrySource(textureCoordinates: T)], elements: [SCNGeometryElement(indices: I, primitiveType: .triangles)])
    let k = SCNMaterial(); k.lightingModel = .physicallyBased; k.diffuse.contents = img; g.materials = [k]
    let s = SCNScene(); s.rootNode.addChildNode(SCNNode(geometry: g)); let u = dir.appendingPathComponent("sheet.usdz")
    check(s.write(to: u, options: nil, delegate: nil, progressHandler: nil), "sheet written")
    let m = try TriMesh.usd(u)
    func at(_ x: Float, _ y: Float) -> SIMD3<UInt8> { m.colors.isEmpty ? .zero : m.colors[m.positions.indices.min { simd_distance(m.positions[$0], SIMD3(x, y, 0)) < simd_distance(m.positions[$1], SIMD3(x, y, 0)) }!] }
    let v = [at(0.25, 0.25), at(0.75, 0.25), at(0.25, 0.75), at(0.75, 0.75)]
    check(v[0].x > 180 && v[0].z < 90, "red is bottom left: \(v[0])"); check(v[1].y > 180 && v[1].x < 140, "green is bottom right: \(v[1])"); check(v[2].z > 180 && v[2].x < 90, "blue is top left: \(v[2])"); check(v[3].min() > 180, "white is top right: \(v[3])")
} catch { check(false, "texture: \(error)") }
try? FileManager.default.removeItem(at: dir)
print(bad == 0 ? "All passed" : "\(bad) failed"); exit(bad == 0 ? 0 : 1)
