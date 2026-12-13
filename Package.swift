// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacTask",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MacTask", path: "MacTask", exclude: ["AppIcon.icns"]),
        .testTarget(name: "MacTaskTests", dependencies: ["MacTask"], path: "MacTaskTests"),
    ]
)
