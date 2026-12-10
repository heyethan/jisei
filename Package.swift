// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Jisei",
    platforms: [.macOS(.v15)],
    products: [.library(name: "JiseiShared", targets: ["JiseiShared"])],
    targets: [
        .target(name: "JiseiShared", path: "Sources/JiseiShared"),
        .testTarget(name: "JiseiSharedTests", dependencies: ["JiseiShared"], path: "Tests/JiseiSharedTests"),
    ],
    swiftLanguageModes: [.v5]
)
