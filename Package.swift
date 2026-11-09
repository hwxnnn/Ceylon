// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CeylonCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CeylonCore", targets: ["CeylonCore"])],
    targets: [
        .target(name: "CeylonCore"),
        .testTarget(name: "CeylonCoreTests", dependencies: ["CeylonCore"])
    ]
)
