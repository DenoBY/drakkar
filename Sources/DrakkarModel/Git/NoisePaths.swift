#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Tool and build folders hidden from change lists by default, like ignored files in an IDE.
package enum NoisePaths {
    /// Names that are noise at any depth.
    package static let anywhere: Set<String> = [
        ".idea", ".vscode", ".git", ".DS_Store", "node_modules", "__pycache__",
        ".venv", "venv", ".next", ".nuxt", ".pytest_cache", ".mypy_cache",
        ".gradle", ".cache", ".build",
    ]

    /// Names that are noise only at the repository root.
    ///
    /// Sources use them too: Laravel keeps published package views in `resources/views/vendor`.
    package static let rootOnly: Set<String> = ["vendor", "dist", "build", "target", "coverage"]

    /// Names the Files tree, Open file and Find in files never show, at any depth.
    package static let alwaysHidden: Set<String> = [".git", ".DS_Store"]

    /// Lowercased folder names the Files tree, Open file and Find in files leave out at any depth.
    ///
    /// At the root ``rootOnly`` is excluded too. The always hidden names are not among them:
    /// those never show, excluded folders do on request.
    package static let excludedAnywhere: Set<String> = Set(
        anywhere.subtracting(alwaysHidden).union(["Pods", "Carthage", "DerivedData"]).map { $0.lowercased() }
    )

    /// Returns whether a path relative to the repository root lies in a noise folder.
    ///
    /// A folder's own path ends with `/`: `vendor/` is noise, `vendor` alone is a file name.
    package static func isNoise(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        if components.count > 1, rootOnly.contains(String(components[0])) {
            return true
        }
        return components.contains { anywhere.contains(String($0)) }
    }

    /// Returns whether a path relative to the repository root lies in an excluded folder, whatever its case.
    ///
    /// Only folders are matched, and a folder's own path ends with `/`: `Vendor/` is excluded,
    /// `vendor` alone is a file name.
    package static func isExcluded(_ path: String) -> Bool {
        let folders = path.lowercased().split(separator: "/", omittingEmptySubsequences: false).dropLast()
        if let first = folders.first, rootOnly.contains(String(first)) {
            return true
        }
        return folders.contains { excludedAnywhere.contains(String($0)) }
    }

    /// Returns whether a path of a copy lies in an excluded folder, counted from the copy's root and from
    /// each repository in it: in a folder of several repositories `web/vendor/` is excluded as `vendor/` is.
    /// `roots` are where the copy's nested repositories start, each ending with `/`: `web/`.
    package static func isExcluded(_ path: String, roots: [String]) -> Bool {
        isExcluded(path) || roots.contains { path.hasPrefix($0) && isExcluded(String(path.dropFirst($0.count))) }
    }
}
