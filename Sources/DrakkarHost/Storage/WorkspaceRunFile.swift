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
/// The file is a journal: losing it loses only past runs' output. A broken one is set aside and the log starts empty,
/// and entries whose folder is gone are dropped when it is read. One from a newer Drakkar, one that cannot be read, or
/// a broken one that could not be set aside, also starts empty but is not written over in this run. Each change that
/// changes something writes the file whole.
actor WorkspaceRunFile {
    static let fileName = "workspace-runs.json"

    /// The file's layout of ``WorkspaceRuns``, whose own `version` goes over the wire.
    struct Content: Codable, Sendable {
        var workspaces: [String: WorkspaceLastRuns]
        var removed: [String: RemovedWorkspaceRun]
    }

    private let url: URL?
    private let log: DrakkarLog
    private var runs: WorkspaceRuns?
    /// The file on disk is one this run must not replace: unreadable, of another version, or broken and not set aside.
    private var keepsFile = false

    /// Keeps the log in `folder`, `nil` for memory only.
    init(folder: URL?, log: DrakkarLog) {
        url = folder?.appending(path: Self.fileName, directoryHint: .notDirectory)
        self.log = log
    }

    var file: VersionedFile<Content>? {
        url.map {
            VersionedFile(
                url: $0,
                versions: Versions.self,
                mode: 0o600,
                coding: .readable.dates(.iso8601Milliseconds)
            )
        }
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1
        case v2

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1:
                file.datesToISO8601(
                    at: "workspaces.*.setup.started",
                    "workspaces.*.teardown.started",
                    "workspaces.*.fullSetup.started",
                    "removed.*.run.started"
                )
            case .v2: nil
            }
        }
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
            log.error("Workspace runs not saved", error: error)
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
            log.error("Workspace runs are of version \(version), not \(file.version); left as they are")
        case .broken:
            let setAside = file.setAside() != nil
            log.error("Workspace runs file is broken; starting empty", detail: setAside ? "set aside" : "left as it is")
            if !setAside { keepsFile = true }
        }
        if found.keepsFile { keepsFile = true }
        return WorkspaceRuns()
    }
}
