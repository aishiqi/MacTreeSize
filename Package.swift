// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacTreeSize",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "TreeSizeCore"),
        .executableTarget(name: "MacTreeSize", dependencies: ["TreeSizeCore"]),
        .testTarget(name: "TreeSizeCoreTests", dependencies: ["TreeSizeCore"]),
        .testTarget(name: "MacTreeSizeTests", dependencies: ["MacTreeSize"]),
    ]
)
