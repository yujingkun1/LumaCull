// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "LumaCull", platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(name: "LumaCull"),
        .testTarget(name: "LumaCullTests", dependencies: ["LumaCull"])
    ]
)
