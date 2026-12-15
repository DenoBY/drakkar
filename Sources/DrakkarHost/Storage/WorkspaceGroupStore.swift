import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a host keeps its workspaces of several repositories: this Mac's in the app's `state.json` beside the app's
/// own state, through the app's one writer of that file; a server's in a file of its own.
package protocol WorkspaceGroupsBacking: Sendable {
    /// The workspaces kept, in creation order; none when nothing could be read.
    func loadGroups() async -> [WorkspaceGroup]

    /// Replaces the workspaces kept with `groups`.
    func saveGroups(_ groups: [WorkspaceGroup]) async
}

/// A server's workspaces of several repositories in `workspace-groups.json` of its data folder, as `state.json` keeps
/// this Mac's: the same records under `workspaceGroups`.
package actor WorkspaceGroupsFile: WorkspaceGroupsBacking {
    static let currentVersion = 1
    static let fileName = "workspace-groups.json"

    private struct Content: Codable {
        var version = WorkspaceGroupsFile.currentVersion
        var workspaceGroups: [WorkspaceGroup]

        private enum CodingKeys: String, CodingKey {
            case version, workspaceGroups
        }

        init(workspaceGroups: [WorkspaceGroup]) {
            self.workspaceGroups = workspaceGroups
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            // A record this Drakkar cannot read costs only itself.
            workspaceGroups = try container.decodeEach(WorkspaceGroup.self, forKey: .workspaceGroups)
        }
    }

    private let file: URL?
    private let log: DrakkarLog
    private var groups: [WorkspaceGroup] = []
    /// True once the file could not be read and must not be written over.
    private var keepsFile = false

    /// Keeps them in `folder`; `nil` keeps them only while the host runs.
    package init(folder: URL?, log: DrakkarLog) {
        file = folder?.appending(path: Self.fileName, directoryHint: .notDirectory)
        self.log = log
    }

    package func loadGroups() -> [WorkspaceGroup] {
        guard let file else { return groups }
        let data: Data
        do {
            guard let read = try StoredFile.read(file) else { return [] }
            data = read
        } catch {
            log.error("Workspace groups not read", detail: error.reason)
            keepsFile = true
            return []
        }
        guard let version = StoredFile.version(of: data) else { return setAside(file) }
        // Reading a newer layout could drop what this version does not know, and the next write would erase it.
        guard version <= Self.currentVersion else {
            log.error("Workspace groups come from a newer Drakkar (version \(version)); left as they are")
            keepsFile = true
            return []
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else { return setAside(file) }
        return content.workspaceGroups
    }

    private func setAside(_ file: URL) -> [WorkspaceGroup] {
        log.error("Workspace groups file is broken; set aside")
        if BrokenFile.setAside(file) == nil { keepsFile = true }
        return []
    }

    package func saveGroups(_ groups: [WorkspaceGroup]) {
        self.groups = groups
        guard let file, !keepsFile else { return }
        do throws(StoredFile.Failure) {
            guard !groups.isEmpty else { return try StoredFile.remove(file) }
            guard let data = try? StoredFile.encode(Content(workspaceGroups: groups)) else {
                return log.error("Workspace groups not written: they do not encode")
            }
            try StoredFile.write(data, to: file)
        } catch {
            log.error("Workspace groups not written", detail: error.reason)
        }
    }
}

/// The workspaces of several repositories a host keeps, read once from its backing and changed record by record.
actor WorkspaceGroupStore {
    private let backing: any WorkspaceGroupsBacking
    private var groups: [WorkspaceGroup]?
    private var lastSave: Task<Void, Never>?

    init(backing: any WorkspaceGroupsBacking) {
        self.backing = backing
    }

    /// The workspaces kept, in creation order.
    func load() async -> [WorkspaceGroup] {
        if let groups { return groups }
        let loaded = await backing.loadGroups()
        // Another call may have read them while this one waited.
        if let groups { return groups }
        groups = loaded
        return loaded
    }

    /// Keeps the records `change` puts, in place of those with their ids or after the rest, and drops those it
    /// removes; the backing has them once it returns.
    func apply(_ change: WorkspaceGroupsChange) async {
        let changed = change.applied(to: await load())
        guard changed != groups else { return }
        groups = changed
        // Saves land in the order of their changes: an older one landing last would undo the newer.
        let previous = lastSave
        let backing = backing
        let save = Task {
            await previous?.value
            await backing.saveGroups(changed)
        }
        lastSave = save
        await save.value
    }
}
