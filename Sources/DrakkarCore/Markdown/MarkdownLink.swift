import Foundation

/// Where a link or an image of a Markdown file points.
package enum MarkdownLinkTarget: Sendable, Hashable {
    /// A web or mail address, opened by the default browser or mail app.
    case external(URL)
    /// A heading of the same file: `#install`.
    case anchor(String)
    /// A file of the same copy, relative to its root, with an optional heading.
    case file(path: String, anchor: String?)
    /// A file of the copy at a line, written as a path from its root: `Sources/App.swift:42`; only with
    /// ``MarkdownLinkOptions/fileLines`` or ``MarkdownLinkOptions/answerFileLines``.
    case fileLine(FileReference)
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
    ///   - options: The links the render made besides those the text writes; the same as the render's.
    /// - Returns: The target; ``blocked`` when the link must not be followed.
    package static func resolve(
        _ href: String,
        from directory: String,
        options: MarkdownLinkOptions = []
    ) -> MarkdownLinkTarget {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .blocked }
        // Before the scheme: `README.md:12` reads as one.
        if !options.isDisjoint(with: [.fileLines, .answerFileLines]), let reference = FileReference(trimmed) {
            return .fileLine(reference)
        }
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
    static func fold(_ path: String) -> String? {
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

/// What a Markdown render links besides the links its text writes.
package struct MarkdownLinkOptions: OptionSet, Sendable, Hashable {
    package let rawValue: Int

    package init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Inline code that names a file of the copy from its root, at a line or not: `Sources/App.swift:42`.
    ///
    /// For text whose paths are not relative to a file, such as a backlog task; Files renders without it.
    package static let fileLines = MarkdownLinkOptions(rawValue: 1 << 0)
    /// Links only to files of ``MarkdownLocation/files``, by their exact path: a relative link to any other, or
    /// one not to be followed, is its text alone; so is every relative link while there is no list.
    ///
    /// For a file whose link can only open what its owner lists, such as a Settings editor's.
    package static let listedFilesOnly = MarkdownLinkOptions(rawValue: 1 << 1)
    /// An agent's answer about a copy: inline code as ``fileLines`` links it, and also a range `conn.py:46–49` at its
    /// first line, a path under ``MarkdownLocation/root`` as the one from the copy's root, and a bare `path:line` in
    /// the text.
    ///
    /// A file the copy does not list (``MarkdownLocation/files``) is no link; a bare one is none while the list is
    /// unknown either. A link's address is the reference from the copy's root, which ``fileLines`` reads back.
    package static let answerFileLines = MarkdownLinkOptions(rawValue: 1 << 2)
}

/// A file of a copy named by its path from the copy's root, at a line when one is written:
/// `Sources/App.swift:42`, `README.md:3`, `docs/setup.md`.
package struct FileReference: Sendable, Hashable {
    /// Path from the copy's root, `.` and `..` folded out.
    package var path: String
    /// One-based line; `nil` for the file itself.
    package var line: Int?

    package init(path: String, line: Int? = nil) {
        self.path = path
        self.line = line
    }

    /// Characters a written path never has: they end it or mean something else in code.
    private static let excluded = CharacterSet(charactersIn: ":#?*<>|\"'`\\").union(.whitespacesAndNewlines)

    /// Reads a reference as written in code; `nil` when the text is not one.
    ///
    /// The path is relative, with no white space, scheme or query, and its file has an extension with a
    /// letter in it. Without a line it also needs a folder, so `value.count` or `Package.swift` alone is
    /// not taken for a file. It may not climb above the root.
    package init?(_ text: String) {
        var path = Substring(text)
        var line: Int?
        if let colon = path.lastIndex(of: ":") {
            guard let number = Self.lineNumber(path[path.index(after: colon)...]) else { return nil }
            line = number
            path = path[..<colon]
        }
        self.init(checking: path, line: line)
    }

    /// Reads a reference as an agent writes it in an answer about the copy at `root`; `nil` when the text is not one.
    ///
    /// Besides what ``init(_:)`` reads, a range of lines (`conn.py:46-49`, `conn.py:46–49`) stands for its first
    /// line, and a path under `root` for the one from the copy's root.
    ///
    /// - Parameters:
    ///   - text: The reference as written.
    ///   - root: The copy's absolute root; `nil` takes no absolute path.
    package init?(answer text: String, inCopyAt root: String?) {
        var path = Substring(text)
        if path.first == "/" {
            guard let root, root != "/" else { return nil }
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard path.hasPrefix(prefix) else { return nil }
            path = path.dropFirst(prefix.count)
        }
        var line: Int?
        if let colon = path.lastIndex(of: ":") {
            let lines = path[path.index(after: colon)...]
            let first = lines.prefix { $0 != "-" && $0 != "–" }
            guard let number = Self.lineNumber(first) else { return nil }
            if first.count < lines.count, Self.lineNumber(lines.dropFirst(first.count + 1)) == nil { return nil }
            line = number
            path = path[..<colon]
        }
        self.init(checking: path, line: line)
    }

    /// The reference as a link names it: the path from the copy's root, then the line: `Sources/App.swift:42`.
    package var written: String {
        line.map { "\(path):\($0)" } ?? path
    }

    /// A line number of a reference: digits only, from 1.
    private static func lineNumber(_ digits: Substring) -> Int? {
        guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber), let number = Int(digits),
            number > 0
        else { return nil }
        return number
    }

    /// Checks a relative path of a reference, the line taken off; `nil` when it is none.
    private init?(checking path: Substring, line: Int?) {
        guard let first = path.first, first != "/", first != "~",
            path.unicodeScalars.allSatisfy({ !Self.excluded.contains($0) }),
            line != nil || path.contains("/"),
            let name = path.split(separator: "/").last, Self.hasExtension(name),
            let folded = MarkdownLinkTarget.fold(String(path)), !folded.isEmpty
        else { return nil }
        self.init(path: folded, line: line)
    }

    /// True when the file name ends with an extension that has a letter: `App.swift`, `.env`, not `v1.2`.
    private static func hasExtension(_ name: Substring) -> Bool {
        guard let dot = name.lastIndex(of: "."), dot != name.index(before: name.endIndex) else { return false }
        return name[name.index(after: dot)...].contains { $0.isLetter }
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
