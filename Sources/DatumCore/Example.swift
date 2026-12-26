import Foundation

public enum Example {
    /// A wall bracket driven by five parameters: change one in the app and everything follows.
    public static func bracket(_ name: String) -> Design {
        var d = Design(name: name)
        d.unit = .mm
        d.parameters = [Parameter(name: "width", expr: "60"), Parameter(name: "depth", expr: "40"), Parameter(name: "height", expr: "50"), Parameter(name: "wall", expr: "6"), Parameter(name: "screw", expr: "5.5")]
        // An L outline seen from the side, from the corner at the origin.
        var s = Sketch()
        let p = [Vec2(40, 0), Vec2(40, 6), Vec2(6, 6), Vec2(6, 50), Vec2(0, 50)].map { s.addPoint($0) }, ring = [0] + p
        let l = ring.indices.map { s.add(.line(ring[$0], ring[($0 + 1) % ring.count])) }
        for (i, q) in l.enumerated() { s.constrain(i % 2 == 0 ? .horizontal : .vertical, curves: [q]) }
        s.constrain(.distance, curves: [l[0]], "depth"); s.constrain(.distance, curves: [l[5]], "height")
        s.constrain(.distance, curves: [l[1]], "wall"); s.constrain(.distance, curves: [l[4]], "wall"); s.noteUse()
        let side = Feature(name: "Side Outline", kind: .sketch(SketchFeature(plane: .yz, sketch: s)))
        var e = ExtrudeFeature(); e.profiles = [.area(sketch: side.id, curves: l, point: Vec2(3, 3))]; e.distance = "width"; e.side = .symmetric
        let body = Feature(name: "Bracket", kind: .extrude(e))
        // Screw holes: one pair through the foot, one through the wall.
        func holes(_ n: String, _ plane: PlaneRef, _ a: String) -> [Feature] {
            var k = Sketch()
            let c = k.addPoint(Vec2(18, 25)), r = k.add(.circle(center: c, r: 2.75)), m = k.addPoint(Vec2(-18, 25)), q = k.add(.circle(center: m, r: 2.75))
            k.constrain(.diameter, curves: [r], "screw"); k.constrain(.equal, curves: [r, q]); k.constrain(.horizontal, points: [c, m])
            k.constrain(.distanceX, points: [0, c], "width / 2 - 12"); k.constrain(.distanceX, points: [m, 0], "width / 2 - 12"); k.constrain(.distanceY, points: [0, c], a); k.noteUse()
            let f = Feature(name: "\(n) Holes", kind: .sketch(SketchFeature(plane: plane, sketch: k)))
            var x = ExtrudeFeature(); x.profiles = [.area(sketch: f.id, curves: [r], point: Vec2(18, 25)), .area(sketch: f.id, curves: [q], point: Vec2(-18, 25))]; x.extent = .all; x.side = .two; x.op = .cut
            return [f, Feature(name: "Cut \(n)", kind: .extrude(x))]
        }
        d.features = [side, body] + holes("Foot", .xy, "(depth + wall) / 2") + holes("Wall", .xz, "(height + wall) / 2 + 4")
        // Rounding is added last, by finding the edges in the finished model.
        let b = Builder(), r = b.rebuild(d)
        guard let q = r.state.bodies.first else { return d }
        let n = (0..<q.shape.edgeCount).compactMap { i -> (Int, Shape.EdgeInfo)? in q.shape.edge(i).map { (i, $0) } }
        var inner = EdgeFeature(); inner.size = "wall"; inner.edges = n.filter { $0.1.kind == .line && abs($0.1.dir.x) > 0.99 && abs($0.1.mid.y - 6) < 1e-6 && abs($0.1.mid.z - 6) < 1e-6 }.compactMap { q.shape.ref(.edge, $0.0, body: q.id) }
        var tips = EdgeFeature(); tips.size = "8"; tips.edges = n.filter { $0.1.kind == .line && $0.1.length < 6.5 && ($0.1.mid.y > 39 || $0.1.mid.z > 49) && abs($0.1.dir.x) < 0.01 }.compactMap { q.shape.ref(.edge, $0.0, body: q.id) }
        d.features += [Feature(name: "Inner Fillet", kind: .fillet(inner)), Feature(name: "Round Tips", kind: .fillet(tips))]
        d.hiddenSketches = Set(d.features.filter(\.isSketch).map(\.id))
        return d
    }
}
