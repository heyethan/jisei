// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Jisei",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "JiseiShared", targets: ["JiseiShared"]),
        .library(name: "JiseiEngine", targets: ["JiseiEngine"]),
        .library(name: "JiseiDaemonCore", targets: ["JiseiDaemonCore"]),
        .library(name: "JiseiClient", targets: ["JiseiClient"]),
        .executable(name: "jiseid", targets: ["jiseid"]),
        .executable(name: "jisei", targets: ["jisei"]),
    ],
    targets: [
        .target(name: "JiseiShared", path: "Sources/JiseiShared"),
        .testTarget(name: "JiseiSharedTests", dependencies: ["JiseiShared"], path: "Tests/JiseiSharedTests"),
        .target(name: "JiseiEngine", dependencies: ["JiseiShared"], path: "Sources/JiseiEngine"),
        .testTarget(name: "JiseiEngineTests", dependencies: ["JiseiEngine"], path: "Tests/JiseiEngineTests"),
        .target(name: "JiseiDaemonCore", dependencies: ["JiseiShared", "JiseiEngine"], path: "Sources/JiseiDaemonCore"),
        .target(name: "JiseiClient", dependencies: ["JiseiShared", "JiseiEngine"], path: "Sources/JiseiClient"),
        .testTarget(name: "JiseiClientTests", dependencies: ["JiseiClient", "JiseiShared"], path: "Tests/JiseiClientTests"),
        .executableTarget(name: "jiseid", dependencies: ["JiseiDaemonCore", "JiseiEngine", "JiseiShared"], path: "Sources/jiseid"),
        .executableTarget(name: "jisei", dependencies: ["JiseiClient", "JiseiEngine", "JiseiShared"], path: "Sources/jisei"),
        .testTarget(name: "JiseiDaemonCoreTests", dependencies: ["JiseiDaemonCore", "JiseiClient", "JiseiEngine", "JiseiShared"], path: "Tests/JiseiDaemonCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
