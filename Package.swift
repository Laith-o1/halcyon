// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Halcyon",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Halcyon", targets: ["Halcyon"]),
        .library(name: "HalcyonCore", targets: ["HalcyonCore"]),
    ],
    targets: [
        .target(name: "HalcyonCore"),
        .executableTarget(name: "Halcyon", dependencies: ["HalcyonCore"]),
        .testTarget(name: "HalcyonCoreTests", dependencies: ["HalcyonCore"]),
    ],
    swiftLanguageModes: [.v5]
)
