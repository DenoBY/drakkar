// swift-tools-version: 6.2

import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]
let mainActor: [SwiftSetting] = strict + [.defaultIsolation(MainActor.self)]

let package = Package(
    name: "Drakkar",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Drakkar", targets: ["Drakkar"])
    ],
    dependencies: [
        // Markdown preview: CommonMark + GFM parser with source positions (Apple's, over cmark-gfm).
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0")
    ],
    targets: [
        .target(
            name: "DrakkarCore",
            dependencies: [.product(name: "Markdown", package: "swift-markdown")],
            swiftSettings: strict
        ),
        .target(name: "DrakkarServices", dependencies: ["DrakkarCore"], swiftSettings: strict),
        .target(name: "DrakkarState", dependencies: ["DrakkarCore", "DrakkarServices"], swiftSettings: mainActor),
        // Built by Scripts/build_ghosttykit.sh from a pinned Ghostty commit.
        .binaryTarget(name: "GhosttyKit", path: "Vendor/GhosttyKit.xcframework"),
        .target(
            name: "DrakkarTerminal",
            dependencies: ["DrakkarCore", "GhosttyKit"],
            swiftSettings: mainActor,
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreText"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Metal"),
                .linkedFramework("QuartzCore"),
            ]
        ),
        .target(
            name: "DrakkarUI",
            dependencies: ["DrakkarCore", "DrakkarState", "DrakkarTerminal"],
            swiftSettings: mainActor
        ),
        .executableTarget(
            name: "Drakkar",
            dependencies: ["DrakkarCore", "DrakkarServices", "DrakkarState", "DrakkarTerminal", "DrakkarUI"],
            swiftSettings: mainActor
        ),
        .testTarget(name: "DrakkarCoreTests", dependencies: ["DrakkarCore"], swiftSettings: strict),
        .testTarget(name: "DrakkarServicesTests", dependencies: ["DrakkarServices"], swiftSettings: strict),
        .testTarget(name: "DrakkarStateTests", dependencies: ["DrakkarState"], swiftSettings: mainActor),
        .testTarget(
            name: "DrakkarTerminalTests",
            dependencies: ["DrakkarCore", "DrakkarTerminal"],
            swiftSettings: mainActor
        ),
        .testTarget(name: "DrakkarUITests", dependencies: ["DrakkarCore", "DrakkarUI"], swiftSettings: mainActor),
    ],
    swiftLanguageModes: [.v6]
)
