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
    /// What each workspace the host's creations made is, by the key of its folder, until ``forgetCreation(_:)``.
    private let creations = Mutex<[String: Creation]>([:])
    /// Told each time a creation starts or ends making a workspace.
    private let changed: @Sendable () -> Void

    /// A workspace one of the host's creations makes: the agent that asked for it waits for it before its project's
    /// list has it.
    struct Creation: Sendable, Hashable {
        /// The project's main checkout.
        var project: URL
        var folder: URL
        var branch: String?
        var createdBy: WorkspaceCreator
        var requester = AgentRequester()
        /// True for a workspace of several repositories, whose folder `project` is: no project's list has it, the
        /// host's groups do once a client puts it there.
        var isGroup = false
        /// True once its creation ended, made or not: the project's list has it, or never will.
        var isOver = false
        /// When it started making the workspace.
        var startedAt = ContinuousClock.now
    }

    /// Reads what `lists`, `groups` and `preferences` keep of the projects; `changed` is told each time a creation
    /// starts or ends making a workspace.
    init(
        lists: WorkspaceLists,
        groups: WorkspaceGroupStore,
        preferences: PreferencesStore,
        changed: @escaping @Sendable () -> Void = {}
    ) {
        self.lists = lists
        self.groups = groups
        self.preferences = preferences
        self.changed = changed
    }

    /// Keeps where the workspaces of the folder `project`, which is no repository, live.
    func laidOut(folder project: URL, as layout: WorktreeLayout) {
        folderLayouts.withLock { $0[PathKey.normalized(project)] = layout }
    }

    /// Where the workspaces of the folder `project`, which is no repository, live; `nil` until a client laid it out.
    func folderLayout(of project: URL) -> WorktreeLayout? {
        folderLayouts.withLock { $0[PathKey.normalized(project)] }
    }

    var laidOutFolders: [URL] {
        folderLayouts.withLock { $0.keys.map { URL(filePath: $0, directoryHint: .isDirectory) } }
    }

    /// Notes that a creation made the workspace at `folder` and is still making it, until ``created(_:)``.
    ///
    /// - Parameters:
    ///   - folder: The workspace's folder.
    ///   - creation: What the workspace is; `nil` for a project of a workspace of several repositories.
    func creating(_ folder: URL, as creation: Creation? = nil) {
        creating.withLock { $0[folder, default: 0] += 1 }
        if let creation { creations.withLock { $0[PathKey.normalized(folder)] = creation } }
        changed()
    }

    /// Notes that the creation of the workspace at `folder` ended, made or not.
    func created(_ folder: URL) {
        let over = creating.withLock { creating in
            let left = (creating[folder] ?? 1) - 1
            creating[folder] = left > 0 ? left : nil
            return left <= 0
        }
        if over { creations.withLock { $0[PathKey.normalized(folder)]?.isOver = true } }
        changed()
    }

    /// The workspaces the host's creations made, by the keys of their folders: those under way, and those over that
    /// the reader did not forget yet.
    func creationsMade() -> [String: Creation] {
        creations.withLock { $0 }
    }

    /// Forgets the creation of the workspace whose folder has the key `folder`, once it is over and its project's list
    /// has the workspace or never will.
    func forgetCreation(_ folder: String) {
        creations.withLock { creations in
            if creations[folder]?.isOver == true { creations[folder] = nil }
        }
    }

    /// Whether a creation is still making the workspace at `folder`.
    func isCreating(_ folder: URL) -> Bool {
        let key = PathKey.normalized(folder)
        return creating.withLock { $0.keys.contains { PathKey.normalized($0) == key } }
    }

    /// The normalized paths of the workspaces creations are still making.
    func creatingKeys() -> Set<String> {
        Set(creating.withLock { $0.keys.map(PathKey.normalized) })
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
        guard PathKey.normalized(folder) != PathKey.normalized(project) else { return nil }
        return await facts(of: project).scope(ofFolder: folder)
    }

    /// What the host knows of `project` now.
    func facts(of project: URL) async -> EditScopeFacts {
        let listed = await lists.current(of: project)
        let laidOut = await lists.layout(of: project)
        let layout = laidOut ?? folderLayouts.withLock { $0[PathKey.normalized(project)] }
        var members: [EditScopeFacts.Member] = []
        let nested = NestedRepositories.firstLevel(in: project).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for path in nested {
            members.append(EditScopeFacts.Member(path: path, listed: await lists.current(of: path)))
        }
        let projectKey = PathKey.normalized(project)
        let groups = members.isEmpty ? [] : await groups.load().filter { PathKey.normalized($0.root) == projectKey }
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
