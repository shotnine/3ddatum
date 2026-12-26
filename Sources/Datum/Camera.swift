import DatumCore
import simd
import SwiftUI

/// An orbiting camera with +Z up. Does its own projection, so picking and overlays match the picture exactly.
@MainActor final class Camera: ObservableObject {
    @Published var target = Vec3.zero
    @Published var yaw = -Double.pi / 4
    @Published var pitch = 0.6
    @Published var roll = 0.0
    /// Millimetres shown per point.
    @Published var scale = 0.25
    @Published var perspective = false
    var size = CGSize(width: 390, height: 700)
    /// Set while sketching: the camera looks straight at this plane.
    @Published var locked: Frame?

    var axes: (right: Vec3, up: Vec3, back: Vec3) {
        if let f = locked { return (f.x, f.y, f.z) }
        let back = Vec3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)), right = Vec3(-sin(yaw), cos(yaw), 0)
        return (right, DatumCore.cross(back, right), back)
    }
    static let fov = 35.0 * Double.pi / 180
    var distance: Double { perspective && locked == nil ? scale * size.height / 2 / tan(Self.fov / 2) : 20000 }
    var eye: Vec3 { target + axes.back * distance }

    /// Screen position and depth (larger is farther).
    func project(_ p: Vec3) -> (CGPoint, Double)? {
        let a = axes, d = p - target, z = -DatumCore.dot(d, a.back)
        var k = 1 / scale
        if perspective && locked == nil { let f = distance + z; guard f > 1e-3 else { return nil }; k *= distance / f }
        return (CGPoint(x: size.width / 2 + DatumCore.dot(d, a.right) * k, y: size.height / 2 - DatumCore.dot(d, a.up) * k), z)
    }
    /// A screen point's offset from the middle, on the plane through the target, at `k` mm per point.
    private func offset(_ p: CGPoint, _ k: Double) -> Vec3 {
        let a = axes, x: Double = (Double(p.x) - Double(size.width) / 2) * k, y: Double = (Double(size.height) / 2 - Double(p.y)) * k
        let across: Vec3 = a.right * x, up: Vec3 = a.up * y
        return across + up
    }
    func ray(_ p: CGPoint) -> (Vec3, Vec3) {
        let a = axes, q: Vec3 = target + offset(p, scale)
        if perspective && locked == nil { return (eye, (q - eye).unit) }
        return (q + a.back * distance, a.back * -1)
    }
    func orbit(_ dx: Double, _ dy: Double) { yaw -= dx * 0.009; pitch = min(.pi / 2, max(-.pi / 2, pitch + dy * 0.009)) }
    func pan(_ dx: Double, _ dy: Double) { let a = axes, x: Vec3 = a.right * (dx * scale), y: Vec3 = a.up * (dy * scale); target += y - x }
    func zoom(_ k: Double, at p: CGPoint) {
        let old = scale
        scale = min(200, max(0.0005, scale / k))
        target += offset(p, old - scale)
    }
    func look(yaw y: Double, pitch p: Double, fit box: (Vec3, Vec3)? = nil) {
        let from = (yaw, pitch); var turn = (y - from.0).truncatingRemainder(dividingBy: 2 * .pi)
        if turn > .pi { turn -= 2 * .pi } else if turn < -.pi { turn += 2 * .pi }
        let a = (target, scale), end = box.map { (($0.0 + $0.1) / 2, size(of: $0.0, $0.1)) }
        animate { t in
            self.yaw = from.0 + turn * t; self.pitch = from.1 + (p - from.1) * t
            if let e = end { self.target = a.0 + (e.0 - a.0) * t; self.scale = a.1 * pow(e.1 / a.1, t) }
        }
    }
    private func size(of lo: Vec3, _ hi: Vec3) -> Double { max((hi - lo).length, 1) / max(100, min(size.width, size.height) * 0.86) }
    func fit(_ lo: Vec3, _ hi: Vec3) {
        let c = (lo + hi) / 2, s = size(of: lo, hi), a = (target, scale)
        animate { t in self.target = a.0 + (c - a.0) * t; self.scale = a.1 * pow(s / a.1, t) }
    }
    private var moving: Task<Void, Never>?
    private func animate(_ f: @escaping @MainActor (Double) -> Void) {
        moving?.cancel()
        moving = Task { @MainActor in
            for i in 1...16 { if Task.isCancelled { return }; let t = Double(i) / 16; f(t * t * (3 - 2 * t)); try? await Task.sleep(nanoseconds: 14_000_000) }
        }
    }
    func stop() { moving?.cancel() }
}
