import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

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

/// Takes the Mac's instructions and settings of Claude Code into the agents' `CLAUDE_CONFIG_DIR` on a server.
///
/// It touches only what the client sent: a file of the instructions the server's Claude Code or user made stays,
/// as does a key of `settings.json` the Mac never carried. One sync at a time.
package actor ClaudeConfigSync {
    private let folders: ClaudeSetupFolders

    package init(folders: ClaudeSetupFolders) {
        self.folders = folders
    }

    /// The instructions the client sent before, path → SHA-256.
    package func instructions() -> [String: String] {
        instructionsList.read().content ?? [:]
    }

    var instructionsList: VersionedFile<[String: String]> {
        folders.stored(folders.instructionsList, versions: InstructionsListVersions.self)
    }

    var carriedSettings: VersionedFile<[String]> {
        folders.stored(folders.carriedSettings, versions: CarriedSettingsVersions.self)
    }

    private enum InstructionsListVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private enum CarriedSettingsVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// Makes the instructions the client's `files`.
    ///
    /// - Throws: `ClaudeSetupFailure.diskFailed` when the list of what was sent cannot be kept, or does not read and
    ///   is not broken; a file that could not be written is missing in the result, and sent again.
    package func syncInstructions(_ files: [ClaudeInstructionFile]) throws(ClaudeSetupFailure)
        -> ClaudeInstructionsSyncResult
    {
        let before = try Self.contentToChange(instructionsList) ?? [:]
        var after: [String: String] = [:]
        var result = ClaudeInstructionsSyncResult(written: 0, removed: 0, missing: [], refused: [])
        for file in files {
            guard ClaudeInstructions.holds(file.path) else {
                result.refused.append(file.path)
                continue
            }
            switch take(file, listed: before[file.path]) {
            case .kept: after[file.path] = file.sha256
            case .written:
                after[file.path] = file.sha256
                result.written += 1
            case .missing: result.missing.append(file.path)
            }
        }
        for path in before.keys where after[path] == nil && !result.missing.contains(path) {
            let target = folders.config.appending(path: path, directoryHint: .notDirectory)
            guard !Self.linksOut(path, in: folders.config) else { continue }
            do {
                try StoredFile.remove(target)
                result.removed += 1
            } catch {
                // Still the host's own: the next sync removes it again.
                after[path] = before[path]
                continue
            }
            Self.removeEmptyFolders(above: target, upTo: folders.config)
        }
        // A file missing now keeps its line: the client sends it again, and the host still knows it was its own.
        for path in result.missing where before[path] != nil { after[path] = before[path] }
        do throws(VersionedFileError) {
            try instructionsList.write(after)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        return result
    }

    /// What became of one file the client sent.
    private enum Taken { case kept, written, missing }

    /// Writes `file`, or keeps the host's copy when it came without content.
    ///
    /// - Parameters:
    ///   - file: The file, its path one of the instructions'.
    ///   - listed: The hash the host listed for its path the last time.
    /// - Returns: What became of it.
    private func take(_ file: ClaudeInstructionFile, listed: String?) -> Taken {
        let target = folders.config.appending(path: file.path, directoryHint: .notDirectory)
        guard let content = file.content else {
            // Without content: the host keeps its bytes only while they are the ones the client means.
            return listed == file.sha256 && Self.sha256(of: target) == file.sha256 ? .kept : .missing
        }
        guard SHA256Digest.hex(of: content) == file.sha256.lowercased(), !Self.linksOut(file.path, in: folders.config)
        else { return .missing }
        do {
            try StoredFile.write(content, to: target, mode: file.executable ? 0o700 : 0o600)
            return .written
        } catch {
            return .missing
        }
    }

    /// Takes what of the Mac's `settings.json` a server takes into the agents' own.
    ///
    /// - Parameter mac: The Mac's file, a JSON object.
    /// - Returns: What was taken and what was skipped.
    /// - Throws: `ClaudeSetupFailure.diskFailed` when the file cannot be written; `claudeFailed` when the agents'
    ///   file is not a JSON object, which is left as it is.
    package func syncSettings(_ mac: JSONValue) throws(ClaudeSetupFailure) -> ClaudeSettingsSyncResult {
        let carried = ClaudeSettingsTransfer.carried(from: mac.objectValue ?? [:])
        let server: [String: JSONValue]
        do {
            server = try settings()
        } catch {
            throw .claudeFailed("The settings.json of the agents does not read as JSON.")
        }
        let before = Set(try Self.contentToChange(carriedSettings) ?? [])
        let merged = ClaudeSettingsTransfer.merged(server, carrying: carried.settings, carriedBefore: before)
        do {
            try writeAgentsSettings(merged)
            try carriedSettings.write(Set(carried.settings.keys).sorted())
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        return ClaudeSettingsSyncResult(skipped: carried.skipped)
    }

    /// What `file` holds before a sync replaces it, a broken one set aside (``VersionedFile/contentToChange()``).
    private static func contentToChange<Content>(_ file: VersionedFile<Content>) throws(ClaudeSetupFailure)
        -> Content?
    {
        do throws(VersionedFileError) {
            return try file.contentToChange()
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
    }

    /// The agents' `settings.json`, empty when there is none.
    ///
    /// - Throws: When it is there and not a JSON object.
    package nonisolated func settings() throws -> [String: JSONValue] {
        guard let data = try StoredFile.read(folders.settings) else { return [:] }
        guard case .object(let object) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw StoredFile.Failure(reason: "not a JSON object")
        }
        return object
    }

    /// Replaces the agents' `settings.json`, Claude Code's own format, which is not versioned: indented, keys sorted.
    private func writeAgentsSettings(_ settings: [String: JSONValue]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(JSONValue.object(settings))
        try StoredFile.write(data, to: folders.settings)
    }

    private static func sha256(of file: URL) -> String? {
        guard let data = try? StoredFile.read(file) else { return nil }
        return SHA256Digest.hex(of: data)
    }

    /// Whether a folder on the way to `path` is a link: a write through it would land outside the folder.
    private static func linksOut(_ path: String, in root: URL) -> Bool {
        var folder = root
        for part in path.split(separator: "/").dropLast() {
            folder = folder.appending(path: String(part), directoryHint: .isDirectory)
            var status = stat()
            if lstat(folder.path(percentEncoded: false), &status) == 0, (status.st_mode & S_IFMT) == S_IFLNK {
                return true
            }
        }
        return false
    }

    /// Removes the folders above `file` left empty, up to `root`.
    private static func removeEmptyFolders(above file: URL, upTo root: URL) {
        var folder = file.deletingLastPathComponent()
        let top = root.path(percentEncoded: false)
        while folder.path(percentEncoded: false).count > top.count, rmdir(folder.path(percentEncoded: false)) == 0 {
            folder = folder.deletingLastPathComponent()
        }
    }
}
