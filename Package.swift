// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Jisei",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "JiseiShared", targets: ["JiseiShared"]),
        .library(name: "JiseiEngine", targets: ["JiseiEngine"]),
    ],
    targets: [
        .target(name: "JiseiShared", path: "Sources/JiseiShared"),
        .testTarget(name: "JiseiSharedTests", dependencies: ["JiseiShared"], path: "Tests/JiseiSharedTests"),
        .target(name: "JiseiEngine", dependencies: ["JiseiShared"], path: "Sources/JiseiEngine"),
        .testTarget(name: "JiseiEngineTests", dependencies: ["JiseiEngine"], path: "Tests/JiseiEngineTests"),
    ],
    swiftLanguageModes: [.v5]
)
