import DrakkarCore
import Foundation

/// Why a Workspace settings file could not be written.
package enum WorkspaceFilesError: Error, Sendable, Hashable {
    /// `.drakkar/workspace.json` appeared meanwhile; it is never overwritten.
    case configExists
    /// Writing a file failed.
    case writeFailed(path: String, reason: String)
}

/// The files the Workspace settings window reads and writes: `.drakkar/workspace.json`, the
/// `.drakkar/` line of `info/exclude`, and what the copy patterns match.
package enum WorkspaceFiles {
    /// The line of `info/exclude` that keeps `.drakkar/` out of git.
    static let excludeLine = "/.drakkar/"

    /// Reads whether `info/exclude` keeps `.drakkar/` out of git ("Kept local").
    ///
    /// - Parameter excludeFile: The repository's `info/exclude`, which may not exist.
    /// - Returns: True when the file has a `.drakkar/` line.
    @concurrent
    package static func isExcluded(excludeFile: URL) async -> Bool {
        lines(of: excludeFile).contains(where: isDrakkarLine)
    }

    /// Adds or removes the `.drakkar/` line of `info/exclude`, leaving every other line as it was.
    ///
    /// - Throws: `WorkspaceFilesError.writeFailed` when the file cannot be written.
    @concurrent
    package static func setExcluded(_ excluded: Bool, excludeFile: URL) async throws {
        var lines = lines(of: excludeFile)
        let had = lines.contains(where: isDrakkarLine)
        guard had != excluded else { return }
        if excluded {
            lines.append(excludeLine)
        } else {
            lines.removeAll(where: isDrakkarLine)
        }
        let text = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
        do {
            try FileManager.default.createDirectory(
                at: excludeFile.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: excludeFile, options: .atomic)
        } catch {
            throw WorkspaceFilesError.writeFailed(
                path: excludeFile.path(percentEncoded: false),
                reason: error.localizedDescription
            )
        }
    }

    /// Writes a new `.drakkar/workspace.json`; an existing file is left alone.
    ///
    /// - Throws: `WorkspaceFilesError.configExists` when the file is there, `writeFailed` otherwise.
    @concurrent
    package static func createConfig(_ config: WorkspaceConfig, in project: URL) async throws {
        let file = project.appending(path: WorkspaceConfig.relativePath)
        let path = file.path(percentEncoded: false)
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

    private static func lines(of file: URL) -> [String] {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return [] }
        var lines = data.lossyUTF8.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map(String.init)
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines
    }

    private static func isDrakkarLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return [excludeLine, ".drakkar/", "/.drakkar", ".drakkar"].contains(trimmed)
    }
}
