#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitParser {
    /// Parses a `.git` file: the git directory its first line names, `gitdir: <path>`.
    ///
    /// - Parameter text: The file's text.
    /// - Returns: The path as written, relative or absolute; `nil` for any other first line or an empty path.
    package static func gitdir(_ text: String) -> String? {
        let prefix = "gitdir:"
        guard let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix(prefix) else { return nil }
        let path = line.dropFirst(prefix.count).trimming(.whitespaces)
        return path.isEmpty ? nil : path
    }

    /// Parses `.gitmodules`: the submodules on the first level of the repository, by their `path`.
    ///
    /// - Parameter text: The file's text.
    /// - Returns: The first-level folder names; a submodule deeper down is left out.
    package static func firstLevelSubmodules(_ text: String) -> Set<String> {
        var paths = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimming(.whitespaces) == "path" else { continue }
            var path = parts[1].trimming(.whitespaces)
            if path.hasPrefix("\""), path.hasSuffix("\""), path.count >= 2 {
                path = String(path.dropFirst().dropLast())
            }
            if path.hasSuffix("/") { path.removeLast() }
            if !path.isEmpty, !path.contains("/") { paths.insert(path) }
        }
        return paths
    }
}
