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

/// A repository's `info/exclude` on the host's disk: the lines Drakkar adds and removes there, and in a `.gitignore`,
/// one edit at a time.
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
            let line = IgnoreLine.exact(folder, isFolder: true)
            let entry = IgnoreLine.entry(of: line)
            try await change(file, line: line, present: true) { IgnoreLine.entry(of: $0) == entry }
        case .path(let path):
            guard !path.contains(where: \.isNewline) else {
                throw .writeFailed(
                    path: file.path(percentEncoded: false),
                    reason: "a name with a line break cannot be written there"
                )
            }
            // A folder git lists ends with `/`, as the lines of the Files tree's Add to .git/info/exclude do.
            let line = IgnoreLine.exact(path, isFolder: path.hasSuffix("/"))
            let entry = IgnoreLine.entry(of: line)
            try await change(file, line: line, present: true) { IgnoreLine.entry(of: $0) == entry }
        case .setAsideScripts:
            try await change(file, line: setAsideLine, present: true) { withoutSpaces($0) == setAsideLine }
        }
    }

    /// `line` without its trailing spaces, escaped ones too.
    private static func withoutSpaces(_ line: String) -> String {
        var pattern = Substring(line)
        while pattern.last == " " { pattern.removeLast() }
        return String(pattern)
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
        let original = try read(target)
        var lines = original.map(Self.lines(of:)) ?? []
        guard lines.contains(where: isLine) != present else { return }
        if present {
            lines.append(line)
        } else {
            lines.removeAll(where: isLine)
        }
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        try replace(target, read: original, with: text, makingFolder: true)
    }

    /// An ignore file the Files tree adds a line to, with the folder it must stay in.
    enum IgnoreTarget {
        /// `.gitignore` at the root of `repository`: written only as a file of its own there, never through a link,
        /// which a committed `.gitignore` could aim anywhere.
        case gitignore(repository: URL)
        /// `info/exclude` of the git directory `commonDir`: written where it leads, but only inside that directory.
        case exclude(commonDir: URL)
    }

    /// Adds `line` at the end of an ignore file, keeping the rest as it is (``IgnoreLine/appending(_:to:)``); a file
    /// not there yet is made, a line naming the same entry is not written again.
    ///
    /// - Returns: False when a line naming the same entry was there, and nothing was written.
    /// - Throws: `WorkspaceFilesError.readFailed` when the file exists but cannot be read as UTF-8 text,
    ///   `writeFailed` when it leads out of its folder or cannot be written or changed meanwhile.
    @discardableResult
    static func append(_ line: String, to target: IgnoreTarget) async throws(WorkspaceFilesError) -> Bool {
        try await gate.run { () throws(WorkspaceFilesError) -> Bool in
            let file = try place(of: target)
            guard !line.contains(where: \.isNewline) else {
                throw .writeFailed(
                    path: file.path(percentEncoded: false),
                    reason: "a name with a line break cannot be written there"
                )
            }
            let original = try read(file)
            guard let text = IgnoreLine.appending(line, to: original ?? "") else { return false }
            if case .exclude = target {
                try replace(file, read: original, with: text, makingFolder: true)
            } else {
                try replace(file, read: original, with: text, makingFolder: false)
            }
            return true
        }
    }

    /// The file `target` is written to, checked to stay where it belongs.
    ///
    /// - Throws: `WorkspaceFilesError.writeFailed` when a `.gitignore` is a link, or `info/exclude` leads out of its
    ///   git directory.
    private static func place(of target: IgnoreTarget) throws(WorkspaceFilesError) -> URL {
        switch target {
        case .gitignore(let repository):
            let file = repository.appending(path: ".gitignore", directoryHint: .notDirectory)
            let path = file.path(percentEncoded: false)
            var status = stat()
            if lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFLNK {
                throw .writeFailed(path: path, reason: ".gitignore is a symbolic link")
            }
            // Its folder is the repository's root as git names it: no step of the repository's own content between.
            return file
        case .exclude(let commonDir):
            let file = commonDir.appending(path: "info/exclude", directoryHint: .notDirectory)
            let resolved = resolvedPath(file)
            let home = DiskFiles.realPath(commonDir.path(percentEncoded: false))
            guard resolved.hasPrefix(home.hasSuffix("/") ? home : home + "/") else {
                throw .writeFailed(
                    path: file.path(percentEncoded: false),
                    reason: "info/exclude leads out of the git folder"
                )
            }
            return URL(filePath: resolved, directoryHint: .notDirectory)
        }
    }

    /// The path `url` leads to with every link followed, for the part of it that exists; the rest as it is.
    private static func resolvedPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        var status = stat()
        guard lstat(path, &status) != 0, url.pathComponents.count > 1 else { return DiskFiles.realPath(path) }
        let parent = resolvedPath(url.deletingLastPathComponent())
        return (parent.hasSuffix("/") ? parent : parent + "/") + url.lastPathComponent
    }

    /// Writes `text` over `target` while it still holds `original`, as read before, keeping its mode.
    ///
    /// With `makingFolder`, a missing folder of the file is made: only `info` of a git directory may be missing.
    /// A git directory that is gone went with its repository, deleted since git named the file: making it again would
    /// bring the repository back as a folder with a `.git` in it. Without, a missing folder fails the write.
    private static func replace(_ target: URL, read original: String?, with text: String, makingFolder: Bool)
        throws(WorkspaceFilesError)
    {
        let path = target.path(percentEncoded: false)
        let folder = target.deletingLastPathComponent().path(percentEncoded: false)
        var status = stat()
        if stat(folder, &status) != 0, !makingFolder || mkdir(folder, 0o755) != 0 {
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
