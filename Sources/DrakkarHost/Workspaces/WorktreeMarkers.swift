import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Drakkar's notes in the gitdirs of the host's worktrees, written one at a time: `drakkar.json`, a workspace's
/// marker, and `drakkar-folder.json`, what Drakkar last copied into its `.drakkar/workspace/`.
///
/// Its methods have no suspension point, so each runs whole: a change's read and write never interleave with
/// another write of the same file.
package actor WorktreeMarkers {
    /// What Drakkar last copied into a workspace's `.drakkar/workspace/`, in its gitdir: SHA-256 by path.
    static let copiedFolderFile = "drakkar-folder.json"

    private let log: DrakkarLog

    package init(log: DrakkarLog) {
        self.log = log
    }

    /// Writes a marker, replacing the old one in one step.
    ///
    /// - Throws: `WorktreeError.fileOperationFailed` when the file cannot be written.
    package func write(_ marker: DrakkarWorktreeMarker, to file: URL) throws(WorktreeError) {
        try Self.write(marker, to: file)
    }

    /// Reads, edits and writes a marker in one step; a marker the edit leaves as it was is not written.
    ///
    /// - Returns: The marker after the change; `nil` when there is none, it does not decode or a newer Drakkar wrote
    ///   it, which is left alone.
    /// - Throws: `WorktreeError.fileOperationFailed` when the file cannot be written.
    @discardableResult
    func update(at file: URL, _ transform: (inout DrakkarWorktreeMarker) -> Void) throws(WorktreeError)
        -> DrakkarWorktreeMarker?
    {
        guard var marker = Self.read(at: file, log: log), marker.version <= DrakkarWorktreeMarker.currentVersion else {
            return nil
        }
        let old = marker
        transform(&marker)
        guard marker != old else { return marker }
        marker.version = DrakkarWorktreeMarker.currentVersion
        try Self.write(marker, to: file)
        return marker
    }

    /// Notes what Drakkar copied into a workspace's `.drakkar/workspace/`, SHA-256 by path.
    ///
    /// - Throws: When the note cannot be written.
    func noteCopiedFolder(_ contents: [String: String], at file: URL) throws {
        try Self.copiedFolderNote(at: file).write(contents)
    }

    /// Returns the marker in `file`; `nil` when there is none or it does not decode.
    package static func read(at file: URL, log: DrakkarLog) -> DrakkarWorktreeMarker? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return nil }
        guard let marker = DrakkarWorktreeMarker.decode(data) else {
            // A corrupt marker only costs the workspace its kind; the list must still load.
            log.error("Ignoring an unreadable worktree marker")
            return nil
        }
        return marker
    }

    /// Returns the marker in a gitdir already located, such as one listed under the common dir.
    package static func read(gitdir: URL, log: DrakkarLog) -> DrakkarWorktreeMarker? {
        read(at: gitdir.appending(path: DrakkarWorktreeMarker.fileName), log: log)
    }

    /// Returns what Drakkar noted it copied into a workspace's `.drakkar/workspace/`; `nil` without a note that reads.
    static func copiedFolder(at file: URL, log: DrakkarLog) -> [String: String]? {
        let found = copiedFolderNote(at: file).read()
        switch found {
        case .missing, .content: break
        // A note that does not read is no proof the folder is Drakkar's: git decides.
        case .newer, .older, .unreadable, .broken: log.error("Ignoring an unreadable \(copiedFolderFile)")
        }
        return found.content
    }

    /// The note of what Drakkar copied, version 1 which it does not state, one line as `JSONEncoder` writes it.
    static func copiedFolderNote(at file: URL) -> VersionedFile<[String: String]> {
        VersionedFile(url: file, versions: CopiedFolderNoteVersions.self, stamp: .implied, mode: nil, coding: .compact)
    }

    private enum CopiedFolderNoteVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private static func write(_ marker: DrakkarWorktreeMarker, to file: URL) throws(WorktreeError) {
        do {
            try AtomicFile.write(marker.encoded(), to: file)
        } catch {
            throw .fileOperationFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }
}
