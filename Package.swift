// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RecordingPath",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "Core")],
    targets: [
        .executableTarget(name: "RecordingPath", dependencies: [.product(name: "RecordingCore", package: "Core")])
    ]
)
