import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The workspace run log of the host's projects, in `workspace-runs.json` of its data folder (0600: the output may
/// hold keys), never in a repository; without a folder, only while the host runs.
///
/// The file is a cache: one that cannot be read starts empty and is replaced by the next change, and entries whose
/// folder is gone are dropped when it is read. Each change that changes something writes the file whole.
actor WorkspaceRunFile {
    static let fileName = "workspace-runs.json"

    private let file: URL?
    private let log: any HostLog
    private var runs: WorkspaceRuns?

    /// Keeps the log in `folder`, `nil` for memory only.
    init(folder: URL?, log: any HostLog) {
        file = folder?.appending(path: Self.fileName)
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
        guard let file else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try StoredFile.write(try encoder.encode(new), to: file)
        } catch {
            log.error("Workspace runs not saved", detail: FileFailure.text(of: error))
        }
    }

    private func read(_ file: URL) -> WorkspaceRuns {
        let data: Data?
        do {
            data = try StoredFile.read(file)
        } catch {
            log.error("Workspace runs not read", detail: error.reason)
            return WorkspaceRuns()
        }
        guard let data else { return WorkspaceRuns() }
        guard var runs = try? JSONDecoder().decode(WorkspaceRuns.self, from: data), runs.version == 1 else {
            log.error("Workspace runs file is not readable; starting empty")
            return WorkspaceRuns()
        }
        let exists = { (path: String) in FileManager.default.fileExists(atPath: path) }
        runs.workspaces = runs.workspaces.filter { exists($0.key) }
        runs.removed = runs.removed.filter { exists($0.key) }
        return runs
    }
}
