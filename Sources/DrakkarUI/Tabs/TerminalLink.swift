import Foundation
import UniformTypeIdentifiers

/// What a link clicked in a terminal opens: a web page, or a file that exists on this Mac.
enum TerminalLink {
    /// The URL to open for `link`, or nil when it names nothing that can be opened.
    ///
    /// A path may be absolute, start with `~` or be relative to the pane's folder, and may end in
    /// `:line` or `:line:column` as compilers and agents print them; that suffix is dropped. A path
    /// that ends a sentence brings its `.` along (libghostty trims it only from scheme links), so
    /// trailing punctuation is dropped when the path with it names nothing.
    static func url(for link: String, relativeTo directory: URL) -> URL? {
        if let url = schemeURL(link) {
            if let web = webURL(for: link) { return web }
            return url.scheme?.lowercased() == "file" ? existing(url.path) : nil
        }
        var path = (link as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = directory.appendingPathComponent(path).path }
        let trimmed = String(path.reversed().drop(while: { ".;!?".contains($0) }).reversed())
        // A loop, not `.lazy.compactMap(_:).first`: that reads the disk twice, and a file gone in between crashes.
        for candidate in [path, trimmed] {
            if let url = existing(candidate) ?? existing(withoutPosition(candidate)) { return url }
        }
        return nil
    }

    /// The web page `link` names, or nil for anything else.
    ///
    /// All a server's terminal opens: its paths name files on the server, and one that happens to
    /// exist on this Mac too must not open the Mac's file.
    static func webURL(for link: String) -> URL? {
        guard let url = schemeURL(link), let scheme = url.scheme?.lowercased() else { return nil }
        return ["http", "https"].contains(scheme) ? url : nil
    }

    /// Whether opening `url` would run code rather than show a document: an app or other bundle, an
    /// executable, a script Terminal runs, an installer, or a location file that can point at any of them.
    ///
    /// Any program can print a link, and OSC 8 hides its target behind other words: such a file is
    /// shown in Finder instead of opened.
    static func runsWhenOpened(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let target = url.resolvingSymlinksInPath()
        if launchingExtensions.contains(target.pathExtension.lowercased()) { return true }
        let values = try? target.resourceValues(forKeys: [.isDirectoryKey, .contentTypeKey])
        if let type = values?.contentType, launchingTypes.contains(where: type.conforms(to:)) { return true }
        let isFolder = values?.isDirectory ?? false
        return !isFolder && FileManager.default.isExecutableFile(atPath: target.path)
    }

    private static let launchingTypes: [UTType] = [.application, .bundle, .executable]

    // LaunchServices runs these on open, yet their types are not executables.
    private static let launchingExtensions: Set<String> = [
        "command", "tool", "terminal", "pkg", "mpkg",
        "fileloc", "webloc", "inetloc", "afploc", "ftploc", "telnetloc",
    ]

    // Only `scheme://` makes a URL: `file.swift:12` would otherwise parse as scheme `file.swift`.
    private static func schemeURL(_ link: String) -> URL? {
        link.contains("://") ? URL(string: link) : nil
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
