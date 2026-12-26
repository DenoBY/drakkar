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

/// Takes the Mac's instructions of an agent into the folder the server's agents of that kind have for their own.
///
/// It touches only what the client sent: a file the server's agent or user made stays. One sync at a time.
///
/// What the agent reads in the home itself goes among the files of the server's user: there it neither replaces nor
/// removes one that is not as it left it.
package actor AgentInstructionsSync {
    private let folders: AgentSetupFolders
    private let holds: @Sendable (String) -> Bool
    private let liesInHome: @Sendable (String) -> Bool

    package init(
        folders: AgentSetupFolders,
        holds: @escaping @Sendable (String) -> Bool,
        liesInHome: @escaping @Sendable (String) -> Bool = { _ in false }
    ) {
        self.folders = folders
        self.holds = holds
        self.liesInHome = liesInHome
    }

    private func root(of path: String) -> URL {
        liesInHome(path) ? URL(filePath: folders.home, directoryHint: .isDirectory) : folders.config
    }

    /// The instructions the client sent before, path → SHA-256.
    package func listed() -> [String: String] {
        instructionsList.read().content ?? [:]
    }

    var instructionsList: VersionedFile<[String: String]> {
        folders.stored(folders.instructionsList, versions: InstructionsListVersions.self)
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

    /// Makes the instructions the client's `files`.
    ///
    /// - Throws: `AgentSetupFailure.diskFailed` when the list of what was sent cannot be kept, or does not read and
    ///   is not broken; a file that could not be written is missing in the result, and sent again.
    package func sync(_ files: [AgentInstructionFile]) throws(AgentSetupFailure)
        -> AgentInstructionsSyncResult
    {
        let before = try instructionsList.forSync() ?? [:]
        var after: [String: String] = [:]
        var result = AgentInstructionsSyncResult(written: 0, removed: 0, missing: [], refused: [])
        for file in files {
            guard holds(file.path) else {
                result.refused.append(file.path)
                continue
            }
            switch take(file, listed: before[file.path]) {
            case .kept: after[file.path] = file.sha256
            case .written:
                after[file.path] = file.sha256
                result.written += 1
            case .missing: result.missing.append(file.path)
            case .refused: result.refused.append(file.path)
            }
        }
        let gone = before.filter { after[$0.key] == nil && !result.missing.contains($0.key) }.map { path, listed in
            (path, listed, drop(path, listed: listed))
        }
        result.removed = gone.count { $0.2 == .removed }
        // Still the host's own: the next sync removes it again.
        for (path, listed, _) in gone.filter({ $0.2 == .failed }) { after[path] = listed }
        // A file missing now keeps its line: the client sends it again, and the host still knows it was its own.
        for path in result.missing where before[path] != nil { after[path] = before[path] }
        do throws(VersionedFileError) {
            try instructionsList.write(after)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        return result
    }

    private enum Dropped { case removed, left, failed }

    private func drop(_ path: String, listed: String) -> Dropped {
        let root = root(of: path)
        let target = root.appending(path: path, directoryHint: .notDirectory)
        guard !Self.linksOut(path, in: root), !isUsers(path, at: target, listed: listed) else { return .left }
        do {
            try StoredFile.remove(target)
        } catch {
            return .failed
        }
        Self.removeEmptyFolders(above: target, upTo: root)
        return .removed
    }

    /// What became of one file the client sent.
    private enum Taken { case kept, written, missing, refused }

    /// Writes `file`, or keeps the host's copy when it came without content.
    ///
    /// - Parameters:
    ///   - file: The file, its path one of the instructions'.
    ///   - listed: The hash the host listed for its path the last time.
    /// - Returns: What became of it.
    private func take(_ file: AgentInstructionFile, listed: String?) -> Taken {
        let root = root(of: file.path)
        let target = root.appending(path: file.path, directoryHint: .notDirectory)
        guard let content = file.content else {
            // Without content: the host keeps its bytes only while they are the ones the client means.
            return listed == file.sha256 && Self.sha256(of: target) == file.sha256 ? .kept : .missing
        }
        guard SHA256Digest.hex(of: content) == file.sha256.lowercased(), !Self.linksOut(file.path, in: root)
        else { return .missing }
        guard !isUsers(file.path, at: target, listed: listed) else { return .refused }
        do {
            try StoredFile.write(content, to: target, mode: file.executable ? 0o700 : 0o600)
            return .written
        } catch {
            return .missing
        }
    }

    private func isUsers(_ path: String, at target: URL, listed: String?) -> Bool {
        guard liesInHome(path),
            (try? FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))) != nil
        else { return false }
        let isAsLastSynced = listed != nil && Self.sha256(of: target) == listed
        return !isAsLastSynced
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

extension VersionedFile {
    /// What the file holds before a sync replaces it, a broken one set aside (``contentToChange()``).
    func forSync() throws(AgentSetupFailure) -> Content? {
        do throws(VersionedFileError) {
            return try contentToChange()
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
    }
}
