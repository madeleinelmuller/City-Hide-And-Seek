// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SeekCore",
    platforms: [.macOS(.v14), .iOS(.v18)],
    targets: [
        .target(name: "SeekCore", path: "HideAndSeek/Core"),
        .testTarget(name: "SeekCoreTests", dependencies: ["SeekCore"])
    ]
)
