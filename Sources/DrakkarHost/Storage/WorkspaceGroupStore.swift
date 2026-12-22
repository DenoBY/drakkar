import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a host keeps its workspaces of several repositories: ``WorkspaceGroupsFile``.
package protocol WorkspaceGroupsBacking: Sendable {
    /// The workspaces kept, in creation order; none when nothing could be read.
    func loadGroups() async -> [WorkspaceGroup]

    /// Replaces the workspaces kept with `groups`.
    func saveGroups(_ groups: [WorkspaceGroup]) async
}

/// A host's workspaces of several repositories in `workspace-groups.json` of its data folder, 0600, or in memory
/// without a folder.
///
/// This Mac's file was split off the app's `state.json` of v0.4.0, which it reads while it has none of its own.
package actor WorkspaceGroupsFile: WorkspaceGroupsBacking {
    static let fileName = "workspace-groups.json"

    struct Content: Codable, Sendable {
        var workspaceGroups: [WorkspaceGroup]

        private enum CodingKeys: String, CodingKey {
            case workspaceGroups
        }

        init(workspaceGroups: [WorkspaceGroup]) {
            self.workspaceGroups = workspaceGroups
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // A record this Drakkar cannot read costs only itself.
            workspaceGroups = try container.decodeEach(WorkspaceGroup.self, forKey: .workspaceGroups)
        }
    }

    private let folder: URL?
    private let appState: URL?
    private let log: DrakkarLog
    private var groups: [WorkspaceGroup] = []
    /// True once the file could not be read and must not be written over.
    private var keepsFile = false

    /// Keeps them in `folder`; `nil` keeps them only while the host runs.
    ///
    /// - Parameters:
    ///   - folder: The data folder.
    ///   - appState: This Mac's `state.json`, read while there is no file of its own; `nil` on a server.
    ///   - log: Where failures go.
    package init(folder: URL?, splitFrom appState: URL? = nil, log: DrakkarLog) {
        self.folder = folder
        self.appState = appState
        self.log = log
    }

    var file: VersionedFile<Content>? {
        folder.map { Self.file(in: $0, splitFrom: appState) }
    }

    static func file(in folder: URL, splitFrom appState: URL?) -> VersionedFile<Content> {
        VersionedFile(
            url: folder.appending(path: fileName, directoryHint: .notDirectory),
            versions: Versions.self,
            mode: 0o600,
            splitFrom: appState.map(Versions.split(from:))
        )
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }

        /// This Mac's `state.json` of version 4 held the records under the same key, beside the window's state; one
        /// without them, or with a value that is no list, has none.
        static func split(from appState: URL) -> DataFileSplit {
            DataFileSplit(appState, version: 4, readsAs: Self.v1.rawValue) { state in
                .object(["workspaceGroups": .array(state["workspaceGroups"]?.arrayValue ?? [])])
            }
        }
    }

    package func loadGroups() -> [WorkspaceGroup] {
        guard let file else { return groups }
        let found = file.read()
        switch found {
        case .missing:
            return []
        case .content(let content, _):
            return content.workspaceGroups
        case .unreadable(let reason):
            log.error("Workspace groups not read", detail: reason)
        case .newer(let version), .older(let version):
            // Reading a newer layout could drop what this version does not know, and the next write would erase it.
            log.error("Workspace groups are of version \(version), not \(file.version); left as they are")
        case .broken:
            log.error("Workspace groups file is broken; set aside")
            if file.setAside() == nil { keepsFile = true }
            return []
        }
        keepsFile = true
        return []
    }

    package func saveGroups(_ groups: [WorkspaceGroup]) {
        self.groups = groups
        guard let file, !keepsFile else { return }
        do throws(VersionedFileError) {
            let missingReadsAppState = file.splitFrom != nil
            guard !groups.isEmpty || missingReadsAppState else { return try file.remove() }
            try file.write(Content(workspaceGroups: groups))
        } catch {
            log.error("Workspace groups not written", error: error)
        }
    }
}

/// The workspaces of several repositories a host keeps, read once from its backing and changed record by record.
actor WorkspaceGroupStore {
    static let changeKind = WorkspaceCall.groupsChange(change: WorkspaceGroupsChange()).method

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
