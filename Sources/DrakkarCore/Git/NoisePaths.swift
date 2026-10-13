import Foundation

/// Tool and build folders hidden from change lists by default, like ignored files in an IDE.
package enum NoisePaths {
    /// Names that are noise at any depth.
    package static let anywhere: Set<String> = [
        ".idea", ".vscode", ".git", ".DS_Store", "node_modules", "__pycache__",
        ".venv", "venv", ".next", ".nuxt", ".pytest_cache", ".mypy_cache",
        ".gradle", ".cache",
    ]

    /// Names that are noise only at the repository root.
    ///
    /// Sources use them too: Laravel keeps published package views in `resources/views/vendor`.
    package static let rootOnly: Set<String> = ["vendor", "dist", "build", "target", "coverage"]

    /// Returns whether a path relative to the repository root lies in a noise folder.
    package static func isNoise(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        if components.count > 1, rootOnly.contains(String(components[0])) {
            return true
        }
        return components.contains { anywhere.contains(String($0)) }
    }

    /// Returns whether a folder with this name is noise when met during a directory scan.
    ///
    /// Unlike `isNoise(_:)` it also treats root-only names as noise: a scan of subfolders
    /// has no root-relative path yet and has no reason to descend into them.
    package static func isNoiseDirectory(named name: String) -> Bool {
        anywhere.contains(name) || rootOnly.contains(name)
    }
}
