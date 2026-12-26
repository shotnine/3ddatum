import Foundation

/// Keeps a drawn direction on fixed steps, measured from the sketch's x axis or from a line it starts on.
public enum DirectionLock: Sendable {
    case axis, angle
    public var step: Double { self == .axis ? 90 : 15 }
    public struct Result: Equatable, Sendable {
        /// Exact for whole quarter turns from the axis, so level lines are truly level.
        public var dir: Vec2
        /// Degrees from the base direction, above -180 and up to 180.
        public var degrees: Double
        /// How far the finger is along the direction; never negative.
        public var length: Double
        public init(dir: Vec2, degrees: Double, length: Double) { self.dir = dir; self.degrees = degrees; self.length = length }
    }
    /// `base` is the direction angles count from; the axis lock always uses the sketch's own axes.
    public func apply(_ d: Vec2, base: Vec2 = Vec2(1, 0)) -> Result? {
        guard d.length > 0, base.length > 0 else { return nil }
        let u = self == .axis ? Vec2(1, 0) : base.unit
        let turn = atan2(cross(u, d), dot(u, d)) * 180 / .pi
        var deg = (turn / step).rounded() * step
        if deg <= -180 { deg += 360 }
        let c: Double, s: Double
        switch deg { case 0: (c, s) = (1, 0); case 90: (c, s) = (0, 1); case 180: (c, s) = (-1, 0); case -90: (c, s) = (0, -1); default: (c, s) = (cos(deg * .pi / 180), sin(deg * .pi / 180)) }
        let dir = Vec2(u.x * c - u.y * s, u.x * s + u.y * c)
        return Result(dir: dir, degrees: deg, length: max(0, dot(d, dir)))
    }
    /// The nearest square: both sides as long as the longer one.
    public static func square(_ d: Vec2) -> Vec2 { let m = max(abs(d.x), abs(d.y)); return Vec2(d.x < 0 ? -m : m, d.y < 0 ? -m : m) }
}
