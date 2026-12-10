// swift-tools-version:5.9
import PackageDescription

// LookLeapCore is plain Swift with no Apple-only imports, so its tests also run
// on Linux. Everything that touches the camera, Vision or AppKit lives in
// LookLeapMac and is only part of the package on macOS.
var products: [Product] = [
    .library(name: "LookLeapCore", targets: ["LookLeapCore"]),
]

var targets: [Target] = [
    .target(name: "LookLeapCore"),
    .testTarget(name: "LookLeapCoreTests", dependencies: ["LookLeapCore"]),
]

#if os(macOS)
products.append(.executable(name: "LookLeap", targets: ["LookLeap"]))
targets.append(contentsOf: [
    .target(name: "LookLeapMac", dependencies: ["LookLeapCore"]),
    .executableTarget(name: "LookLeap", dependencies: ["LookLeapMac"]),
    .testTarget(
        name: "LookLeapMacTests",
        dependencies: ["LookLeapMac"],
        resources: [.copy("Fixtures")]
    ),
])
#endif

let package = Package(
    name: "LookLeap",
    platforms: [.macOS(.v13)],
    products: products,
    targets: targets
)
