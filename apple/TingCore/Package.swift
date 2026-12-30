// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TingCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "TingCore", targets: ["TingCore"]),
        .library(name: "LuntaCore", targets: ["LuntaCore"]),
    ],
    targets: [
        // Both generated Swift modules call into the same Rust archive.
        .binaryTarget(name: "TingCoreFFI", path: "TingCoreFFI.xcframework"),
        .target(
            name: "LuntaCore",
            dependencies: ["TingCoreFFI"],
            linkerSettings: [
                .linkedFramework("Security"),
                .linkedFramework("CoreFoundation"),
                .linkedLibrary("iconv"),
            ]
        ),
        .target(name: "TingCore", dependencies: ["LuntaCore", "TingCoreFFI"]),
    ]
)
