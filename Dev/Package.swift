// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "datum-dev",
    dependencies: [.package(name: "Datum", path: "..")],
    targets: [.executableTarget(name: "datum-dev", dependencies: [.product(name: "DatumCore", package: "Datum")],
                                // The tests themselves needn't be fast, only quick to compile.
                                swiftSettings: [.unsafeFlags(["-Onone", "-Xfrontend", "-solver-expression-time-threshold=8"])])],
    swiftLanguageModes: [.v5]
)
