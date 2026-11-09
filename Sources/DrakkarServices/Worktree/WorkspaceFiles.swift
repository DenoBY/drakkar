import DrakkarModel
import Foundation

/// Why a Workspace settings file could not be written.
package enum WorkspaceFilesError: Error, Sendable, Hashable {
    /// `.drakkar/workspace/workspace.json` appeared meanwhile; it is never overwritten.
    case configExists
    /// `.drakkar/workspace/workspace.json` no longer holds the bytes the caller read; it is left as it is.
    case changedMeanwhile
    /// Writing a file failed.
    case writeFailed(path: String, reason: String)
    /// A file that exists could not be read as text; it is left as it was.
    case readFailed(path: String, reason: String)
}

/// The files the Workspace settings window reads and writes: `.drakkar/workspace/workspace.json`, the
/// `.drakkar/workspace/` line of `info/exclude`, and what the copy patterns match.
package enum WorkspaceFiles {
    /// The line of `info/exclude` that keeps `.drakkar/workspace/` out of git.
    static let excludeLine = "/.drakkar/workspace/"

    /// Reads whether `info/exclude` keeps `.drakkar/workspace/` out of git ("Kept local").
    ///
    /// - Parameter excludeFile: The repository's `info/exclude`, which may not exist.
    /// - Returns: True when the file has a `.drakkar/workspace/` line.
    @concurrent
    package static func isExcluded(excludeFile: URL) async -> Bool {
        ((try? read(excludeFile)) ?? nil).map(lines(of:))?.contains(where: isDrakkarLine) ?? false
    }

    /// Adds or removes the `.drakkar/workspace/` line of `info/exclude`, leaving every other line as it was.
    ///
    /// A symlinked file is written at its target, with the target's permissions. A file that exists
    /// but cannot be read as UTF-8 text, or that changes between the read and the write, is not touched.
    ///
    /// - Throws: `WorkspaceFilesError.readFailed` when the file exists but cannot be read,
    ///   `writeFailed` when it cannot be written or changed meanwhile.
    @concurrent
    package static func setExcluded(_ excluded: Bool, excludeFile: URL) async throws {
        try await edit(excludeFile, line: excludeLine, present: excluded, isLine: isDrakkarLine)
    }

    /// Reads whether `info/exclude` keeps `.drakkar/workspace/` out of git with a line of the user's own: any
    /// line naming it or the whole `.drakkar` but the exact one Drakkar writes.
    ///
    /// - Parameter excludeFile: The repository's `info/exclude`, which may not exist.
    /// - Returns: True when such a line is there.
    @concurrent
    package static func hasOwnDrakkarLine(excludeFile: URL) async -> Bool {
        ((try? read(excludeFile)) ?? nil).map(lines(of:))?.contains { isDrakkarLine($0) && $0 != excludeLine } ?? false
    }

    /// Removes the exact `/.drakkar/workspace/` line Drakkar writes; the user's own `.drakkar` lines stay.
    ///
    /// Same safety as ``setExcluded(_:excludeFile:)``.
    ///
    /// - Throws: `WorkspaceFilesError.readFailed` or `writeFailed`.
    @concurrent
    package static func removeDrakkarLine(excludeFile: URL) async throws {
        try await edit(excludeFile, line: excludeLine, present: false) { $0 == excludeLine }
    }

    /// Adds a line for each agent's own copy folder, such as `/.claude/worktrees/`, to `info/exclude` unless
    /// an equivalent one is there.
    ///
    /// `info/exclude` is shared by every worktree of the repository and never committed, so the
    /// project's `.gitignore` stays as it is. Same safety as ``setExcluded(_:excludeFile:)``.
    ///
    /// - Parameters:
    ///   - agents: The agents whose copy folders (``AgentRegistry/copyFolders``) are left out.
    ///   - excludeFile: The repository's `info/exclude`, which may not exist.
    /// - Throws: `WorkspaceFilesError.readFailed` or `writeFailed`.
    @concurrent
    package static func excludeAgentCopyFolders(of agents: AgentRegistry, excludeFile: URL) async throws {
        for folder in agents.copyFolders {
            try await excludeFolder(folder, excludeFile: excludeFile)
        }
    }

    /// Adds `/<folder>/` to `info/exclude` unless an equivalent line is there, so worktrees inside the
    /// repository stay out of the main checkout's status, Files and Open file.
    ///
    /// Same safety as ``setExcluded(_:excludeFile:)``.
    ///
    /// - Parameters:
    ///   - folder: A folder relative to the repository root, such as `.worktrees`.
    ///   - excludeFile: The repository's `info/exclude`, which may not exist.
    /// - Throws: `WorkspaceFilesError.readFailed` or `writeFailed`.
    @concurrent
    package static func excludeFolder(_ folder: String, excludeFile: URL) async throws {
        let bare = folder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let equivalents: Set = [bare, "/" + bare, bare + "/", "/" + bare + "/"]
        try await edit(excludeFile, line: "/" + bare + "/", present: true) { line in
            // A pattern's trailing spaces don't count for git; leading ones and tabs do.
            var pattern = Substring(line)
            while pattern.last == " " { pattern.removeLast() }
            return equivalents.contains(String(pattern))
        }
    }

    /// Adds `/<path>` to `info/exclude` unless that line is there: git then ignores the file or folder at
    /// `path` of the root in every worktree of the repository, and nothing is committed.
    ///
    /// No `/` at the end, so the line also hides a link of that name. The name is written as it is
    /// (``excludeLine(for:)``), so a file named `app/[slug]/x.local.ts` hides only itself. Same safety as
    /// ``setExcluded(_:excludeFile:)``.
    ///
    /// - Parameters:
    ///   - path: A path relative to the repository root, such as `CLAUDE.local.md`.
    ///   - excludeFile: The repository's `info/exclude`, which may not exist.
    /// - Throws: `WorkspaceFilesError.writeFailed` for a path with a line break, which no line can name;
    ///   `readFailed` or `writeFailed` as ``setExcluded(_:excludeFile:)``.
    @concurrent
    package static func excludePath(_ path: String, excludeFile: URL) async throws {
        guard !path.contains(where: \.isNewline) else {
            throw WorkspaceFilesError.writeFailed(
                path: excludeFile.path(percentEncoded: false),
                reason: "a name with a line break cannot be written there"
            )
        }
        let line = excludeLine(for: path)
        try await edit(excludeFile, line: line, present: true) { existing in
            withoutTrailingSpaces(existing) == line
        }
    }

    /// The line of `info/exclude` that names exactly the file or folder at `path` of the root: `/` in
    /// front, and the characters git would read as a pattern (`\`, `*`, `?`, `[`), a leading `#` or `!`
    /// and trailing spaces escaped with `\`.
    static func excludeLine(for path: String) -> String {
        let bare = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        var line = ""
        for character in bare {
            if "\\*?[".contains(character) || (line.isEmpty && "#!".contains(character)) { line.append("\\") }
            line.append(character)
        }
        let trailing = line.reversed().prefix { $0 == " " }.count
        if trailing > 0 { line = String(line.dropLast(trailing)) + String(repeating: "\\ ", count: trailing) }
        return "/" + line
    }

    /// `line` without the trailing spaces git drops from a pattern: those after the last character that
    /// is not a space, a character escaped with `\` included.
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

    /// The line of `info/exclude` that keeps the `.drakkar.kept*` folders a teardown moves aside out of git.
    static let setAsideExcludeLine = "/\(DrakkarFolder.keptName)*/"

    /// Adds ``setAsideExcludeLine`` to `info/exclude` unless it is there.
    ///
    /// Same safety as ``setExcluded(_:excludeFile:)``.
    ///
    /// - Throws: `WorkspaceFilesError.readFailed` or `writeFailed`.
    @concurrent
    static func excludeSetAsideScripts(excludeFile: URL) async throws {
        try await edit(excludeFile, line: setAsideExcludeLine, present: true) { line in
            var pattern = Substring(line)
            while pattern.last == " " { pattern.removeLast() }
            return pattern == setAsideExcludeLine
        }
    }

    /// Lets one change of `info/exclude` read, compare and write at a time, in the order they asked.
    ///
    /// `info/exclude` is shared by every worktree of a repository, and Drakkar edits it from several
    /// places (the `.drakkar/workspace/` line, the agents' worktrees, set-aside scripts): two edits that read the
    /// same text would otherwise both pass the compare, and the later write would drop the earlier line.
    private static let excludeGate = WorktreeAddGate()

    private static func edit(
        _ excludeFile: URL,
        line: String,
        present excluded: Bool,
        isLine: @escaping @Sendable (String) -> Bool
    ) async throws {
        try await excludeGate.run {
            try editNow(excludeFile, line: line, present: excluded, isLine: isLine)
        }
    }

    private static func editNow(
        _ excludeFile: URL,
        line: String,
        present excluded: Bool,
        isLine: (String) -> Bool
    ) throws {
        let target = excludeFile.resolvingSymlinksInPath()
        let original = try read(target)
        var lines = original.map(Self.lines(of:)) ?? []
        let had = lines.contains(where: isLine)
        guard had != excluded else { return }
        if excluded {
            lines.append(line)
        } else {
            lines.removeAll(where: isLine)
        }
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        let path = target.path(percentEncoded: false)
        let fileManager = FileManager.default
        do {
            // Only `info` may be missing. A git directory that is gone went with its repository, deleted since git
            // named the file: making it again would bring the repository back as a folder with a `.git` in it.
            let info = target.deletingLastPathComponent()
            if !fileManager.fileExists(atPath: info.path(percentEncoded: false)) {
                try fileManager.createDirectory(at: info, withIntermediateDirectories: false)
            }
            let permissions = try? fileManager.attributesOfItem(atPath: path)[.posixPermissions]
            // Compare and replace: an edit made since the read wins over this one.
            guard try read(target) == original else {
                throw WorkspaceFilesError.writeFailed(path: path, reason: "it changed while Drakkar was writing it")
            }
            try Data(text.utf8).write(to: target, options: .atomic)
            if let permissions {
                try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            }
        } catch let error as WorkspaceFilesError {
            throw error
        } catch {
            throw WorkspaceFilesError.writeFailed(path: path, reason: error.localizedDescription)
        }
    }

    /// Writes a new `.drakkar/workspace/workspace.json`; an existing file is left alone.
    ///
    /// - Throws: `WorkspaceFilesError.configExists` when the file is there, `writeFailed` otherwise.
    @concurrent
    package static func createConfig(_ config: WorkspaceConfig, in project: URL) async throws {
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let path = file.path(percentEncoded: false)
        try await configGate.run {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            do {
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                var data = try encoder.encode(config)
                data.append(Data("\n".utf8))
                // `withoutOverwriting` makes the check and the write one step: a file made meanwhile wins.
                try data.write(to: file, options: .withoutOverwriting)
            } catch CocoaError.fileWriteFileExists {
                throw WorkspaceFilesError.configExists
            } catch {
                throw WorkspaceFilesError.writeFailed(path: path, reason: error.localizedDescription)
            }
        }
    }

    /// Changes the setup, teardown, full setup and copy list, both modes, of `.drakkar/workspace/workspace.json`,
    /// keeping every other key.
    ///
    /// The file is replaced atomically, and only while it still holds the bytes the caller read: an edit
    /// made since wins. Drakkar's changes of the file run one at a time, so of two that read the same
    /// bytes only the first is written. With no file read, a missing file is created.
    ///
    /// - Parameters:
    ///   - setup: What to do with the `setup` key.
    ///   - teardown: What to do with the `teardown` key.
    ///   - fullSetup: What to do with the `fullSetup` key.
    ///   - copy: What to do with the `copy` key.
    ///   - sync: What to do with the `sync` key.
    ///   - removedPresets: What to do with the `removedPresets` key.
    ///   - project: The repository root.
    ///   - expected: The file's bytes as the caller read them, `nil` when there was no file.
    /// - Returns: The bytes written, what an Undo expects to find.
    /// - Throws: `WorkspaceFilesError.changedMeanwhile` when the file is not `expected`, `readFailed` when
    ///   it is not a JSON object, `writeFailed` when it cannot be read or written.
    @concurrent
    @discardableResult
    package static func replaceConfig(
        setup: WorkspaceConfigChange<String>,
        teardown: WorkspaceConfigChange<String>,
        fullSetup: WorkspaceConfigChange<String> = .unchanged,
        copy: WorkspaceConfigChange<[String]>,
        sync: WorkspaceConfigChange<[String]> = .unchanged,
        removedPresets: WorkspaceConfigChange<[String]> = .unchanged,
        in project: URL,
        expecting expected: Data?
    ) async throws -> Data {
        let file = project.appending(path: WorkspaceConfig.relativePath)
        // `make` always returns bytes here, so the file is written, never deleted.
        return try await replace(file, expecting: expected) { current in
            var object: [String: Any] = [:]
            if let current {
                guard let read = try? JSONSerialization.jsonObject(with: current) as? [String: Any] else {
                    throw WorkspaceFilesError.readFailed(
                        path: file.path(percentEncoded: false),
                        reason: "it is not a JSON object"
                    )
                }
                object = read
            }
            apply(setup, to: "setup", of: &object)
            apply(teardown, to: "teardown", of: &object)
            apply(fullSetup, to: "fullSetup", of: &object)
            apply(copy, to: "copy", of: &object)
            apply(sync, to: "sync", of: &object)
            apply(removedPresets, to: "removedPresets", of: &object)
            var written = try JSONSerialization.data(
                withJSONObject: object,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            written.append(Data("\n".utf8))
            return written
        } ?? Data()
    }

    /// Reads `.drakkar/workspace/workspace.json` as it is on disk, for a change that must find it unchanged.
    ///
    /// - Parameter project: The repository root.
    /// - Returns: The file's bytes, `nil` when there is no file.
    /// - Throws: `WorkspaceFilesError.readFailed` when the file is there but cannot be read.
    @concurrent
    package static func readConfig(in project: URL) async throws -> Data? {
        let target = project.appending(path: WorkspaceConfig.relativePath).resolvingSymlinksInPath()
        do {
            return try Data(contentsOf: target)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw WorkspaceFilesError.readFailed(
                path: target.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }

    /// Deletes `.drakkar/workspace/workspace.json` if it still holds the bytes the caller read; `.drakkar/workspace/`
    /// stays.
    ///
    /// - Parameters:
    ///   - project: The repository root.
    ///   - expected: The file's bytes as the caller read them.
    /// - Throws: `WorkspaceFilesError.changedMeanwhile` when the file is not `expected`, `writeFailed`
    ///   when it cannot be read or deleted.
    @concurrent
    package static func removeConfig(in project: URL, expecting expected: Data) async throws {
        try await replace(project.appending(path: WorkspaceConfig.relativePath), expecting: expected) { _ in nil }
    }

    /// Puts back `.drakkar/workspace/workspace.json` as it was before a change, for Undo.
    ///
    /// - Parameters:
    ///   - previous: The bytes to restore, `nil` to delete the file that was not there.
    ///   - project: The repository root.
    ///   - expected: The bytes the change left, `nil` when it deleted the file.
    /// - Throws: `WorkspaceFilesError.changedMeanwhile` when the file changed since, `writeFailed` when it
    ///   cannot be read or written.
    @concurrent
    package static func restoreConfig(_ previous: Data?, in project: URL, expecting expected: Data?) async throws {
        try await replace(project.appending(path: WorkspaceConfig.relativePath), expecting: expected) { _ in previous }
    }

    private static func apply<Value>(
        _ change: WorkspaceConfigChange<Value>,
        to key: String,
        of object: inout [String: Any]
    ) {
        switch change {
        case .unchanged: break
        case .set(let value): object[key] = value
        case .clear: object[key] = nil
        }
    }

    /// Lets one change of `.drakkar/workspace/workspace.json` read, compare and write at a time, in the order they
    /// asked (the same FIFO gate `git worktree add` uses).
    ///
    /// Two changes that read the same bytes would otherwise both pass the compare, and the later write
    /// would wipe out the earlier one. One gate serves every project: a change takes a moment.
    private static let configGate = WorktreeAddGate()

    /// Replaces a file with what `make` returns for its bytes, `nil` to delete it, while it holds `expected`.
    ///
    /// A symlinked file is written at its target, with the target's permissions; deleting takes the link.
    ///
    /// - Returns: What `make` returned: the bytes written, `nil` when the file was deleted.
    @discardableResult
    private static func replace(
        _ file: URL,
        expecting expected: Data?,
        with make: @Sendable (Data?) throws -> Data?
    ) async throws -> Data? {
        try await configGate.run {
            try replaceNow(file, expecting: expected, with: make)
        }
    }

    private static func replaceNow(
        _ file: URL,
        expecting expected: Data?,
        with make: (Data?) throws -> Data?
    ) throws -> Data? {
        let target = file.resolvingSymlinksInPath()
        let path = target.path(percentEncoded: false)
        let fileManager = FileManager.default
        do {
            let current: Data?
            do {
                current = try Data(contentsOf: target)
            } catch CocoaError.fileReadNoSuchFile {
                current = nil
            }
            guard current == expected else { throw WorkspaceFilesError.changedMeanwhile }
            guard let data = try make(current) else {
                if current != nil { try fileManager.removeItem(at: file) }
                return nil
            }
            try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let permissions = try? fileManager.attributesOfItem(atPath: path)[.posixPermissions]
            try data.write(to: target, options: .atomic)
            if let permissions {
                try fileManager.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            }
            return data
        } catch let error as WorkspaceFilesError {
            throw error
        } catch {
            throw WorkspaceFilesError.writeFailed(path: path, reason: error.localizedDescription)
        }
    }

    /// Looks up what each copy pattern finds in the main checkout, for the counts in the list.
    ///
    /// A glob is matched in its own folder only (`.env*` → the root's `.env` files); that is what the
    /// list shows, while the copy itself lets git match the patterns.
    @concurrent
    package static func preview(_ patterns: [String], in project: URL) async -> [String: CopyMatch] {
        var matches: [String: CopyMatch] = [:]
        for pattern in patterns {
            matches[pattern] = match(pattern, in: project)
        }
        return matches
    }

    private static func match(_ pattern: String, in project: URL) -> CopyMatch {
        let trimmed = pattern.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !pattern.hasPrefix("!"), !trimmed.isEmpty, !trimmed.contains("**") else { return .unknown }
        let fileManager = FileManager.default
        guard trimmed.contains(where: { "*?[".contains($0) }) else {
            var isFolder: ObjCBool = false
            let path = project.appending(path: trimmed).path(percentEncoded: false)
            guard fileManager.fileExists(atPath: path, isDirectory: &isFolder) else { return .notFound }
            return isFolder.boolValue ? .folder : .file
        }
        let parts = trimmed.split(separator: "/")
        guard let name = parts.last, !parts.dropLast().contains(where: { $0.contains(where: { "*?[".contains($0) }) })
        else { return .unknown }
        let folder = project.appending(path: parts.dropLast().joined(separator: "/"), directoryHint: .isDirectory)
        let entries = (try? fileManager.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let count = entries.count { fnmatch(String(name), $0, 0) == 0 }
        return count == 0 ? .notFound : .files(count)
    }

    /// Reads a text file; `nil` when it does not exist.
    ///
    /// - Throws: `WorkspaceFilesError.readFailed` when it exists but cannot be read, or is not UTF-8.
    private static func read(_ file: URL) throws -> String? {
        let path = file.path(percentEncoded: false)
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        } catch {
            throw WorkspaceFilesError.readFailed(path: path, reason: error.localizedDescription)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw WorkspaceFilesError.readFailed(path: path, reason: "it is not UTF-8 text")
        }
        return text
    }

    private static func lines(of text: String) -> [String] {
        var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    private static func isDrakkarLine(_ line: String) -> Bool {
        WorkspaceConfig.namesDrakkarFolder(line)
    }
}
