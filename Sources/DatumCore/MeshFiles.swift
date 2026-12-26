import Foundation

extension Data {
    mutating func put<T>(_ v: T) { Swift.withUnsafeBytes(of: v) { append(contentsOf: $0) } }
    func get<T>(_ o: Int, _: T.Type) -> T { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: T.self) } }
}

extension TriMesh {
    // MARK: Writing

    public func stl() -> Data {
        var d = Data(count: 80)
        d.reserveCapacity(84 + triangleCount * 50)
        d.put(UInt32(triangleCount))
        for t in stride(from: 0, to: triangles.count, by: 3) {
            let v = (0..<3).map { positions[Int(triangles[t + $0])] }
            let n = Self.cross(v[1] - v[0], v[2] - v[0]), l = Self.len(n)
            for p in [l > 0 ? n / l : n] + v { d.put(p.x); d.put(p.y); d.put(p.z) }
            d.put(UInt16(0))
        }
        return d
    }
    public func obj() -> Data {
        var s = "# 3D Datum, millimetres\n"
        let hasColor = colors.count == positions.count
        for (i, p) in positions.enumerated() {
            s += "v \(p.x) \(p.y) \(p.z)"
            if hasColor { let c = colors[i]; s += " \(Float(c.x) / 255) \(Float(c.y) / 255) \(Float(c.z) / 255)" }
            s += "\n"
        }
        for t in stride(from: 0, to: triangles.count, by: 3) { s += "f \(triangles[t] + 1) \(triangles[t + 1] + 1) \(triangles[t + 2] + 1)\n" }
        return Data(s.utf8)
    }
    public func ply() -> Data {
        let hasColor = colors.count == positions.count
        var d = Data("ply\nformat binary_little_endian 1.0\ncomment 3D Datum, millimetres\nelement vertex \(positions.count)\nproperty float x\nproperty float y\nproperty float z\n\(hasColor ? "property uchar red\nproperty uchar green\nproperty uchar blue\n" : "")element face \(triangleCount)\nproperty list uchar int vertex_indices\nend_header\n".utf8)
        for (i, p) in positions.enumerated() { d.put(p.x); d.put(p.y); d.put(p.z); if hasColor { d.append(contentsOf: [colors[i].x, colors[i].y, colors[i].z]) } }
        for t in stride(from: 0, to: triangles.count, by: 3) { d.append(3); for k in 0..<3 { d.put(Int32(triangles[t + k])) } }
        return d
    }
    /// A 3MF print file with one object per body.
    public static func threeMF(_ parts: [(name: String, mesh: TriMesh, rgb: SIMD3<Float>)]) -> Data {
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: "\"", with: "&quot;") }
        var x = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<model unit=\"millimeter\" xml:lang=\"en-US\" xmlns=\"http://schemas.microsoft.com/3dmanufacturing/core/2015/02\"><metadata name=\"Application\">3D Datum</metadata><resources><basematerials id=\"1\">"
        for p in parts { let c = p.rgb * 255; x += "<base name=\"\(esc(p.name))\" displaycolor=\"#" + String(format: "%02X%02X%02X", Int(c.x), Int(c.y), Int(c.z)) + "\"/>" }
        x += "</basematerials>"
        for (i, p) in parts.enumerated() {
            x += "<object id=\"\(i + 2)\" type=\"model\" name=\"\(esc(p.name))\" pid=\"1\" pindex=\"\(i)\"><mesh><vertices>"
            for v in p.mesh.positions { x += "<vertex x=\"\(v.x)\" y=\"\(v.y)\" z=\"\(v.z)\"/>" }
            x += "</vertices><triangles>"
            let t = p.mesh.triangles
            for k in stride(from: 0, to: t.count, by: 3) { x += "<triangle v1=\"\(t[k])\" v2=\"\(t[k + 1])\" v3=\"\(t[k + 2])\"/>" }
            x += "</triangles></mesh></object>"
        }
        x += "</resources><build>" + parts.indices.map { "<item objectid=\"\($0 + 2)\"/>" }.joined() + "</build></model>"
        return Zip.pack([
            ("[Content_Types].xml", Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"model\" ContentType=\"application/vnd.ms-package.3dmanufacturing-3dmodel+xml\"/></Types>".utf8)),
            ("_rels/.rels", Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Target=\"/3D/3dmodel.model\" Id=\"rel0\" Type=\"http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel\"/></Relationships>".utf8)),
            ("3D/3dmodel.model", Data(x.utf8)),
        ])
    }

    // MARK: Reading

    public static func read(_ u: URL) throws -> TriMesh {
        let d = try Data(contentsOf: u)
        let m: TriMesh = switch u.pathExtension.lowercased() {
        case "stl": try readSTL(d)
        case "obj": try readOBJ(d)
        case "ply": try readPLY(d)
        default: throw Failure("Meshes can be STL, OBJ or PLY")
        }
        guard !m.triangles.isEmpty else { throw Failure("There are no triangles in this file") }
        guard m.triangles.allSatisfy({ $0 < m.positions.count }), m.positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw Failure("This file is damaged") }
        return m
    }
    static func readSTL(_ d: Data) throws -> TriMesh {
        var m = TriMesh()
        if d.count >= 84, case let n = Int(d.get(80, UInt32.self)), n > 0, d.count >= 84 + n * 50 {
            m.positions.reserveCapacity(n * 3)
            for i in 0..<n { for k in 1...3 { let o = 84 + i * 50 + k * 12; m.positions.append(SIMD3(d.get(o, Float.self), d.get(o + 4, Float.self), d.get(o + 8, Float.self))) } }
        } else {
            for l in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let w = l.split(separator: " ")
                if w.first == "vertex", w.count >= 4, let x = Float(w[1]), let y = Float(w[2]), let z = Float(w[3]) { m.positions.append(SIMD3(x, y, z)) }
            }
            m.positions.removeLast(m.positions.count % 3)
        }
        m.triangles = (0..<UInt32(m.positions.count)).map { $0 }
        let (a, b) = m.bounds
        return m.welded(max(1e-6, len(b - a) * 1e-6))
    }
    static func readOBJ(_ d: Data) throws -> TriMesh {
        var m = TriMesh()
        for l in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let w = l.split(separator: " ", omittingEmptySubsequences: true)
            if w.first == "v", w.count >= 4, let x = Float(w[1]), let y = Float(w[2]), let z = Float(w[3]) {
                m.positions.append(SIMD3(x, y, z))
                if w.count >= 7, let r = Float(w[4]), let g = Float(w[5]), let b = Float(w[6]) { m.colors.append(SIMD3(UInt8(max(0, min(1, r)) * 255), UInt8(max(0, min(1, g)) * 255), UInt8(max(0, min(1, b)) * 255))) }
            } else if w.first == "f" {
                let v = try w.dropFirst().map { q -> UInt32 in
                    guard let i = Int(q.split(separator: "/", omittingEmptySubsequences: false)[0]) else { throw Failure("This OBJ file is damaged") }
                    let k = i > 0 ? i - 1 : m.positions.count + i
                    guard k >= 0, k < m.positions.count else { throw Failure("This OBJ file is damaged") }
                    return UInt32(k)
                }
                for k in 1..<max(1, v.count - 1) where v.count >= 3 { m.triangles += [v[0], v[k], v[k + 1]] }
            }
        }
        if m.colors.count != m.positions.count { m.colors = [] }
        return m
    }
    static func readPLY(_ d: Data) throws -> TriMesh {
        guard let e = d.range(of: Data("end_header\n".utf8)) ?? d.range(of: Data("end_header\r\n".utf8)) else { throw Failure("This PLY file is damaged") }
        struct Prop { var name: String, type: String, count: String? }
        var ascii = false, elements: [(name: String, n: Int, props: [Prop])] = []
        for l in String(decoding: d[..<e.lowerBound], as: UTF8.self).split(whereSeparator: \.isNewline) {
            let w = l.split(separator: " ").map(String.init)
            if w[0] == "format" { ascii = w[1] == "ascii"; if w[1] == "binary_big_endian" { throw Failure("Big-endian PLY files aren't supported") } }
            if w[0] == "element", w.count > 2 { elements.append((w[1], Int(w[2]) ?? 0, [])) }
            if w[0] == "property", !elements.isEmpty { elements[elements.count - 1].props.append(w[1] == "list" ? Prop(name: w[4], type: w[3], count: w[2]) : Prop(name: w[2], type: w[1], count: nil)) }
        }
        var m = TriMesh(), o = e.upperBound
        var words = ascii ? String(decoding: d[o...], as: UTF8.self).split(whereSeparator: \.isWhitespace).makeIterator() : "".split(separator: " ").makeIterator()
        func number(_ t: String) throws -> Double {
            if ascii { guard let w = words.next(), let v = Double(w) else { throw Failure("This PLY file is damaged") }; return v }
            let size = ["char": 1, "uchar": 1, "int8": 1, "uint8": 1, "short": 2, "ushort": 2, "int16": 2, "uint16": 2, "double": 8, "float64": 8][t] ?? 4
            guard o + size <= d.count else { throw Failure("This PLY file is damaged") }
            defer { o += size }
            switch t {
            case "char", "int8": return Double(d.get(o, Int8.self))
            case "uchar", "uint8": return Double(d.get(o, UInt8.self))
            case "short", "int16": return Double(d.get(o, Int16.self))
            case "ushort", "uint16": return Double(d.get(o, UInt16.self))
            case "int", "int32": return Double(d.get(o, Int32.self))
            case "uint", "uint32": return Double(d.get(o, UInt32.self))
            case "double", "float64": return d.get(o, Double.self)
            default: return Double(d.get(o, Float.self))
            }
        }
        for el in elements { for _ in 0..<el.n {
            var p = SIMD3<Float>.zero, c = SIMD3<UInt8>.zero, hasColor = false
            for q in el.props {
                if let ct = q.count {
                    let n = Int(try number(ct))
                    guard n >= 0, n < 100_000 else { throw Failure("This PLY file is damaged") }
                    let v = try (0..<n).map { _ in try number(q.type) }
                    if el.name == "face", q.name.hasPrefix("vertex_ind"), n >= 3, v.allSatisfy({ $0 >= 0 && $0 < 4e9 }) { for k in 1..<(n - 1) { m.triangles += [UInt32(v[0]), UInt32(v[k]), UInt32(v[k + 1])] } }
                } else {
                    let v = try number(q.type)
                    switch q.name {
                    case "x": p.x = Float(v); case "y": p.y = Float(v); case "z": p.z = Float(v)
                    case "red": c.x = UInt8(max(0, min(255, v))); hasColor = true
                    case "green": c.y = UInt8(max(0, min(255, v))); case "blue": c.z = UInt8(max(0, min(255, v)))
                    default: break
                    }
                }
            }
            if el.name == "vertex" { m.positions.append(p); if hasColor { m.colors.append(c) } }
        } }
        if m.colors.count != m.positions.count { m.colors = [] }
        return m
    }
}

/// Zip files without compression, enough for 3MF.
public enum Zip {
    static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB88320 ^ (c >> 1) : c >> 1 } }
    static func crc(_ d: Data) -> UInt32 { ~d.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 255)] ^ ($0 >> 8) } }
    public static func pack(_ files: [(String, Data)]) -> Data {
        var out = Data(), dir = Data()
        for (name, d) in files {
            let n = Data(name.utf8), at = UInt32(out.count), c = crc(d)
            var h = Data()
            h.put(UInt16(20)); h.put(UInt16(0x800)); h.put(UInt16(0)); h.put(UInt16(0)); h.put(UInt16(0x5A21))
            h.put(c); h.put(UInt32(d.count)); h.put(UInt32(d.count)); h.put(UInt16(n.count)); h.put(UInt16(0))
            out.put(UInt32(0x04034b50)); out.append(h); out.append(n); out.append(d)
            dir.put(UInt32(0x02014b50)); dir.put(UInt16(20)); dir.append(h); dir.put(UInt16(0)); dir.put(UInt16(0)); dir.put(UInt16(0)); dir.put(UInt32(0)); dir.put(at); dir.append(n)
        }
        let at = UInt32(out.count)
        out.append(dir)
        out.put(UInt32(0x06054b50)); out.put(UInt16(0)); out.put(UInt16(0)); out.put(UInt16(files.count)); out.put(UInt16(files.count)); out.put(UInt32(dir.count)); out.put(at); out.put(UInt16(0))
        return out
    }
}
