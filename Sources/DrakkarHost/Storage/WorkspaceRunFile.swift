import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspace run log of the host's projects, in `workspace-runs.json` of its data folder (0600: the output may
/// hold keys), never in a repository; without a folder, only while the host runs.
///
/// The file is a cache: a broken one starts empty and is replaced by the next change, and entries whose folder is gone
/// are dropped when it is read. One from a newer Drakkar, or one that cannot be read, also starts empty but is not
/// written over in this run. Each change that changes something writes the file whole.
actor WorkspaceRunFile {
    static let fileName = "workspace-runs.json"
    static let currentVersion = 1

    /// The file's layout of ``WorkspaceRuns``, whose own `version` goes over the wire.
    private struct Content: Codable, Sendable {
        var workspaces: [String: WorkspaceLastRuns]
        var removed: [String: RemovedWorkspaceRun]
    }

    private let file: VersionedFile<Content>?
    private let log: DrakkarLog
    private var runs: WorkspaceRuns?
    /// The file on disk is one this run must not replace: unreadable, or of another version.
    private var keepsFile = false

    /// Keeps the log in `folder`, `nil` for memory only.
    init(folder: URL?, log: DrakkarLog) {
        file = folder.map {
            VersionedFile(
                url: $0.appending(path: Self.fileName, directoryHint: .notDirectory),
                version: Self.currentVersion,
                mode: 0o600
            )
        }
        self.log = log
    }

    /// What the log holds; the file is read on the first call.
    func load() -> WorkspaceRuns {
        if let runs { return runs }
        let read = file.map(read) ?? WorkspaceRuns()
        runs = read
        return read
    }

    /// Makes the change and writes the file when it changed something.
    func change(_ change: WorkspaceRunChange) {
        let old = load()
        var new = old
        new.apply(change)
        guard new != old else { return }
        runs = new
        guard let file, !keepsFile else { return }
        do throws(VersionedFileError) {
            try file.write(Content(workspaces: new.workspaces, removed: new.removed))
        } catch {
            log.error("Workspace runs not saved", detail: error.sentence)
        }
    }

    private func read(_ file: VersionedFile<Content>) -> WorkspaceRuns {
        let found = file.read()
        switch found {
        case .missing:
            return WorkspaceRuns()
        case .content(let content, _):
            let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }
            var runs = WorkspaceRuns()
            runs.workspaces = content.workspaces.filter { exists($0.key) }
            runs.removed = content.removed.filter { exists($0.key) }
            return runs
        case .unreadable(let reason):
            log.error("Workspace runs not read", detail: reason)
        case .newer(let version), .older(let version):
            // Reading a newer layout could drop what this version does not know, and the next write would erase it.
            log.error("Workspace runs are of version \(version), not \(Self.currentVersion); left as they are")
        case .broken:
            log.error("Workspace runs file is not readable; starting empty")
        }
        if found.keepsFile { keepsFile = true }
        return WorkspaceRuns()
    }
}
