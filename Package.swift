// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Finch",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FinchCore"),
        .executableTarget(name: "Finch", dependencies: ["FinchCore"]),
        .executableTarget(name: "FinchCheck", dependencies: ["FinchCore"]),
    ]
)
