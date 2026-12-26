import Foundation

/// A 2D drawing sheet with standard views, in millimetres with y up.
public struct DrawingSheet: Sendable {
    public enum Style: Sendable { case visible, smooth, hidden, frame, dimension, centre }
    public enum Item: Sendable {
        case line([Vec2], Style)
        case text(String, Vec2, height: Double, centred: Bool, angle: Double)
    }
    public enum Paper: String, CaseIterable, Sendable {
        case a4 = "A4", a3 = "A3", letter = "Letter", tabloid = "Tabloid"
        public var size: Vec2 { switch self { case .a4: Vec2(297, 210); case .a3: Vec2(420, 297); case .letter: Vec2(279.4, 215.9); case .tabloid: Vec2(431.8, 279.4) } }
    }
    public enum Angle: String, CaseIterable, Sendable { case first = "First angle", third = "Third angle" }
    public var size: Vec2
    public var items: [Item] = []
    public var scale = 1.0

    static func niceScale(_ s: Double) -> Double { [50, 20, 10, 5, 2, 1, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01, 0.005, 0.002, 0.001].first { $0 <= s } ?? s }
    public static func scaleText(_ s: Double) -> String { s >= 1 ? "\(Int(s.rounded())):1" : "1:\(Int((1 / s).rounded()))" }

    public init(_ shapes: [Shape], title: String, unit: LengthUnit, paper: Paper, angle: Angle, hidden: Bool, date: String) throws {
        size = paper.size
        guard !shapes.isEmpty else { throw Failure("There are no visible bodies to draw") }
        var lo = Vec3(repeating: .infinity), hi = -lo
        for s in shapes { if let b = s.bounds { lo = pointwiseMin(lo, b.0); hi = pointwiseMax(hi, b.1) } }
        let d = hi - lo, c = (lo + hi) / 2, tol = max(0.01, d.length / 4000)
        let views: [(String, Frame)] = [
            ("Front", Frame(o: c, x: Vec3(1, 0, 0), z: Vec3(0, -1, 0))),
            ("Top", Frame(o: c, x: Vec3(1, 0, 0), z: Vec3(0, 0, 1))),
            (angle == .third ? "Right" : "Left", angle == .third ? Frame(o: c, x: Vec3(0, 1, 0), z: Vec3(1, 0, 0)) : Frame(o: c, x: Vec3(0, -1, 0), z: Vec3(-1, 0, 0))),
            ("", Frame(o: c, x: Vec3(1, 1, 0).unit, z: Vec3(1, -1, 1).unit)),
        ]
        let margin = 10.0, title_h = 24.0, gap = 24.0
        let room = Vec2(size.x - 2 * margin, size.y - 2 * margin - title_h)
        scale = Self.niceScale(min((room.x - 3 * gap) / max(d.x + d.y, 1e-6), (room.y - 3 * gap) / max(d.z + d.y, 1e-6)))
        let k = scale, w1 = d.x * k, w2 = d.y * k, h1 = d.z * k, h2 = d.y * k
        let left = margin + gap + (room.x - 3 * gap - w1 - w2) / 2, low = margin + title_h + gap + (room.y - 3 * gap - h1 - h2) / 2
        let frontY = angle == .third ? low + h1 / 2 : low + h2 + gap + h1 / 2
        let topY = angle == .third ? low + h1 + gap + h2 / 2 : low + h2 / 2
        let at = [Vec2(left + w1 / 2, frontY), Vec2(left + w1 / 2, topY), Vec2(left + w1 + gap + w2 / 2, frontY), Vec2(left + w1 + gap + w2 / 2, topY)]
        for (i, v) in views.enumerated() {
            let lines = try Shape.drawing(shapes, view: v.1, tolerance: tol / 2)
            // The angled view only has the space left over in its corner.
            var s = k
            if i == 3 {
                var m = Vec2(1e-6, 1e-6)
                for l in lines { for p in l.points { m = pointwiseMax(m, Vec2(abs(p.x), abs(p.y))) } }
                let right = size.x - margin - 6 - at[3].x, up = angle == .third ? size.y - margin - 6 - at[3].y : at[3].y - margin - title_h - 4
                s = min(k, min(right, w2 / 2 + gap - 2) / m.x, min(up, h2 / 2 + gap / 2) / m.y)
            }
            for l in lines where l.kind != 3 || (hidden && i < 3) {
                items.append(.line(l.points.map { at[i] + $0 * s }, l.kind == 3 ? .hidden : l.kind == 1 ? .smooth : .visible))
            }
        }
        func show(_ v: Double) -> String { let q = v / unit.mm; return String(format: unit == .inch ? "%.3f" : "%.2f", q).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression) }
        // Overall sizes.
        dimension(at[0] + Vec2(-w1 / 2, -h1 / 2), at[0] + Vec2(w1 / 2, -h1 / 2), -8, show(d.x))
        dimension(at[0] + Vec2(-w1 / 2, h1 / 2), at[0] + Vec2(-w1 / 2, -h1 / 2), -8, show(d.z))
        dimension(at[1] + Vec2(-w1 / 2, h2 / 2), at[1] + Vec2(-w1 / 2, -h2 / 2), -8, show(d.y))
        // Hole sizes on the top view.
        var seen: [String: (Vec2, Double, Int)] = [:]
        for s in shapes { for e in 0..<s.edgeCount {
            guard let q = s.edge(e), q.kind == .circle, abs(q.dir.z) > 0.999 else { continue }
            let p = at[1] + views[1].1.to2D(q.center) * k
            let key = String(format: "%.2f", q.radius)
            if let o = seen[key] { if (o.0 - p).length > 0.5 { seen[key]!.2 += 1 } } else { seen[key] = (p, q.radius, 1) }
        } }
        for (_, v) in seen.sorted(by: { $0.key < $1.key }).prefix(6) {
            let dir = Vec2(1, 1).unit, a = v.0 + dir * (v.1 * k), b = a + dir * 7
            items.append(.line([a, b, b + Vec2(4, 0)], .dimension))
            items.append(.text((v.2 > 1 ? "\(v.2)× " : "") + "⌀" + show(v.1 * 2), b + Vec2(5, -1), height: 2.8, centred: false, angle: 0))
        }
        // Frame and title block.
        let a = Vec2(margin, margin), b = size - a
        items.append(.line([a, Vec2(b.x, a.y), b, Vec2(a.x, b.y), a], .frame))
        let tx = b.x - 130, ty = a.y + title_h
        items.append(.line([Vec2(tx, a.y), Vec2(tx, ty), Vec2(b.x, ty)], .frame))
        items.append(.line([Vec2(tx, a.y + 11), Vec2(b.x, a.y + 11)], .frame))
        items.append(.text(title, Vec2(tx + 4, a.y + 14.5), height: 5, centred: false, angle: 0))
        items.append(.text("Scale \(Self.scaleText(k))    Units \(unit.rawValue)    \(angle.rawValue)    \(paper.rawValue)    \(date)", Vec2(tx + 4, a.y + 4), height: 2.8, centred: false, angle: 0))
    }

    mutating func dimension(_ a: Vec2, _ b: Vec2, _ off: Double, _ t: String) {
        let u = (b - a).unit, n = u.left * off, p = a + n, q = b + n
        items.append(.line([a + n * 0.15, a + n * 1.2], .dimension))
        items.append(.line([b + n * 0.15, b + n * 1.2], .dimension))
        items.append(.line([p, q], .dimension))
        for (e, s) in [(p, 1.0), (q, -1.0)] { items.append(.line([e + u * (2.5 * s) + u.left * 0.8, e, e + u * (2.5 * s) - u.left * 0.8], .dimension)) }
        var ang = u.angle
        if ang > .pi / 2 + 0.01 || ang < -.pi / 2 + 0.01 { ang += .pi }
        items.append(.text(t, (p + q) / 2 + Vec2.polar(ang + .pi / 2, 1.2), height: 3, centred: true, angle: ang))
    }

    public static func width(_ s: Style) -> Double { switch s { case .visible: 0.5; case .frame: 0.5; case .smooth, .hidden: 0.25; case .dimension, .centre: 0.18 } }

    public func svg() -> String {
        func n(_ v: Double) -> String { String(format: "%.3f", v) }
        var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(n(size.x))mm\" height=\"\(n(size.y))mm\" viewBox=\"0 0 \(n(size.x)) \(n(size.y))\"><rect width=\"100%\" height=\"100%\" fill=\"white\"/>\n"
        for i in items {
            switch i {
            case .line(let p, let st): s += "<polyline fill=\"none\" stroke=\"black\" stroke-linecap=\"round\" stroke-width=\"\(Self.width(st))\"\(st == .hidden ? " stroke-dasharray=\"2 1\"" : "") points=\"\(p.map { "\(n($0.x)),\(n(size.y - $0.y))" }.joined(separator: " "))\"/>\n"
            case .text(let t, let p, let h, let c, let a):
                let e = t.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                s += "<text x=\"\(n(p.x))\" y=\"\(n(size.y - p.y))\" font-family=\"Helvetica,Arial,sans-serif\" font-size=\"\(n(h * 1.35))\"\(c ? " text-anchor=\"middle\"" : "") transform=\"rotate(\(n(-a * 180 / .pi)) \(n(p.x)) \(n(size.y - p.y)))\">\(e)</text>\n"
            }
        }
        return s + "</svg>\n"
    }
    public func dxf() -> String {
        var w = DXF()
        for i in items {
            switch i {
            case .line(let p, let st): w.polyline(p, layer: st == .hidden ? "HIDDEN" : st == .dimension ? "DIMENSIONS" : st == .frame ? "FRAME" : "VISIBLE")
            case .text(let t, let p, let h, let c, let a): w.text(t.replacingOccurrences(of: "⌀", with: "%%c"), p, h, a, centred: c)
            }
        }
        return w.finish()
    }
}

public struct DXF {
    var s = "0\nSECTION\n2\nHEADER\n9\n$ACADVER\n1\nAC1009\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n"
    public init() {}
    public mutating func line(_ a: Vec2, _ b: Vec2, layer: String) { s += "0\nLINE\n8\n\(layer)\n10\n\(a.x)\n20\n\(a.y)\n30\n0\n11\n\(b.x)\n21\n\(b.y)\n31\n0\n" }
    public mutating func circle(_ c: Vec2, _ r: Double, layer: String) { s += "0\nCIRCLE\n8\n\(layer)\n10\n\(c.x)\n20\n\(c.y)\n30\n0\n40\n\(r)\n" }
    public mutating func arc(_ c: Vec2, _ r: Double, _ a: Double, _ b: Double, layer: String) { s += "0\nARC\n8\n\(layer)\n10\n\(c.x)\n20\n\(c.y)\n30\n0\n40\n\(r)\n50\n\(a * 180 / .pi)\n51\n\(b * 180 / .pi)\n" }
    public mutating func polyline(_ p: [Vec2], layer: String) {
        if p.count == 2 { return line(p[0], p[1], layer: layer) }
        guard p.count > 2 else { return }
        let closed = (p[0] - p[p.count - 1]).length < 1e-6
        s += "0\nPOLYLINE\n8\n\(layer)\n66\n1\n70\n\(closed ? 1 : 0)\n10\n0\n20\n0\n30\n0\n"
        for q in closed ? p.dropLast() : p[...] { s += "0\nVERTEX\n8\n\(layer)\n10\n\(q.x)\n20\n\(q.y)\n30\n0\n" }
        s += "0\nSEQEND\n"
    }
    public mutating func text(_ t: String, _ p: Vec2, _ h: Double, _ a: Double, centred: Bool) {
        s += "0\nTEXT\n8\nTEXT\n10\n\(p.x)\n20\n\(p.y)\n30\n0\n40\n\(h)\n1\n\(t)\n50\n\(a * 180 / .pi)\n" + (centred ? "72\n1\n11\n\(p.x)\n21\n\(p.y)\n31\n0\n" : "")
    }
    public func finish() -> String { s + "0\nENDSEC\n0\nEOF\n" }
}

extension Sketch {
    public func dxf() -> String {
        var w = DXF()
        for c in curves where !c.construction {
            switch c.kind {
            case .line(let a, let b): w.line(pos(a), pos(b), layer: "0")
            case .circle(let m, let r): w.circle(pos(m), r, layer: "0")
            case .arc(let m, let a, let b): let (x, y) = arcAngles(pos(m), pos(a), pos(b)); w.arc(pos(m), (pos(a) - pos(m)).length, x, y, layer: "0")
            default: w.polyline(polyline(c, steps: 128), layer: "0")
            }
        }
        for t in texts { for seg in t.outline { w.polyline(Self.flatten(seg).map(t.placed), layer: "TEXT") } }
        return w.finish()
    }
    public static func flatten(_ p: [Vec2]) -> [Vec2] {
        if p.count == 2 { return p }
        return (0...8).map { i in
            let t = Double(i) / 8
            var q = p
            while q.count > 1 { q = zip(q, q.dropFirst()).map { $0 * (1 - t) + $1 * t } }
            return q[0]
        }
    }
    /// Adds the lines, circles, arcs and polylines of a DXF file.
    public mutating func addDXF(_ text: String) throws -> Int {
        let l = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var pairs: [(Int, String)] = []
        for i in stride(from: 0, to: l.count - 1, by: 2) { if let c = Int(l[i]) { pairs.append((c, l[i + 1])) } }
        guard let s = pairs.indices.first(where: { pairs[$0].0 == 2 && pairs[$0].1 == "ENTITIES" }) else { throw Failure("This DXF file has no drawing in it") }
        var k = 1.0
        if let u = pairs.firstIndex(where: { $0.1 == "$INSUNITS" }), u + 1 < pairs.count {
            switch pairs[u + 1].1 { case "1": k = 25.4; case "2": k = 304.8; case "5": k = 10; case "6": k = 1000; default: break }
        }
        var cells: [Vec2: Int] = [:]
        func pt(_ p: Vec2) -> Int { let q = Vec2((p.x * 1e4).rounded() / 1e4, (p.y * 1e4).rounded() / 1e4); if let i = cells[q] { return i }; let i = addPoint(p); cells[q] = i; return i }
        var made = 0, i = s + 1, poly: [(Vec2, Double)] = [], polyClosed = false
        func bulge(_ a: Vec2, _ b: Vec2, _ g: Double) {
            guard (a - b).length > 1e-6 else { return }
            made += 1
            if abs(g) < 1e-9 { add(.line(pt(a), pt(b))); return }
            let t = 4 * atan(g), h = (b - a).length / 2 / tan(t / 2), c = (a + b) / 2 + (b - a).unit.left * h
            add(.arc(center: addPoint(c), a: pt(g > 0 ? a : b), b: pt(g > 0 ? b : a)))
        }
        func flush() {
            for j in 0..<max(0, poly.count - 1) { bulge(poly[j].0, poly[j + 1].0, poly[j].1) }
            if polyClosed, poly.count > 2 { bulge(poly[poly.count - 1].0, poly[0].0, poly[poly.count - 1].1) }
            poly = []; polyClosed = false
        }
        while i < pairs.count, !(pairs[i].0 == 0 && pairs[i].1 == "ENDSEC") {
            guard pairs[i].0 == 0 else { i += 1; continue }
            let kind = pairs[i].1
            var v: [Int: Double] = [:], xs: [Double] = [], ys: [Double] = [], gs: [Int: Double] = [:]
            i += 1
            while i < pairs.count, pairs[i].0 != 0 {
                let d = Double(pairs[i].1) ?? 0
                v[pairs[i].0] = d
                if pairs[i].0 == 10 { xs.append(d * k) } else if pairs[i].0 == 20 { ys.append(d * k) } else if pairs[i].0 == 42 { gs[xs.count - 1] = d }
                i += 1
            }
            let p = Vec2(xs.first ?? 0, ys.first ?? 0)
            switch kind {
            case "LINE": bulge(p, Vec2((v[11] ?? 0) * k, (v[21] ?? 0) * k), 0)
            case "CIRCLE": add(.circle(center: pt(p), r: (v[40] ?? 1) * k)); made += 1
            case "ARC":
                let r = (v[40] ?? 1) * k, a = (v[50] ?? 0) * .pi / 180, b = (v[51] ?? 0) * .pi / 180
                add(.arc(center: addPoint(p), a: pt(p + .polar(a, r)), b: pt(p + .polar(b, r)))); made += 1
            case "LWPOLYLINE": poly = zip(xs, ys).enumerated().map { (Vec2($1.0, $1.1), gs[$0] ?? 0) }; polyClosed = Int(v[70] ?? 0) & 1 == 1; flush()
            case "POLYLINE": flush(); polyClosed = Int(v[70] ?? 0) & 1 == 1
            case "VERTEX": poly.append((p, v[42] ?? 0))
            case "SEQEND": flush()
            default: break
            }
        }
        flush(); noteUse()
        guard made > 0 else { throw Failure("Nothing in this DXF file can be used: it needs lines, arcs, circles or polylines") }
        return made
    }
}
