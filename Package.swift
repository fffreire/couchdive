// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Couchdive",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CouchdiveCore"),
        .executableTarget(name: "Couchdive", dependencies: ["CouchdiveCore"]),
        .testTarget(name: "CouchdiveCoreTests", dependencies: ["CouchdiveCore"]),
    ]
)
