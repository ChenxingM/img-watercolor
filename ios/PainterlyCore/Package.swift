// swift-tools-version: 6.0
import PackageDescription

// The engine is platform-independent so the same code runs in the iOS app and
// in a macOS CLI used to cross-check output against the Python reference.
let package = Package(
    name: "PainterlyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PainterlyCore", targets: ["PainterlyCore"]),
        .executable(name: "painterly-cli", targets: ["PainterlyCLI"]),
    ],
    targets: [
        .target(name: "PainterlyCore"),
        .executableTarget(name: "PainterlyCLI", dependencies: ["PainterlyCore"]),
        .testTarget(
            name: "PainterlyCoreTests",
            dependencies: ["PainterlyCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
