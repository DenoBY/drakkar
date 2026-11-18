#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The kind of file a Find in files match is in, best first: the results come in this order.
package enum SearchFileKind: Int, Sendable, Hashable, CaseIterable, Comparable {
    /// The project's own code.
    case source
    /// Tests of the code, by folder or by name.
    case test
    /// Templates and styles.
    case template
    /// Configuration, documentation and anything else that is not code.
    case configuration
    /// Generated and service files: lock files, minified files, source maps, logs, build output.
    case generated

    package static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The kind of the file at `path`, relative to the searched copy's root.
    package static func of(_ path: String) -> Self {
        let components = path.split(separator: "/").map(String.init)
        guard let own = components.last else { return .configuration }
        let name = own.lowercased()
        let folders = components.dropLast().map { $0.lowercased() }
        if SearchFileTable.isGenerated(name: name, folders: folders, path: path) { return .generated }
        if SearchFileTable.isTest(name: own, folders: folders) { return .test }
        if SearchFileTable.templateSuffixes.contains(where: name.hasSuffix) { return .template }
        if let ext = SearchFileTable.extension(of: name), SearchFileTable.sourceExtensions.contains(ext) {
            return .source
        }
        return .configuration
    }
}

/// What tells the kinds of files apart and what Find in files leaves out unless Include excluded is ticked,
/// beside the excluded folders of ``NoisePaths``.
package enum SearchFileTable {
    /// Extensions of code, lowercased.
    static let sourceExtensions: Set<String> = [
        "php", "swift", "ts", "tsx", "mts", "cts", "js", "jsx", "mjs", "cjs", "py", "go", "rb", "java", "kt", "kts",
        "rs", "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "hxx", "m", "mm", "cs", "scala", "dart", "lua", "ex", "exs",
        "erl", "hs", "clj", "zig", "pl", "r", "groovy", "sh", "bash", "zsh", "fish", "sql", "proto", "graphql",
    ]

    /// Ends of the names of templates and styles, lowercased; `.blade.php` before plain PHP is checked.
    static let templateSuffixes = [
        ".blade.php", ".twig", ".erb", ".html", ".htm", ".vue", ".svelte", ".css", ".scss", ".sass", ".less",
        ".hbs", ".mustache", ".ejs", ".jinja", ".j2", ".njk", ".haml", ".slim", ".pug",
    ]

    /// Folders that hold tests, lowercased.
    static let testFolders: Set<String> = ["tests", "test", "spec", "specs", "__tests__"]

    /// Lock files of package managers, by exact name.
    package static let lockFiles: Set<String> = [
        "composer.lock", "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "Cargo.lock", "Gemfile.lock",
        "Package.resolved", "poetry.lock", "Podfile.lock", "bun.lock",
    ]

    /// Name patterns of generated files, as `*.ext` globs: minified files, source maps, logs.
    package static let generatedGlobs = ["*.min.js", "*.min.css", "*.map", "*.log"]

    /// Folders of generated or service files under the root, without the trailing `/`: Laravel's logs,
    /// caches, compiled views and Vite build.
    package static let generatedRootFolders = [
        "storage/logs", "storage/framework/cache", "storage/framework/views", "bootstrap/cache", "public/build",
    ]

    /// Folders of build output: anywhere for `.next`, at the root for the others, as ``NoisePaths`` treats them.
    static let buildAnywhere: Set<String> = [".next", "__snapshots__"]

    /// Returns whether Find in files leaves the file at `path` out unless Include excluded is ticked.
    ///
    /// A lock file, a minified file, a source map, a log, or a file in a folder of ``generatedRootFolders``; the
    /// excluded folders of ``NoisePaths`` are told apart there.
    package static func isExcluded(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        if lockFiles.contains(name) || isGeneratedName(name.lowercased()) { return true }
        return isInGeneratedFolder(path)
    }

    /// Returns whether a folder, relative to the root and without the trailing `/`, is one of
    /// ``generatedRootFolders`` or lies inside one.
    package static func isGeneratedFolder(_ folder: String) -> Bool {
        isInGeneratedFolder(folder + "/")
    }

    static func isGenerated(name: String, folders: [String], path: String) -> Bool {
        if lockFiles.contains(where: { $0.lowercased() == name }) || isGeneratedName(name) || name.hasSuffix(".snap") {
            return true
        }
        if let first = folders.first, NoisePaths.rootOnly.contains(first), first != "vendor" { return true }
        if folders.contains(where: buildAnywhere.contains) { return true }
        return isInGeneratedFolder(path)
    }

    /// Returns whether a file is a test by its folders (lowercased) or its name as written: `UserTest.php`,
    /// `FilesTests.swift`, `user_test.go`, `test_user.py`, `user.spec.ts`, `user.test.js`; `latest.php` is not.
    static func isTest(name: String, folders: [String]) -> Bool {
        if folders.contains(where: testFolders.contains) { return true }
        let stem = String(name.prefix { $0 != "." })
        let lower = name.lowercased()
        return stem.hasSuffix("Test") || stem.hasSuffix("Tests") || stem.hasSuffix("_test") || stem.hasPrefix("test_")
            || lower.contains(".spec.") || lower.contains(".test.")
    }

    static func `extension`(of name: String) -> String? {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        return String(name[name.index(after: dot)...])
    }

    private static func isGeneratedName(_ name: String) -> Bool {
        name.contains(".min.") || name.hasSuffix(".map") || name.hasSuffix(".log")
    }

    private static func isInGeneratedFolder(_ path: String) -> Bool {
        generatedRootFolders.contains { path.hasPrefix($0 + "/") }
    }
}

/// How far apart two files of a copy are: the folders up from one and down to the other.
package enum SearchDistance {
    /// The steps from the folder of `from` to the folder of `to`, both relative to the same root; 0 in one folder.
    package static func between(_ from: String, _ to: String) -> Int {
        let start = from.split(separator: "/").dropLast()
        let end = to.split(separator: "/").dropLast()
        let shared = zip(start, end).prefix { $0 == $1 }.count
        return start.count - shared + end.count - shared
    }
}
