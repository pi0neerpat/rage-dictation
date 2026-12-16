// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RageDictation",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DictationCore", targets: ["DictationCore"]),
        .executable(name: "RageDictation", targets: ["RageDictation"]),
    ],
    targets: [
        .target(name: "DictationCore"),
        .executableTarget(name: "RageDictation", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
    ]
)
