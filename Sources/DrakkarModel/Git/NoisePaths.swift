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

    /// Names the Files tree, Open file and Find in files never show, at any depth; the folders they leave out on
    /// request are ``ExcludedFolders``.
    package static let alwaysHidden: Set<String> = [".git", ".DS_Store"]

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
}
