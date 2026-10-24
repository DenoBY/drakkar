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

// Syntax highlighting: tree-sitter grammars, each a package with one library product.
// SwiftTreeSitter brings the tree-sitter runtime 0.25 (grammar ABI 13–15), pinned in
// Package.resolved; it has no release on that runtime yet, so it is pinned by revision. SQL
// commits its generated parser only on its gh-pages branch. CSS, JavaScript, Lua, Python and YAML
// stay on their last release whose manifest names scanner.c outright: later ones look for it with
// a relative fileExists, which runs outside the package and leaves the scanner unbuilt.
let grammars: [(url: String, version: String, product: String)] = [
    ("https://github.com/tree-sitter/tree-sitter-bash.git", "0.25.1", "TreeSitterBash"),
    ("https://github.com/tree-sitter/tree-sitter-c.git", "0.24.2", "TreeSitterC"),
    ("https://github.com/tree-sitter/tree-sitter-c-sharp.git", "0.23.5", "TreeSitterCSharp"),
    ("https://github.com/tree-sitter/tree-sitter-cpp.git", "0.23.4", "TreeSitterCPP"),
    ("https://github.com/tree-sitter/tree-sitter-css.git", "0.23.2", "TreeSitterCSS"),
    ("https://github.com/tree-sitter/tree-sitter-go.git", "0.25.0", "TreeSitterGo"),
    ("https://github.com/tree-sitter/tree-sitter-html.git", "0.23.2", "TreeSitterHTML"),
    ("https://github.com/tree-sitter/tree-sitter-java.git", "0.23.5", "TreeSitterJava"),
    ("https://github.com/tree-sitter/tree-sitter-javascript.git", "0.23.1", "TreeSitterJavaScript"),
    ("https://github.com/tree-sitter/tree-sitter-json.git", "0.24.8", "TreeSitterJSON"),
    ("https://github.com/fwcd/tree-sitter-kotlin.git", "0.3.8", "TreeSitterKotlin"),
    ("https://github.com/tree-sitter-grammars/tree-sitter-lua.git", "0.3.0", "TreeSitterLua"),
    ("https://github.com/tree-sitter-grammars/tree-sitter-markdown.git", "0.5.4", "TreeSitterMarkdown"),
    ("https://github.com/tree-sitter/tree-sitter-php.git", "0.25.1", "TreeSitterPHP"),
    ("https://github.com/tree-sitter/tree-sitter-python.git", "0.23.6", "TreeSitterPython"),
    ("https://github.com/tree-sitter/tree-sitter-ruby.git", "0.23.1", "TreeSitterRuby"),
    ("https://github.com/tree-sitter/tree-sitter-rust.git", "0.24.2", "TreeSitterRust"),
    ("https://github.com/alex-pinkus/tree-sitter-swift.git", "0.7.4-with-generated-files", "TreeSitterSwift"),
    ("https://github.com/tree-sitter-grammars/tree-sitter-toml.git", "0.7.0", "TreeSitterTOML"),
    ("https://github.com/tree-sitter/tree-sitter-typescript.git", "0.23.2", "TreeSitterTypeScript"),
    ("https://github.com/tree-sitter-grammars/tree-sitter-yaml.git", "0.7.0", "TreeSitterYAML"),
]

func packageName(_ url: String) -> String {
    String(url.split(separator: "/").last ?? "").replacingOccurrences(of: ".git", with: "")
}

let grammarProducts: [Target.Dependency] =
    grammars.map { .product(name: $0.product, package: packageName($0.url)) }
    + [.product(name: "TreeSitterSql", package: "tree-sitter-sql")]

let package = Package(
    name: "Drakkar",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Drakkar", targets: ["Drakkar"])
    ],
    dependencies: [
        // Markdown preview: CommonMark + GFM parser with source positions (Apple's, over cmark-gfm).
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
        .package(
            url: "https://github.com/tree-sitter/swift-tree-sitter.git",
            revision: "cbe31cb3601aa29c1f64b6e4328733511126d6d5"
        ),
        .package(
            url: "https://github.com/DerekStride/tree-sitter-sql.git",
            revision: "e038788e5d4daba82dea35676bf49a216629e141"
        ),
    ] + grammars.map { .package(url: $0.url, exact: Version(stringLiteral: $0.version)) },
    targets: [
        .target(
            name: "DrakkarCore",
            dependencies: [
                .product(name: "Markdown", package: "swift-markdown"),
                .product(name: "SwiftTreeSitter", package: "swift-tree-sitter"),
            ] + grammarProducts,
            swiftSettings: strict
        ),
        .target(name: "DrakkarServices", dependencies: ["DrakkarCore"], swiftSettings: strict),
        .target(name: "DrakkarState", dependencies: ["DrakkarCore", "DrakkarServices"], swiftSettings: mainActor),
        .binaryTarget(name: "GhosttyKit", path: ghosttyKitPath),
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
