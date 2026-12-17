// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIIndustry",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FactoryCore"),
        .executableTarget(name: "AIIndustry", dependencies: ["FactoryCore"]),
        .testTarget(name: "FactoryCoreTests", dependencies: ["FactoryCore"]),
    ]
)
