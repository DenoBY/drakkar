import Foundation

/// What a link clicked in a terminal opens: a web page, or a file that exists on this Mac.
enum TerminalLink {
    /// The URL to open for `link`, or nil when it names nothing that can be opened.
    ///
    /// A path may be absolute, start with `~` or be relative to the pane's folder, and may end in
    /// `:line` or `:line:column` as compilers and agents print them; that suffix is dropped. A path
    /// that ends a sentence brings its `.` along (libghostty trims it only from scheme links), so
    /// trailing punctuation is dropped when the path with it names nothing.
    static func url(for link: String, relativeTo directory: URL) -> URL? {
        // Only `scheme://` makes a URL: `file.swift:12` would otherwise parse as scheme `file.swift`.
        if link.contains("://"), let url = URL(string: link), let scheme = url.scheme?.lowercased() {
            if ["http", "https"].contains(scheme) { return url }
            if scheme == "file" { return existing(url.path) }
            return nil
        }
        var path = (link as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = directory.appendingPathComponent(path).path }
        let trimmed = String(path.reversed().drop(while: { ".;!?".contains($0) }).reversed())
        return [path, trimmed].lazy.compactMap { existing($0) ?? existing(withoutPosition($0)) }.first
    }

    private static func existing(_ path: String) -> URL? {
        FileManager.default.fileExists(atPath: path) ? URL(fileURLWithPath: path).standardizedFileURL : nil
    }

    private static func withoutPosition(_ path: String) -> String {
        var parts = path.split(separator: ":", omittingEmptySubsequences: false)
        for _ in 0..<2 where parts.count > 1 && parts.last.map({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) == true {
            parts.removeLast()
        }
        return parts.joined(separator: ":")
    }
}
