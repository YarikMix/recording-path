// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RecordingCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "RecordingCore", targets: ["RecordingCore"])],
    targets: [
        .target(name: "RecordingCore"),
        .testTarget(name: "RecordingCoreTests", dependencies: ["RecordingCore"])
    ]
)
