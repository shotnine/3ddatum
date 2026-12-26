// swift-tools-version: 6.0

import PackageDescription

// The modelling kernel (OpenCASCADE) is built once by kernel/build.sh.
let root = Context.packageDirectory
let toolkits = ["TKDESTEP", "TKDEIGES", "TKDE", "TKXCAF", "TKVCAF", "TKCAF", "TKV3d", "TKService", "TKLCAF", "TKCDF", "TKXSBase",
                "TKHelix", "TKHLR", "TKFillet", "TKOffset", "TKBool", "TKBO", "TKMesh", "TKShHealing", "TKPrim", "TKTopAlgo",
                "TKGeomAlgo", "TKBRep", "TKGeomBase", "TKG3d", "TKG2d", "TKMath", "TKernel"]

let package = Package(
    name: "Datum",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // xtool bundles this library product into the iOS app.
        .library(name: "Datum", targets: ["Datum"]),
        // The platform-neutral modeller, also tested on Linux by Dev/.
        .library(name: "DatumCore", targets: ["DatumCore"]),
    ],
    targets: [
        .target(name: "CKernel",
                cxxSettings: [
                    .unsafeFlags(["-isystem", "\(root)/kernel/ios/include/opencascade", "-w"], .when(platforms: [.iOS])),
                    .unsafeFlags(["-isystem", "\(root)/kernel/linux/include/opencascade", "-w"], .when(platforms: [.linux])),
                ],
                linkerSettings: [
                    .unsafeFlags(["-L\(root)/kernel/ios/lib"], .when(platforms: [.iOS])),
                    .unsafeFlags(["-L\(root)/kernel/linux/lib", "-Xlinker", "--start-group"] + toolkits.map { "-l\($0)" } + ["-Xlinker", "--end-group"], .when(platforms: [.linux])),
                ] + toolkits.map { .linkedLibrary($0, .when(platforms: [.iOS])) }),
        .target(name: "DatumCore", dependencies: ["CKernel"]),
        .target(name: "Datum", dependencies: ["DatumCore"]),
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .gnucxx17
)
