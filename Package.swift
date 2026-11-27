// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Halcyon",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Halcyon", targets: ["Halcyon"]),
        .library(name: "HalcyonCore", targets: ["HalcyonCore"]),
        // Packaged into Halcyon.saver by scripts/make-saver.sh.
        .library(name: "HalcyonSaver", type: .dynamic, targets: ["HalcyonSaver"]),
    ],
    targets: [
        .target(name: "HalcyonCore"),
        // Native scene wallpapers (koi pond, ...). Each registers itself with RuntimeFactory.
        .target(name: "HalcyonScenes", dependencies: ["HalcyonCore"]),
        .executableTarget(name: "Halcyon", dependencies: ["HalcyonCore", "HalcyonScenes"]),
        .target(name: "HalcyonSaver", dependencies: ["HalcyonCore", "HalcyonScenes"]),
        .testTarget(name: "HalcyonCoreTests", dependencies: ["HalcyonCore"]),
        .testTarget(name: "HalcyonScenesTests", dependencies: ["HalcyonCore", "HalcyonScenes"]),
    ],
    swiftLanguageModes: [.v5]
)
