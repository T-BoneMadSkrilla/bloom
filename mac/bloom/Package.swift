// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Bloom",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Bloom", path: "Sources/Bloom")
    ]
)
