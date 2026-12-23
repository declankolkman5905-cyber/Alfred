// swift-tools-version:5.10
// UltronKit: Swift interface to the ULTRON kernel for the Jarvis iPhone app.
// Build the binary first: scripts/build_xcframework.sh
import PackageDescription

let package = Package(
    name: "UltronKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "UltronKit", targets: ["UltronKit"])],
    targets: [
        .binaryTarget(name: "UltronFFI", path: "UltronFFI.xcframework"),
        .target(name: "UltronKit", dependencies: ["UltronFFI"]),
        .testTarget(name: "UltronKitTests", dependencies: ["UltronKit"]),
    ]
)
