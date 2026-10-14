import Foundation

/// Where a link or an image of a Markdown file points.
package enum MarkdownLinkTarget: Sendable, Hashable {
    /// A web or mail address, opened by the default browser or mail app.
    case external(URL)
    /// A heading of the same file: `#install`.
    case anchor(String)
    /// A file of the same copy, relative to its root, with an optional heading.
    case file(path: String, anchor: String?)
    /// Above the copy's root, another scheme (`file:`, `javascript:`) or nothing: not followed.
    case blocked

    private static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    /// Resolves a link as written in a file of `directory`.
    ///
    /// A path is relative to the file's folder; one starting with `/` is relative to the copy's
    /// root, as GitHub reads it. Percent escapes are decoded; `.` and `..` are folded.
    ///
    /// - Parameters:
    ///   - href: The destination as written: `docs/a.md#b`, `../x.png`, `https://…`, `#install`.
    ///   - directory: Folder of the file in its copy: empty at the root, else ending with `/`.
    /// - Returns: The target; ``blocked`` when the link must not be followed.
    package static func resolve(_ href: String, from directory: String) -> MarkdownLinkTarget {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .blocked }
        if trimmed.hasPrefix("#") {
            let anchor = String(trimmed.dropFirst())
            return .anchor(anchor.removingPercentEncoding ?? anchor)
        }
        if let scheme = scheme(of: trimmed) {
            guard externalSchemes.contains(scheme), let url = URL(string: trimmed) else { return .blocked }
            return .external(url)
        }
        var path = trimmed
        var anchor: String?
        if let hash = path.firstIndex(of: "#") {
            let fragment = String(path[path.index(after: hash)...])
            anchor = fragment.isEmpty ? nil : (fragment.removingPercentEncoding ?? fragment)
            path = String(path[..<hash])
        }
        if let query = path.firstIndex(of: "?") { path = String(path[..<query]) }
        path = path.removingPercentEncoding ?? path
        let joined = path.hasPrefix("/") ? path : directory + path
        guard let folded = fold(joined), !folded.isEmpty else { return .blocked }
        return .file(path: folded, anchor: anchor)
    }

    /// The URL scheme of `href`, lowercased; `nil` for a path.
    private static func scheme(of href: String) -> String? {
        guard let colon = href.firstIndex(of: ":") else { return nil }
        let candidate = href[..<colon]
        guard let first = candidate.first, first.isLetter,
            candidate.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) })
        else { return nil }
        return candidate.lowercased()
    }

    /// Folds `.` and `..` out of a path relative to the root; `nil` when it climbs above it.
    private static func fold(_ path: String) -> String? {
        var parts: [Substring] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".":
                continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default:
                parts.append(part)
            }
        }
        return parts.joined(separator: "/")
    }
}

/// Whether a path is a Markdown file the preview can show.
package enum MarkdownFile {
    private static let extensions: Set<String> = ["md", "markdown"]

    /// True for `.md` and `.markdown`, in any case.
    package static func isMarkdown(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }
}
