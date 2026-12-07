// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "StableGitHub",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "StableGitHub", path: "Sources/StableGitHub")
    ]
)