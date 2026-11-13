#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension GitParser {
    /// Parses `git diff -U<n> --no-color` printed with the default `a/` and `b/` path prefixes.
    ///
    /// Combined diffs of merge commits (`diff --cc`) are skipped. The returned changes are
    /// unstaged; the caller knows which side of the index it asked for.
    ///
    /// - Parameters:
    ///   - output: The text git printed.
    ///   - wordDiff: Whether to fill `changedRanges` of paired removed and added lines.
    /// - Returns: One diff per file in git's order.
    package static func unifiedDiff(_ output: String, wordDiff: Bool = true) -> [FileDiff] {
        var parser = UnifiedDiffParser(lines: fields(output, separator: UInt8(ascii: "\n")))
        var files = parser.parse()
        if wordDiff {
            for fileIndex in files.indices {
                for hunkIndex in files[fileIndex].hunks.indices {
                    WordDiff.apply(to: &files[fileIndex].hunks[hunkIndex])
                }
            }
        }
        return files
    }
}

private struct UnifiedDiffParser {
    let lines: [String]
    var index = 0

    mutating func parse() -> [FileDiff] {
        var files: [FileDiff] = []
        while index < lines.count {
            let line = lines[index]
            index += 1
            if line.hasPrefix("diff --git ") {
                files.append(parseFile(header: String(line.dropFirst("diff --git ".count))))
            }
        }
        return files
    }

    private mutating func parseFile(header: String) -> FileDiff {
        var fileHeader = FileHeader()
        var hunks: [Hunk] = []
        while index < lines.count, !lines[index].hasPrefix("diff ") {
            let line = lines[index]
            index += 1
            if line.hasPrefix("@@ ") {
                if let hunk = parseHunk(header: line) {
                    hunks.append(hunk)
                }
            } else if hunks.isEmpty {
                fileHeader.read(line)
            }
        }
        return FileDiff(
            change: fileHeader.change(hunks: hunks, headerPaths: Self.headerPaths(header)),
            hunks: hunks,
            isBinary: fileHeader.isBinary
        )
    }

    /// Reads a hunk body, trusting the line counts of its header over the line markers.
    private mutating func parseHunk(header: String) -> Hunk? {
        guard let range = Self.hunkRange(header) else { return nil }
        var hunk = Hunk(
            oldStart: range.oldStart,
            oldCount: range.oldCount,
            newStart: range.newStart,
            newCount: range.newCount,
            header: range.header,
            lines: []
        )
        var counter = HunkCounter(
            oldLeft: range.oldCount,
            newLeft: range.newCount,
            oldNumber: range.oldStart,
            newNumber: range.newStart
        )
        while index < lines.count, !counter.isDone {
            let line = lines[index]
            if line.hasPrefix("\\") {
                hunk.markLastWithoutLineBreak()
            } else {
                guard let diffLine = counter.next(marker: line.utf8.first, text: Self.lineText(line)) else { break }
                hunk.lines.append(diffLine)
            }
            index += 1
        }
        if index < lines.count, lines[index].hasPrefix("\\") {
            hunk.markLastWithoutLineBreak()
            index += 1
        }
        return hunk
    }

    /// Text of a hunk line without its marker and without the `\r` of CRLF files.
    private static func lineText(_ line: String) -> String {
        // Dropping a byte, not a `Character`: a combining mark at the start of the text
        // would merge with the marker into one character.
        var text = String(Substring(line.utf8.dropFirst()))
        if text.utf8.last == UInt8(ascii: "\r") {
            text = String(Substring(text.utf8.dropLast()))
        }
        return text
    }

    private struct HunkRange {
        var oldStart: Int
        var oldCount: Int
        var newStart: Int
        var newCount: Int
        var header: String
    }

    /// Parses `@@ -<start>[,<count>] +<start>[,<count>] @@ <header>`.
    private static func hunkRange(_ line: String) -> HunkRange? {
        let afterOpen = line.dropFirst(3)
        guard let close = afterOpen.firstRange(of: " @@") else { return nil }
        let ranges = afterOpen[..<close.lowerBound].split(separator: " ")
        guard ranges.count == 2, ranges[0].hasPrefix("-"), ranges[1].hasPrefix("+"),
            let old = startAndCount(ranges[0].dropFirst()),
            let new = startAndCount(ranges[1].dropFirst())
        else { return nil }
        var header = afterOpen[close.upperBound...]
        if header.hasPrefix(" ") {
            header = header.dropFirst()
        }
        return HunkRange(
            oldStart: old.start,
            oldCount: old.count,
            newStart: new.start,
            newCount: new.count,
            header: String(header)
        )
    }

    private static func startAndCount(_ text: Substring) -> (start: Int, count: Int)? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard let start = Int(parts[0]) else { return nil }
        guard parts.count == 2 else { return parts.count == 1 ? (start, 1) : nil }
        guard let count = Int(parts[1]) else { return nil }
        return (start, count)
    }

    static func stripPrefix(_ path: String) -> String {
        path.hasPrefix("a/") || path.hasPrefix("b/") ? String(path.dropFirst(2)) : path
    }

    /// Old and new paths from `diff --git a/<old> b/<new>`, for diffs without `---` and `+++` lines.
    private static func headerPaths(_ header: String) -> (old: String, new: String)? {
        if header.hasPrefix("\""), let end = closingQuote(header) {
            let first = header[...end]
            let second = header[header.index(after: end)...].drop { $0 == " " }
            return (
                stripPrefix(GitParser.unquotePath(String(first))), stripPrefix(GitParser.unquotePath(String(second)))
            )
        }
        if let quoted = header.firstRange(of: " \"b/") {
            let second = header[header.index(after: quoted.lowerBound)...]
            return (
                stripPrefix(String(header[..<quoted.lowerBound])), stripPrefix(GitParser.unquotePath(String(second)))
            )
        }
        // Unquoted names may contain " b/", so the split is only safe where both halves are equal.
        let utf8 = header.utf8
        if utf8.count % 2 == 1 {
            let middle = utf8.index(utf8.startIndex, offsetBy: utf8.count / 2)
            let old = utf8[..<middle]
            let new = utf8[utf8.index(after: middle)...]
            if utf8[middle] == UInt8(ascii: " "), old.dropFirst(2).elementsEqual(new.dropFirst(2)) {
                return (stripPrefix(String(Substring(old))), stripPrefix(String(Substring(new))))
            }
        }
        guard let split = header.firstRange(of: " b/") else { return nil }
        return (stripPrefix(String(header[..<split.lowerBound])), String(header[split.upperBound...]))
    }

    private static func closingQuote(_ text: String) -> String.Index? {
        var isEscaped = false
        for index in text.indices.dropFirst() {
            let character = text[index]
            if isEscaped {
                isEscaped = false
            } else if character == "\\" {
                isEscaped = true
            } else if character == "\"" {
                return index
            }
        }
        return nil
    }
}

extension String {
    /// Compares bytes so a combining mark after the prefix cannot hide it inside one `Character`.
    fileprivate func value(after prefix: String) -> String? {
        utf8.starts(with: prefix.utf8) ? String(Substring(utf8.dropFirst(prefix.utf8.count))) : nil
    }
}

extension Hunk {
    /// Marks the line before git's `\ No newline at end of file`: its side of the file ends there.
    fileprivate mutating func markLastWithoutLineBreak() {
        guard !lines.isEmpty else { return }
        lines[lines.count - 1].endsWithoutLineBreak = true
    }
}

/// Extended header lines of one file, between `diff --git` and its first hunk.
private struct FileHeader {
    var kind = FileChangeKind.modified
    var minusPath: String?
    var plusPath: String?
    var sourcePath: String?
    var targetPath: String?
    var isBinary = false

    mutating func read(_ line: String) {
        if line.hasPrefix("new file mode ") {
            kind = .added
        } else if line.hasPrefix("deleted file mode ") {
            kind = .deleted
        } else if let path = line.value(after: "rename from ") ?? line.value(after: "copy from ") {
            kind = line.hasPrefix("rename") ? .renamed : .copied
            sourcePath = GitParser.unquotePath(path)
        } else if let path = line.value(after: "rename to ") ?? line.value(after: "copy to ") {
            targetPath = GitParser.unquotePath(path)
        } else if let path = line.value(after: "--- ") {
            minusPath = Self.sidePath(path)
        } else if let path = line.value(after: "+++ ") {
            plusPath = Self.sidePath(path)
        } else if line.hasPrefix("Binary files ") || line == "GIT binary patch" {
            isBinary = true
        }
    }

    /// Picks paths from the most reliable source: `---`/`+++`, then rename lines, then `diff --git`.
    func change(hunks: [Hunk], headerPaths: (old: String, new: String)?) -> FileChange {
        let oldPath = minusPath ?? sourcePath ?? headerPaths?.old
        let path = plusPath ?? targetPath ?? headerPaths?.new ?? oldPath ?? ""
        let lines = hunks.flatMap(\.lines)
        return FileChange(
            path: kind == .deleted ? oldPath ?? path : path,
            oldPath: kind == .renamed || kind == .copied ? sourcePath ?? oldPath : nil,
            kind: kind,
            additions: isBinary ? nil : lines.count(where: { $0.kind == .added }),
            deletions: isBinary ? nil : lines.count(where: { $0.kind == .removed })
        )
    }

    /// Path of a `---` or `+++` line, `nil` for `/dev/null`.
    private static func sidePath(_ value: String) -> String? {
        var raw = value
        // Git ends the line with a tab when the unquoted name contains a space.
        if raw.hasSuffix("\t") {
            raw.removeLast()
        }
        let path = GitParser.unquotePath(raw)
        return path == "/dev/null" ? nil : UnifiedDiffParser.stripPrefix(path)
    }
}

/// Line numbers and remaining counts while reading a hunk body.
private struct HunkCounter {
    var oldLeft: Int
    var newLeft: Int
    var oldNumber: Int
    var newNumber: Int

    var isDone: Bool { oldLeft <= 0 && newLeft <= 0 }

    /// Returns the line for a body marker, `nil` when the marker is unknown or exceeds the counts.
    mutating func next(marker: UInt8?, text: String) -> DiffLine? {
        switch marker {
        case UInt8(ascii: " ") where oldLeft > 0 && newLeft > 0:
            let line = DiffLine(kind: .context, text: text, oldNumber: oldNumber, newNumber: newNumber)
            oldNumber += 1
            oldLeft -= 1
            newNumber += 1
            newLeft -= 1
            return line
        case UInt8(ascii: "-") where oldLeft > 0:
            let line = DiffLine(kind: .removed, text: text, oldNumber: oldNumber, newNumber: nil)
            oldNumber += 1
            oldLeft -= 1
            return line
        case UInt8(ascii: "+") where newLeft > 0:
            let line = DiffLine(kind: .added, text: text, oldNumber: nil, newNumber: newNumber)
            newNumber += 1
            newLeft -= 1
            return line
        default:
            return nil
        }
    }
}
