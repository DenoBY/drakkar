import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where each agent of the host's machine may edit files: the scope of its pane's place (``AgentPlaces``), worked out
/// from what the host knows of the project (``EditScopeFacts``).
///
/// The project's lists are the host's (``WorkspaceLists``), the repositories of a folder of several are read from the
/// disk, the workspaces of several repositories, the names the user gave workspaces and where a folder without git
/// keeps its workspaces come from the clients' calls.
final class EditScopes: Sendable {
    private let lists: WorkspaceLists
    private let groups: WorkspaceGroupStore
    private let preferences: PreferencesStore
    /// The layouts of folders that are no repository, by path: only a folder of several repositories has one.
    private let folderLayouts = Mutex<[String: WorktreeLayout]>([:])
    /// The folders of the workspaces the host's creations are making, how many creations each.
    private let creating = Mutex<[URL: Int]>([:])

    init(lists: WorkspaceLists, groups: WorkspaceGroupStore, preferences: PreferencesStore) {
        self.lists = lists
        self.groups = groups
        self.preferences = preferences
    }

    /// Keeps where the workspaces of the folder `project`, which is no repository, live.
    func laidOut(folder project: URL, as layout: WorktreeLayout) {
        folderLayouts.withLock { $0[EditScopeFacts.key(project)] = layout }
    }

    /// Notes that a creation made the workspace at `folder` and is still making it, until ``created(_:)``.
    func creating(_ folder: URL) {
        creating.withLock { $0[folder, default: 0] += 1 }
    }

    /// Notes that the creation of the workspace at `folder` ended, made or not.
    func created(_ folder: URL) {
        creating.withLock { creating in
            let left = (creating[folder] ?? 1) - 1
            creating[folder] = left > 0 ? left : nil
        }
    }

    /// Whether a creation is still making the workspace at `folder`.
    func isCreating(_ folder: URL) -> Bool {
        let key = EditScopeFacts.key(folder)
        return creating.withLock { $0.keys.contains { EditScopeFacts.key($0) == key } }
    }

    /// The names the user gave the workspaces of `project`, by path.
    func names(of project: URL) async -> [String: String] {
        await preferences.entry(for: project).workspaceNames
    }

    /// The groups of workspaces of several repositories the host keeps.
    func groups() async -> [WorkspaceGroup] {
        await groups.load()
    }

    /// The scope of an agent placed in `workspace`; `nil` for the main checkout's agent, which edits anywhere.
    func scope(of workspace: AgentWorkspace) async -> AgentEditScope? {
        let project = URL(filePath: workspace.project, directoryHint: .isDirectory)
        let folder = URL(filePath: workspace.folder, directoryHint: .isDirectory)
        // The main checkout's agent reads nothing.
        guard EditScopeFacts.key(folder) != EditScopeFacts.key(project) else { return nil }
        return await facts(of: project).scope(ofFolder: folder)
    }

    /// What the host knows of `project` now.
    func facts(of project: URL) async -> EditScopeFacts {
        let listed = await lists.current(of: project)
        let laidOut = await lists.layout(of: project)
        let layout = laidOut ?? folderLayouts.withLock { $0[EditScopeFacts.key(project)] }
        var members: [EditScopeFacts.Member] = []
        let nested = NestedRepositories.firstLevel(in: project).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for path in nested {
            members.append(EditScopeFacts.Member(path: path, listed: await lists.current(of: path)))
        }
        let projectKey = EditScopeFacts.key(project)
        let groups = members.isEmpty ? [] : await groups.load().filter { EditScopeFacts.key($0.root) == projectKey }
        return EditScopeFacts(
            project: project,
            layout: layout,
            listed: listed,
            members: members,
            groups: groups,
            names: await preferences.entry(for: project).workspaceNames,
            creating: creating.withLock { Array($0.keys) }
        )
    }
}
