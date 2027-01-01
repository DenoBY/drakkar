// swift-tools-version: 6.2

import Foundation
import PackageDescription

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]
let mainActor: [SwiftSetting] = strict + [.defaultIsolation(MainActor.self)]

// Built by Scripts/build_ghosttykit.sh from a pinned Ghostty commit. A worktree
// under .claude/worktrees that has no Vendor yet uses the main checkout's, so a
// plain `swift build` works there; anywhere else a missing Vendor stays an error.
// SwiftPM caches this choice, so the script links Vendor to the same files.
let ghosttyKit = "Vendor/GhosttyKit.xcframework"
let mainCheckoutGhosttyKit = "../../../" + ghosttyKit
let ghosttyKitPath =
    Context.packageDirectory.contains("/.claude/worktrees/")
        && !FileManager.default.fileExists(atPath: "\(Context.packageDirectory)/\(ghosttyKit)")
        && FileManager.default.fileExists(atPath: "\(Context.packageDirectory)/\(mainCheckoutGhosttyKit)")
    ? mainCheckoutGhosttyKit : ghosttyKit

// Syntax highlighting: tree-sitter, its Swift wrapper and the grammars live in
// ThirdParty/tree-sitter as sources (versions in its VERSIONS file), so a build
// clones none of them; Scripts/vendor_grammar.sh refreshes a grammar.
let treeSitter = "ThirdParty/tree-sitter/"
/// Each grammar's module, the repository folder it was copied to and the folder of its src/ there.
let grammars: [(module: String, repository: String, folder: String)] = [
    ("TreeSitterBash", "tree-sitter-bash", "."),
    ("TreeSitterC", "tree-sitter-c", "."),
    ("TreeSitterCSharp", "tree-sitter-c-sharp", "."),
    ("TreeSitterCPP", "tree-sitter-cpp", "."),
    ("TreeSitterCSS", "tree-sitter-css", "."),
    ("TreeSitterDockerfile", "tree-sitter-dockerfile", "."),
    ("TreeSitterGo", "tree-sitter-go", "."),
    ("TreeSitterHTML", "tree-sitter-html", "."),
    ("TreeSitterJava", "tree-sitter-java", "."),
    ("TreeSitterJavadoc", "tree-sitter-javadoc", "."),
    ("TreeSitterJavaScript", "tree-sitter-javascript", "."),
    ("TreeSitterJSDoc", "tree-sitter-jsdoc", "."),
    ("TreeSitterJSON", "tree-sitter-json", "."),
    ("TreeSitterKotlin", "tree-sitter-kotlin", "."),
    ("TreeSitterLua", "tree-sitter-lua", "."),
    ("TreeSitterMake", "tree-sitter-make", "."),
    ("TreeSitterMarkdown", "tree-sitter-markdown", "tree-sitter-markdown"),
    ("TreeSitterMarkdownInline", "tree-sitter-markdown", "tree-sitter-markdown-inline"),
    ("TreeSitterPHP", "tree-sitter-php", "php"),
    ("TreeSitterPHPDoc", "tree-sitter-phpdoc", "."),
    ("TreeSitterPython", "tree-sitter-python", "."),
    ("TreeSitterRuby", "tree-sitter-ruby", "."),
    ("TreeSitterRust", "tree-sitter-rust", "."),
    ("TreeSitterSql", "tree-sitter-sql", "."),
    ("TreeSitterSwift", "tree-sitter-swift", "."),
    ("TreeSitterTOML", "tree-sitter-toml", "."),
    ("TreeSitterTSX", "tree-sitter-typescript", "tsx"),
    ("TreeSitterTypeScript", "tree-sitter-typescript", "typescript"),
    ("TreeSitterYAML", "tree-sitter-yaml", "."),
]

let grammarTargets: [Target] = grammars.map { grammar in
    let folder = grammar.folder == "." ? "" : grammar.folder + "/"
    let scanner = "\(Context.packageDirectory)/\(treeSitter)\(grammar.repository)/\(folder)src/scanner.c"
    return .target(
        name: grammar.module,
        path: treeSitter + grammar.repository,
        // Only the parser and its scanner: other C files in src/, such as YAML's schema.*.c, come in by #include.
        sources: [folder + "src/parser.c"]
            + (FileManager.default.fileExists(atPath: scanner) ? [folder + "src/scanner.c"] : []),
        publicHeadersPath: folder + "include",
        // Generated code: its warnings are upstream's.
        cSettings: [.headerSearchPath(folder + "src"), .unsafeFlags(["-w"])]
    )
}

// The Linux host's own packages: SwiftNIO for its pipes and sockets, swift-log for its log. macOS declares them
// too, so the one Package.resolved pins them, transitive ones included, for the Linux build.
let hostPackages: [Package.Dependency] = [
    .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.0"),
    .package(url: "https://github.com/apple/swift-log.git", exact: "1.18.0"),
    .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.4.0"),
    .package(url: "https://github.com/apple/swift-nio-ssl.git", exact: "2.39.1"),
]

// On macOS the host's tests also run it on the platform the app gives it; on Linux they run `drakkar-host` too.
#if os(macOS)
    let hostTestDependencies: [Target.Dependency] = [
        "DrakkarModel", "DrakkarProtocol", "DrakkarHost", "DrakkarHostDarwin", "DrakkarLink", "DrakkarLocalFiles",
        "DrakkarRelayStandIns", "DrakkarTestSupport",
        // Workaround: never built on macOS, it only marks its packages as used. Without it every macOS build warns
        // "dependency 'swift-nio' is not used by any target" (checkAllDependenciesAreUsed in SwiftPM's
        // Sources/PackageGraph/ModulesGraph+Loading.swift). swift-log needs none: SwiftPM skips the check for a
        // package with traits. Remove when a macOS target uses them.
        .product(name: "NIOCore", package: "swift-nio", condition: .when(platforms: [.linux])),
        .product(name: "NIOSSL", package: "swift-nio-ssl", condition: .when(platforms: [.linux])),
    ]
#else
    // DrakkarHostLinux for the parts of the Linux platform the tests' platform takes, as the server probe.
    let hostTestDependencies: [Target.Dependency] = [
        "DrakkarModel", "DrakkarProtocol", "DrakkarHost", "DrakkarHostLinux", "DrakkarLink", "DrakkarLocalFiles",
        "DrakkarRelayStandIns", "DrakkarTestSupport", "drakkar-host",
    ]
#endif

// What the app shares with a Linux host, the model, the host protocol, the local files and the host's engine:
// FoundationEssentials, Synchronization and libc only.
let sharedTargets: [Target] = [
    .target(name: "DrakkarModel", swiftSettings: strict),
    .target(name: "DrakkarProtocol", dependencies: ["DrakkarModel"], swiftSettings: strict),
    // The disk work the app and a host both do on their own machine: the one writer of their data files, and the local
    // end of an SSH connection's copy, opened by descriptors inside the folders a caller may use.
    .target(name: "DrakkarLocalFiles", dependencies: ["DrakkarModel"], swiftSettings: strict),
    .testTarget(
        name: "DrakkarLocalFilesTests",
        dependencies: ["DrakkarLocalFiles", "DrakkarModel", "DrakkarTestSupport"],
        swiftSettings: strict
    ),
    // The relay in memory and a phone that pairs over it, for the tests and the app's scenarios. The app builds it too,
    // so it is empty outside a debug build.
    .target(
        name: "DrakkarRelayStandIns",
        dependencies: ["DrakkarHost", "DrakkarLink", "DrakkarModel", "DrakkarProtocol"],
        path: "Tests/DrakkarRelayStandIns",
        swiftSettings: strict
    ),
    // What the test targets share (waiting, the hang guard, temporary folders and repositories, fakes of the model's
    // and the host's protocols): a library only test targets depend on, so it builds on Linux with the host's tests.
    .target(
        name: "DrakkarTestSupport",
        dependencies: [
            "DrakkarHost", "DrakkarLink", "DrakkarLocalFiles", "DrakkarModel", "DrakkarProtocol",
            "DrakkarRelayStandIns", .product(name: "Crypto", package: "swift-crypto"),
        ],
        path: "Tests/DrakkarTestSupport",
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarModelTests",
        dependencies: ["DrakkarModel", "DrakkarTestSupport"],
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarProtocolTests",
        dependencies: ["DrakkarModel", "DrakkarProtocol", "DrakkarTestSupport"],
        exclude: ["Fixtures"],
        swiftSettings: strict
    ),
    .target(
        name: "DrakkarLink",
        dependencies: ["DrakkarModel", "DrakkarProtocol", .product(name: "Crypto", package: "swift-crypto")],
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarLinkTests",
        dependencies: [
            "DrakkarLink", "DrakkarModel", "DrakkarProtocol", "DrakkarRelayStandIns", "DrakkarTestSupport",
        ],
        exclude: ["Fixtures"],
        swiftSettings: strict
    ),
    .target(
        name: "DrakkarHost",
        dependencies: ["DrakkarLink", "DrakkarLocalFiles", "DrakkarModel", "DrakkarProtocol"],
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarHostTests",
        dependencies: hostTestDependencies,
        exclude: ["Fixtures"],
        swiftSettings: strict
    ),
]

let appTargets: [Target] = [
    .target(
        name: "DrakkarCore",
        dependencies: [
            "DrakkarModel",
            .product(name: "Markdown", package: "swift-markdown"),
            "SwiftTreeSitter",
        ] + grammars.map { .target(name: $0.module) },
        swiftSettings: strict
    ),
    .target(
        name: "TreeSitter",
        path: treeSitter + "tree-sitter/lib",
        exclude: [
            "src/unicode/ICU_SHA", "src/unicode/README.md", "src/unicode/LICENSE", "src/wasm/stdlib-symbols.txt",
            "src/lib.c",
        ],
        sources: ["src"],
        publicHeadersPath: "include",
        cSettings: [
            .headerSearchPath("src"), .define("_POSIX_C_SOURCE", to: "200112L"), .define("_DEFAULT_SOURCE"),
            .define("_DARWIN_C_SOURCE"),
        ]
    ),
    // Upstream's code in its own language mode: it predates Swift 6 strict concurrency.
    .target(
        name: "SwiftTreeSitter",
        dependencies: ["TreeSitter"],
        path: treeSitter + "swift-tree-sitter/SwiftTreeSitter",
        swiftSettings: [.swiftLanguageMode(.v5), .enableExperimentalFeature("StrictConcurrency")]
    ),
    .target(
        name: "DrakkarServices",
        dependencies: ["DrakkarCore", "DrakkarLocalFiles", "DrakkarModel"],
        swiftSettings: strict
    ),
    .target(
        name: "DrakkarState",
        dependencies: ["DrakkarCore", "DrakkarModel", "DrakkarProtocol", "DrakkarServices"],
        swiftSettings: mainActor
    ),
    .target(name: "DrakkarLinkDarwin", dependencies: ["DrakkarLink", "DrakkarProtocol"], swiftSettings: strict),
    .target(
        name: "DrakkarHostDarwin",
        dependencies: ["DrakkarHost", "DrakkarLink", "DrakkarLinkDarwin", "DrakkarModel", "DrakkarProtocol"],
        swiftSettings: strict,
        linkerSettings: [.linkedFramework("CoreGraphics")]
    ),
    .binaryTarget(name: "GhosttyKit", path: ghosttyKitPath),
    .target(
        name: "DrakkarTerminal",
        dependencies: ["DrakkarCore", "DrakkarModel", "GhosttyKit"],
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
        dependencies: ["DrakkarCore", "DrakkarModel", "DrakkarState", "DrakkarTerminal"],
        swiftSettings: mainActor
    ),
    .executableTarget(
        name: "Drakkar",
        dependencies: [
            "DrakkarCore", "DrakkarHost", "DrakkarHostDarwin", "DrakkarLink", "DrakkarMachineLink", "DrakkarModel",
            "DrakkarProtocol", "DrakkarRelayStandIns", "DrakkarRemote", "DrakkarServices", "DrakkarState",
            "DrakkarTerminal", "DrakkarUI",
            .product(name: "Sparkle", package: "Sparkle"),
        ],
        swiftSettings: mainActor
    ),
    // ssh to servers: the Mac's side of a remote machine.
    .target(name: "DrakkarRemote", dependencies: ["DrakkarModel", "DrakkarProtocol"], swiftSettings: strict),
    // The machine screens' models and the machine list run over ssh and the servers' hosts: the UI never imports
    // DrakkarRemote.
    .target(
        name: "DrakkarMachineLink",
        dependencies: ["DrakkarCore", "DrakkarModel", "DrakkarProtocol", "DrakkarRemote", "DrakkarState"],
        swiftSettings: mainActor
    ),
    // The command a surface of a server's terminal runs: it attaches to the session through the app.
    .executableTarget(
        name: "drakkar-remote",
        dependencies: ["DrakkarProtocol", "DrakkarRemote"],
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarRemoteTests",
        dependencies: [
            "DrakkarCore", "DrakkarHost", "DrakkarHostDarwin", "DrakkarLink", "DrakkarLinkDarwin",
            "DrakkarMachineLink", "DrakkarModel", "DrakkarProtocol", "DrakkarRelayStandIns", "DrakkarRemote",
            "DrakkarServices", "DrakkarState", "DrakkarTestSupport",
        ],
        exclude: ["Fixtures"],
        swiftSettings: strict
    ),
    // The host's macOS platform on its own: what the host's tests do not reach through the engine.
    .testTarget(
        name: "DrakkarHostDarwinTests",
        dependencies: [
            "DrakkarHost", "DrakkarHostDarwin", "DrakkarLink", "DrakkarLinkDarwin", "DrakkarModel", "DrakkarProtocol",
            "DrakkarRelayStandIns", "DrakkarTestSupport",
        ],
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarCoreTests",
        dependencies: ["DrakkarCore", "DrakkarModel", "SwiftTreeSitter"],
        exclude: ["Files/Fixtures"],
        swiftSettings: strict
    ),
    // The git the services run in their tests is the host's own.
    .testTarget(
        name: "DrakkarServicesTests",
        dependencies: [
            "DrakkarCore", "DrakkarHost", "DrakkarHostDarwin", "DrakkarLocalFiles", "DrakkarModel", "DrakkarProtocol",
            "DrakkarServices", "DrakkarTestSupport",
        ],
        exclude: ["Fixtures"],
        swiftSettings: strict
    ),
    .testTarget(
        name: "DrakkarStateTests",
        dependencies: [
            "DrakkarCore", "DrakkarHost", "DrakkarHostDarwin", "DrakkarLink", "DrakkarModel", "DrakkarProtocol",
            "DrakkarRelayStandIns", "DrakkarServices", "DrakkarState", "DrakkarTestSupport",
        ],
        swiftSettings: mainActor
    ),
    .testTarget(
        name: "DrakkarTerminalTests",
        dependencies: ["DrakkarCore", "DrakkarModel", "DrakkarTerminal", "DrakkarTerminalRig", "DrakkarTestSupport"],
        swiftSettings: mainActor
    ),
    .target(
        name: "DrakkarTerminalRig",
        dependencies: ["DrakkarCore", "DrakkarModel", "DrakkarTerminal", "DrakkarTestSupport"],
        path: "Tests/DrakkarTerminalRig",
        swiftSettings: mainActor
    ),
    .testTarget(
        name: "DrakkarUITests",
        dependencies: [
            "DrakkarCore", "DrakkarHost", "DrakkarHostDarwin", "DrakkarModel", "DrakkarProtocol", "DrakkarServices",
            "DrakkarState", "DrakkarTerminal", "DrakkarTestSupport", "DrakkarUI",
        ],
        swiftSettings: mainActor
    ),
    // What lives in the app itself and no scenario reaches: Sparkle.
    .testTarget(
        name: "DrakkarTests",
        dependencies: [
            "Drakkar", "DrakkarHost", "DrakkarModel", "DrakkarProtocol", "DrakkarServices", "DrakkarState",
            "DrakkarTerminal", "DrakkarTerminalRig", "DrakkarTestSupport", "DrakkarUI",
            .product(name: "Sparkle", package: "Sparkle"),
        ],
        swiftSettings: mainActor
    ),
]

// A Linux host is built from this same manifest, which on Linux leaves out the app: GhosttyKit is a macOS
// framework, the app needs AppKit, and Markdown and tree-sitter serve only the app.
#if os(macOS)
    let package = Package(
        name: "Drakkar",
        platforms: [.macOS(.v26)],
        products: [
            .executable(name: "Drakkar", targets: ["Drakkar"])
        ],
        dependencies: [
            // Markdown preview: CommonMark + GFM parser with source positions (Apple's, over cmark-gfm).
            .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
            // Updates: checks drakkar.run's appcast, downloads in the background, installs on quit. The app only.
            .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        ] + hostPackages,
        targets: sharedTargets + appTargets + grammarTargets,
        swiftLanguageModes: [.v6]
    )
#else
    let package = Package(
        name: "Drakkar",
        dependencies: hostPackages,
        targets: sharedTargets + [
            // Links the shared modules alone into a static executable: Scripts/check_shared_linux.sh sees what they
            // pull in.
            .executableTarget(
                name: "DrakkarSharedProbe",
                dependencies: ["DrakkarModel", "DrakkarProtocol", "DrakkarHost", "DrakkarLink"],
                swiftSettings: strict
            ),
            .target(
                name: "DrakkarHostLinux",
                dependencies: [
                    "CDrakkarPTY", "CGhosttyVT", "DrakkarHost", "DrakkarLink", "DrakkarLocalFiles", "DrakkarModel",
                    "DrakkarProtocol",
                    .product(name: "NIOCore", package: "swift-nio"),
                    .product(name: "NIOHTTP1", package: "swift-nio"),
                    .product(name: "NIOPosix", package: "swift-nio"),
                    .product(name: "NIOSSL", package: "swift-nio-ssl"),
                    .product(name: "NIOTLS", package: "swift-nio"),
                    .product(name: "NIOWebSocket", package: "swift-nio"),
                    .product(name: "Crypto", package: "swift-crypto"),
                    .product(name: "Logging", package: "swift-log"),
                ],
                swiftSettings: strict
            ),
            // The start of a program with a working folder, a controlling terminal and only its stdio, and the
            // pseudo-terminal itself.
            .target(name: "CDrakkarPTY", cSettings: [.define("_GNU_SOURCE")]),
            // libghostty-vt of Scripts/build_ghostty_vt.sh, the sessions' headless terminal: its include and lib
            // folders come as -Xcc -I and -Xlinker -L, since the manifest does not know the target architecture.
            .systemLibrary(name: "CGhosttyVT"),
            .testTarget(
                name: "DrakkarHostLinuxTests",
                dependencies: [
                    "CGhosttyVT", "DrakkarHost", "DrakkarHostLinux", "DrakkarLink", "DrakkarModel", "DrakkarProtocol",
                    "DrakkarTestSupport", .product(name: "NIOCore", package: "swift-nio"),
                    .product(name: "NIOPosix", package: "swift-nio"),
                    .product(name: "NIOSSL", package: "swift-nio-ssl"),
                    .product(name: "NIOWebSocket", package: "swift-nio"),
                    .product(name: "Logging", package: "swift-log"),
                ],
                swiftSettings: strict
            ),
            // The host a server runs: `Scripts/build_host.sh` builds it as one static binary.
            .executableTarget(
                name: "drakkar-host",
                dependencies: ["DrakkarHost", "DrakkarHostLinux", "DrakkarModel", "DrakkarProtocol"],
                swiftSettings: strict
            ),
        ],
        swiftLanguageModes: [.v6]
    )
#endif
