// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DiceCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "DiceCore", targets: ["DiceCore"])],
    targets: [
        .target(name: "DiceCore"),
        .testTarget(name: "DiceCoreTests", dependencies: ["DiceCore"], resources: [.copy("Traces")]),
    ]
)
