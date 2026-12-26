import Foundation

/// Points at a face, edge or corner by its persistent name. The position settles ties between equal names.
public struct Ref: Codable, Hashable, Sendable {
    public var body: String
    public var part: Shape.Part
    public var name: String
    public var hint: Vec3
    public init(body: String, part: Shape.Part, name: String, hint: Vec3) { self.body = body; self.part = part; self.name = name; self.hint = hint }
}

public enum PlaneRef: Codable, Hashable, Sendable {
    case xy, xz, yz
    case feature(UUID)
    case face(Ref)
}
public enum AxisRef: Codable, Hashable, Sendable {
    case x, y, z
    case line(sketch: UUID, curve: Int)
    case edge(Ref)
    /// The axis of a round face.
    case face(Ref)
}
public enum ProfileRef: Codable, Hashable, Sendable {
    /// An area of a sketch: the curves around it, and a point inside.
    case area(sketch: UUID, curves: [Int], point: Vec2)
    case face(Ref)
}

/// What a new solid does to the bodies it meets.
public enum SolidOp: String, Codable, CaseIterable, Sendable { case newBody, join, cut, intersect }

public struct SketchFeature: Codable, Hashable, Sendable {
    public var plane: PlaneRef
    public var sketch = Sketch()
    public init(plane: PlaneRef, sketch: Sketch = Sketch()) { self.plane = plane; self.sketch = sketch }
}
public struct PlaneFeature: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable { case offset, angle, middle }
    public var mode = Mode.offset
    public var base: PlaneRef
    public var second: PlaneRef?
    public var axis: AxisRef?
    public var value = "10"
    public init(base: PlaneRef) { self.base = base }
}
public struct ExtrudeFeature: Codable, Hashable, Sendable {
    public enum Side: String, Codable, CaseIterable, Sendable { case one, symmetric, two }
    public enum Extent: String, Codable, CaseIterable, Sendable { case distance, all, toFace }
    public var profiles: [ProfileRef] = []
    public var side = Side.one
    public var extent = Extent.distance
    public var distance = "10"
    public var distance2 = "10"
    public var startOffset = "0"
    public var flip = false
    public var taper = "0"
    public var to: Ref?
    public var op = SolidOp.newBody
    public init() {}
}
public struct RevolveFeature: Codable, Hashable, Sendable {
    public var profiles: [ProfileRef] = []
    public var axis: AxisRef?
    public var angle = "360"
    public var symmetric = false
    public var op = SolidOp.newBody
    public init() {}
}
public struct SweepFeature: Codable, Hashable, Sendable {
    public var profiles: [ProfileRef] = []
    public var path: UUID?
    /// Empty means every curve of the path sketch.
    public var curves: [Int] = []
    public var op = SolidOp.newBody
    public init() {}
}
public struct LoftFeature: Codable, Hashable, Sendable {
    public var profiles: [ProfileRef] = []
    public var ruled = false
    public var op = SolidOp.newBody
    public init() {}
}
public struct PrimitiveFeature: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case box, cylinder, cone, sphere, torus, coil }
    public var kind = Kind.box
    public var plane = PlaneRef.xy
    public var x = "0", y = "0", z = "0"
    /// Box: length, width, height. Cylinder: diameter, height. Cone: bottom, top, height. Sphere: diameter. Torus: ring, tube. Coil: diameter, height, pitch, wire.
    public var a = "20", b = "20", c = "20", d = "2"
    public var op = SolidOp.newBody
    public init(_ k: Kind = .box) {
        kind = k
        switch k {
        case .box: break
        case .cylinder: a = "20"; b = "30"
        case .cone: a = "20"; b = "10"; c = "20"
        case .sphere: a = "20"
        case .torus: a = "40"; b = "10"
        case .coil: a = "20"; b = "30"; c = "5"; d = "2"
        }
    }
}
public struct HoleFeature: Codable, Hashable, Sendable {
    public enum Style: String, Codable, CaseIterable, Sendable { case simple, counterbore, countersink }
    public var plane: PlaneRef
    /// Centres in the plane's own coordinates, for holes placed by touch.
    public var spots: [Vec2] = []
    /// Or every loose point and circle centre of a sketch.
    public var sketch: UUID?
    public var style = Style.simple
    public var diameter = "5"
    public var depth = "10"
    public var through = true
    public var headDiameter = "9.5"
    public var headDepth = "5"
    public var sinkAngle = "90"
    public var tip = "118"
    public init(plane: PlaneRef) { self.plane = plane }
}
public struct ThreadFeature: Codable, Hashable, Sendable {
    public var face: Ref?
    public var pitch = "1.5"
    public var length = ""
    public var clearance = "0.1"
    public var left = false
    public init() {}
}
public struct EdgeFeature: Codable, Hashable, Sendable {
    public var edges: [Ref] = []
    public var size = "2"
    public var chain = true
    public init() {}
}
public struct FaceFeature: Codable, Hashable, Sendable {
    public var faces: [Ref] = []
    public var size = "2"
    /// Only used by draft.
    public var neutral: PlaneRef?
    /// Only used by a shell without open faces.
    public var body: String?
    public init(size: String = "2") { self.size = size }
}
public struct PatternFeature: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case line, circle, mirror }
    public var kind = Kind.line
    /// Repeat whole bodies, or features that add or remove material.
    public var bodies: [String] = []
    public var features: [UUID] = []
    public var axis = AxisRef.x
    public var axis2 = AxisRef.y
    public var count = "3", spacing = "10"
    public var count2 = "1", spacing2 = "10"
    public var angle = "360"
    public var mirror = PlaneRef.yz
    public var join = false
    public init(_ k: Kind = .line) { kind = k; if k == .circle { axis = .z; count = "6" } }
}
public struct CombineFeature: Codable, Hashable, Sendable {
    public var target: String?
    public var tools: [String] = []
    public var op = Shape.Op.join
    public var keep = false
    public init() {}
}
public struct SplitFeature: Codable, Hashable, Sendable {
    public var bodies: [String] = []
    public var plane = PlaneRef.xy
    public init() {}
}
public struct MoveFeature: Codable, Hashable, Sendable {
    public var bodies: [String] = []
    public var x = "0", y = "0", z = "0"
    public var axis = AxisRef.z
    public var angle = "0"
    public var scale = "1"
    public var copy = false
    public init() {}
}
public struct ImportFeature: Codable, Hashable, Sendable {
    /// A file kept inside the design's folder.
    public var file: String
    public var isMesh = false
    public init(file: String, isMesh: Bool = false) { self.file = file; self.isMesh = isMesh }
}

public struct Feature: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: Codable, Hashable, Sendable {
        case sketch(SketchFeature), plane(PlaneFeature)
        case extrude(ExtrudeFeature), revolve(RevolveFeature), sweep(SweepFeature), loft(LoftFeature)
        case primitive(PrimitiveFeature), hole(HoleFeature), thread(ThreadFeature)
        case fillet(EdgeFeature), chamfer(EdgeFeature)
        case shell(FaceFeature), draft(FaceFeature), offsetFace(FaceFeature), deleteFace(FaceFeature)
        case pattern(PatternFeature), combine(CombineFeature), split(SplitFeature), move(MoveFeature)
        case removeBody([String]), importFile(ImportFeature)
    }
    public var id = UUID()
    public var name: String
    public var kind: Kind
    public var suppressed = false
    public init(name: String, kind: Kind) { self.name = name; self.kind = kind }
    /// Prefix for the names of faces this feature makes.
    public var tag: String { String(id.uuidString.prefix(8)) }
    public var isSketch: Bool { if case .sketch = kind { true } else { false } }
}

public struct Appearance: Codable, Hashable, Sendable {
    public var rgb = SIMD3<Float>(0.62, 0.66, 0.71)
    public var metal: Float = 0.1, rough: Float = 0.55, opacity: Float = 1
    public init() {}
    public init(rgb: SIMD3<Float>, metal: Float = 0.1, rough: Float = 0.55, opacity: Float = 1) { self.rgb = rgb; self.metal = metal; self.rough = rough; self.opacity = opacity }
}
public struct BodyStyle: Codable, Hashable, Sendable {
    public var name: String?
    public var hidden = false
    public var look = Appearance()
    /// Key into `Material.all`.
    public var material = "PLA"
    public init() {}
}
public struct Material: Sendable, Identifiable {
    public var id: String, density: Double /* g/cm³ */, young: Double /* MPa */, poisson: Double, yield: Double /* MPa */
    public static let all = [
        Material(id: "PLA", density: 1.24, young: 2900, poisson: 0.35, yield: 45),
        Material(id: "PETG", density: 1.27, young: 2000, poisson: 0.38, yield: 45),
        Material(id: "ABS", density: 1.04, young: 2100, poisson: 0.37, yield: 38),
        Material(id: "Nylon", density: 1.14, young: 1700, poisson: 0.39, yield: 48),
        Material(id: "TPU", density: 1.21, young: 50, poisson: 0.45, yield: 25),
        Material(id: "Resin", density: 1.18, young: 2400, poisson: 0.38, yield: 45),
        Material(id: "Aluminium 6061", density: 2.70, young: 68900, poisson: 0.33, yield: 276),
        Material(id: "Steel", density: 7.85, young: 200000, poisson: 0.29, yield: 250),
        Material(id: "Stainless 304", density: 8.0, young: 193000, poisson: 0.29, yield: 215),
        Material(id: "Titanium", density: 4.43, young: 113800, poisson: 0.34, yield: 880),
        Material(id: "Brass", density: 8.5, young: 100000, poisson: 0.34, yield: 200),
        Material(id: "Plywood", density: 0.6, young: 8000, poisson: 0.3, yield: 30),
        Material(id: "Oak", density: 0.75, young: 11000, poisson: 0.35, yield: 50),
    ]
    public static func named(_ s: String) -> Material { all.first { $0.id == s } ?? all[0] }
}

/// A scan or imported mesh kept beside the solid bodies.
public struct MeshItem: Codable, Hashable, Identifiable, Sendable {
    public var id = UUID()
    public var name: String
    public var file: String
    public var hidden = false
    public var transform = Transform.identity
    public init(name: String, file: String) { self.name = name; self.file = file }
}

public struct Design: Codable, Hashable, Sendable {
    public var version = 1
    public var name: String
    public var unit = LengthUnit.mm
    public var parameters: [Parameter] = []
    public var features: [Feature] = []
    /// How many features are active; nil means all of them.
    public var marker: Int?
    public var styles: [String: BodyStyle] = [:]
    public var meshes: [MeshItem] = []
    public var hiddenSketches: Set<UUID> = []
    public init(name: String) { self.name = name }
    public func feature(_ id: UUID) -> Feature? { features.first { $0.id == id } }
}
