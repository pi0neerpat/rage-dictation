// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BestDictation",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "DictationCore", targets: ["DictationCore"]),
        .executable(name: "BestDictation", targets: ["BestDictation"]),
    ],
    targets: [
        .target(name: "DictationCore"),
        .executableTarget(name: "BestDictation", dependencies: ["DictationCore"]),
        .testTarget(name: "DictationCoreTests", dependencies: ["DictationCore"]),
    ]
)
