import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// A repository's `info/exclude` on the host's disk: the lines Drakkar adds and removes there, one edit at a time.
enum InfoExclude {
    /// The line that keeps `.drakkar/workspace/` out of git.
    static let drakkarLine = "/.drakkar/workspace/"
    /// The line that keeps the `.drakkar.kept*` folders a teardown moves aside out of git.
    static let setAsideLine = "/\(DrakkarFolder.keptName)*/"

    /// Lets one edit read, compare and write at a time, in the order they asked.
    ///
    /// `info/exclude` is shared by every worktree of a repository, and Drakkar edits it from several places (the
    /// `.drakkar/workspace/` line, the agents' worktrees, set-aside scripts): two edits that read the same text would
    /// otherwise both pass the compare, and the later write would drop the earlier line.
    private static let gate = TurnGate()

    /// Reads what the file says of `.drakkar/workspace/`; a file that is missing or does not read says nothing.
    static func drakkarFolder(in file: URL) -> ExcludedDrakkarFolder {
        let lines = ((try? read(file)) ?? nil).map(Self.lines(of:)) ?? []
        return ExcludedDrakkarFolder(
            isExcluded: lines.contains(where: WorkspaceConfig.namesDrakkarFolder),
            byOwnLine: lines.contains { WorkspaceConfig.namesDrakkarFolder($0) && $0 != drakkarLine }
        )
    }

    /// Makes the edit.
    ///
    /// - Throws: `WorkspaceFilesError.readFailed` when the file exists but cannot be read as UTF-8 text,
    ///   `writeFailed` when it cannot be written or changed meanwhile.
    static func apply(_ edit: ExcludeEdit, to file: URL) async throws(WorkspaceFilesError) {
        switch edit {
        case .drakkarFolder(let excluded):
            try await change(file, line: drakkarLine, present: excluded, isLine: WorkspaceConfig.namesDrakkarFolder)
        case .removeDrakkarLine:
            try await change(file, line: drakkarLine, present: false) { $0 == drakkarLine }
        case .folder(let folder):
            let bare = folder.trimming(slashes)
            let equivalents: Set = [bare, "/" + bare, bare + "/", "/" + bare + "/"]
            // A pattern's trailing spaces don't count for git; leading ones and tabs do.
            try await change(file, line: "/" + bare + "/", present: true) { equivalents.contains(withoutSpaces($0)) }
        case .path(let path):
            guard !path.contains(where: \.isNewline) else {
                throw .writeFailed(
                    path: file.path(percentEncoded: false),
                    reason: "a name with a line break cannot be written there"
                )
            }
            let line = line(for: path)
            try await change(file, line: line, present: true) { withoutTrailingSpaces($0) == line }
        case .setAsideScripts:
            try await change(file, line: setAsideLine, present: true) { withoutSpaces($0) == setAsideLine }
        }
    }

    private static let slashes = ScalarSet(charactersIn: "/")

    /// The line that names exactly the file or folder at `path` of the root: `/` in front, and the characters git
    /// would read as a pattern (`\`, `*`, `?`, `[`), a leading `#` or `!` and trailing spaces escaped with `\`.
    static func line(for path: String) -> String {
        var line = ""
        for character in path.trimming(slashes) {
            if "\\*?[".contains(character) || (line.isEmpty && "#!".contains(character)) { line.append("\\") }
            line.append(character)
        }
        let trailing = line.reversed().prefix { $0 == " " }.count
        if trailing > 0 { line = String(line.dropLast(trailing)) + String(repeating: "\\ ", count: trailing) }
        return "/" + line
    }

    /// `line` without its trailing spaces, escaped ones too.
    private static func withoutSpaces(_ line: String) -> String {
        var pattern = Substring(line)
        while pattern.last == " " { pattern.removeLast() }
        return String(pattern)
    }

    /// `line` without the trailing spaces git drops from a pattern: those after the last character that is not a
    /// space, a character escaped with `\` included.
    private static func withoutTrailingSpaces(_ line: String) -> String {
        var firstTrailingSpace: String.Index?
        var index = line.startIndex
        while index < line.endIndex {
            if line[index] == " " {
                firstTrailingSpace = firstTrailingSpace ?? index
            } else {
                firstTrailingSpace = nil
                if line[index] == "\\" {
                    index = line.index(after: index)
                    guard index < line.endIndex else { return line }
                }
            }
            index = line.index(after: index)
        }
        return firstTrailingSpace.map { String(line[..<$0]) } ?? line
    }

    private static func change(
        _ file: URL,
        line: String,
        present: Bool,
        isLine: @escaping @Sendable (String) -> Bool
    ) async throws(WorkspaceFilesError) {
        try await gate.run { () throws(WorkspaceFilesError) in
            try changeNow(file, line: line, present: present, isLine: isLine)
        }
    }

    private static func changeNow(
        _ file: URL,
        line: String,
        present: Bool,
        isLine: (String) -> Bool
    ) throws(WorkspaceFilesError) {
        let target = URL(filePath: DiskFiles.realPath(file.path(percentEncoded: false)), directoryHint: .notDirectory)
        let path = target.path(percentEncoded: false)
        let original = try read(target)
        var lines = original.map(Self.lines(of:)) ?? []
        guard lines.contains(where: isLine) != present else { return }
        if present {
            lines.append(line)
        } else {
            lines.removeAll(where: isLine)
        }
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        // Only `info` may be missing. A git directory that is gone went with its repository, deleted since git named
        // the file: making it again would bring the repository back as a folder with a `.git` in it.
        let info = target.deletingLastPathComponent().path(percentEncoded: false)
        var status = stat()
        if stat(info, &status) != 0, mkdir(info, 0o755) != 0 {
            throw .writeFailed(path: path, reason: FileFailure.text(errno: errno))
        }
        let mode = stat(path, &status) == 0 ? status.st_mode & 0o7777 : nil
        // Compare and replace: an edit made since the read wins over this one.
        guard try read(target) == original else {
            throw .writeFailed(path: path, reason: "it changed while Drakkar was writing it")
        }
        do {
            try Data(text.utf8).write(to: target, options: .atomic)
        } catch {
            throw .writeFailed(path: path, reason: FileFailure.text(of: error))
        }
        if let mode, chmod(path, mode) != 0 {
            throw .writeFailed(path: path, reason: FileFailure.text(errno: errno))
        }
    }

    /// Reads a text file; `nil` when it does not exist.
    ///
    /// - Throws: `WorkspaceFilesError.readFailed` when it exists but cannot be read, or is not UTF-8.
    private static func read(_ file: URL) throws(WorkspaceFilesError) -> String? {
        let path = file.path(percentEncoded: false)
        let data: Data?
        do {
            data = try StoredFile.read(file)
        } catch {
            throw .readFailed(path: path, reason: error.reason)
        }
        guard let data else { return nil }
        guard let text = String(validating: data, as: UTF8.self) else {
            throw .readFailed(path: path, reason: "it is not UTF-8 text")
        }
        return text
    }

    private static func lines(of text: String) -> [String] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }
}
