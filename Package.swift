// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RageDictation",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DictationCore", targets: ["DictationCore"]),
        .executable(name: "RageDictation", targets: ["RageDictation"]),
        .executable(name: "RageDictationIM", targets: ["RageDictationIM"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.18.7", traits: []),
    ],
    targets: [
        .target(
            name: "DictationCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "RageDictation",
            dependencies: ["DictationCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "RageDictationIM",
            dependencies: ["DictationCore"],
            path: "Sources/RageDictationIM",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.linkedFramework("InputMethodKit")]
        ),
        .testTarget(
            name: "DictationCoreTests",
            dependencies: ["DictationCore", "RageDictation"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
