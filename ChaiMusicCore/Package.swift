// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ChaiMusicCore",
    defaultLocalization: "en",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "ChaiMusicCore", targets: ["ChaiMusicCore"]),
    ],
    targets: [
        .target(name: "ChaiMusicCore", resources: [.process("Resources")]),
        .testTarget(
            name: "ChaiMusicCoreTests",
            dependencies: ["ChaiMusicCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
