import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A workspace of a project as the engine's workspace tools see it: a worktree the project lists, a workspace of
/// several repositories by its record, or the main checkout.
struct ToolWorkspace: Sendable {
    /// Its name in Drakkar's tools; `main` for the main checkout.
    var name: String
    var path: URL
    var isMain: Bool
    var branch: String?
    /// Its worktree's entry; `nil` for the main checkout of a folder without git and a workspace of several.
    var entry: ClassifiedWorktree?
    /// The record of a workspace of several repositories.
    var group: WorkspaceGroup?
    /// The block of ports of a workspace of several repositories, as its projects' markers keep it.
    var groupPorts: PortBlock?
    /// The workspace an agent's copy is shown under; `nil` for one of the main checkout and any other worktree.
    var copyParent: URL?

    var key: String { PathKey.normalized(path) }

    /// True for a workspace Drakkar made, of one repository or of several.
    var isWorkspace: Bool {
        group != nil || entry?.kind.isWorkspace == true
    }

    var createdBy: WorkspaceCreator {
        group?.createdBy ?? entry?.marker?.createdBy ?? .user
    }

    var task: String? { group?.task ?? entry?.marker?.task }

    /// The normalized path of the worktree it was made from, or an agent's copy is shown under; `nil` for one made
    /// from the main checkout.
    var parentKey: String? {
        if let group { return group.parent.map(PathKey.normalized) }
        guard isWorkspace else { return copyParent.map(PathKey.normalized) }
        return entry?.parent.map(PathKey.normalized)
    }

    /// Its block of ports: a workspace of several repositories has its whole block, as its folder's panes get it.
    var ports: PortBlock? {
        if group != nil { return groupPorts }
        guard let marker = entry?.marker else { return nil }
        return marker.groupPorts ?? marker.ports
    }
}

/// What the engine knows of the project of an agent that calls a workspace tool, read once for the call.
struct ToolProject: Sendable {
    /// The main checkout, the root of a folder of several repositories.
    var root: URL
    /// The project's name, as the client that placed the pane named it.
    var name: String
    var layout: WorktreeLayout?
    /// The worktrees the project lists; `nil` while the engine cannot read them.
    var listed: Inventory?
    var main: ToolWorkspace
    /// Its workspaces, the main checkout left out.
    var workspaces: [ToolWorkspace]
    /// The repositories of a folder of several, its own left out, in the folder's order.
    var nested: [URL]
    /// True when the root is a repository itself.
    var rootIsRepository: Bool

    /// The normalized path of the root.
    var key: String { PathKey.normalized(root) }

    /// The projects of a folder of several repositories, the root first when it is one; `nil` for one repository.
    var rootProjects: [WorkspaceToolInstructions.Project]? {
        guard !nested.isEmpty else { return nil }
        let own = rootIsRepository ? [WorkspaceToolInstructions.Project(name: root.lastPathComponent, path: root)] : []
        return own + nested.map { WorkspaceToolInstructions.Project(name: $0.lastPathComponent, path: $0) }
    }

    /// The worktrees the project lists that are no workspaces of it, such as agents' copies and external worktrees.
    var others: [ToolWorkspace]
    /// ``others`` keeps them external: nothing that removes worktrees may take them for an agent's.
    var shownAsCopies: [String: ClassifiedWorktree] = [:]
    var agentOfWorktree: [String: String] = [:]

    /// The place whose folder holds `folder`, the deepest one.
    ///
    /// A workspace, a worktree that is no workspace, or the main checkout for a folder inside the root that no worktree
    /// holds. A folder outside all of them is a place of its own, which is no workspace and acts on none.
    func workspace(holding folder: URL) -> ToolWorkspace {
        let key = PathKey.normalized(folder)
        let holding = (workspaces + others).filter { PathKey.isWithin(key, $0.key) }
        if let deepest = holding.max(by: { $0.key.count < $1.key.count }) { return deepest }
        if PathKey.isWithin(key, main.key) { return main }
        return ToolWorkspace(name: folder.lastPathComponent, path: folder, isMain: false)
    }

    /// True when `folder` is in a worktree the project lists, or in the main checkout outside the folders its layout
    /// makes workspaces in: there a worktree made a moment ago may not be listed yet.
    func lists(_ folder: URL) -> Bool {
        let workspace = workspace(holding: folder)
        guard workspace.isMain else { return workspace.entry != nil || workspace.group != nil }
        let key = PathKey.normalized(folder)
        guard key != main.key else { return true }
        guard layout != nil else { return false }
        return !isMadeIn(key)
    }

    /// True when one of `folders`, such as the window's rows, lies where the project's workspaces are made and the
    /// list holds no worktree there: one made a moment ago, before the watches told the list of it.
    func misses(_ folders: [URL]) -> Bool {
        folders.contains { isMadeIn(PathKey.normalized($0)) && !lists($0) }
    }

    /// True when the normalized `key` lies in a folder the project's layout makes workspaces in.
    private func isMadeIn(_ key: String) -> Bool {
        guard let layout else { return false }
        let made = [
            layout.workspacesFolder(project: root),
            root.appending(path: layout.inRepositoryFolder, directoryHint: .isDirectory),
        ]
        return made.contains { PathKey.isWithin(key, PathKey.normalized($0)) }
    }

    /// True while it lists a workspace git added and Drakkar has not yet written the marker of, which names its parent
    /// and task.
    var listsUnmarked: Bool {
        workspaces.contains { $0.entry?.kind == .workspace && $0.entry?.marker == nil }
    }

    /// The main checkout and the workspaces that go by `name` in the tools, ignoring case.
    func workspaces(named name: String) -> [ToolWorkspace] {
        ([main] + workspaces).filter { $0.name.lowercased() == name.lowercased() }
    }

    /// The workspace `workspace` merges into: its parent while listed, else the main checkout.
    func parent(of workspace: ToolWorkspace) -> ToolWorkspace {
        guard let key = workspace.parentKey else { return main }
        return workspaces.first { $0.key == key } ?? main
    }

    /// The workspaces made from `workspace`, the main checkout's being those made from no listed one.
    func children(of workspace: ToolWorkspace) -> [ToolWorkspace] {
        workspaces.filter { parent(of: $0).key == workspace.key }
    }

    /// Its workspaces as the rule of who may act on which reads them: a worktree that is no workspace, such as an
    /// agent's copy, merges into none.
    var places: WorkspaceToolAction.Places<ToolWorkspace> {
        WorkspaceToolAction.Places(
            project: name,
            find: workspaces(named:),
            named: { WorkspaceToolAction.Named(name: $0.name, branch: $0.branch, path: $0.path) },
            isMain: \.isMain,
            isSame: { $0.key == $1.key },
            parent: { $0.isWorkspace ? parent(of: $0) : nil }
        )
    }
}

extension ToolProject {
    /// What `engine` knows now of the project of the pane placed in `place`, its list read again first when asked to
    /// or when it may lag behind the disk: at `folder`, the caller's, at a row the window shows in `rows`, or for the
    /// workspace the call `names`.
    ///
    /// A worktree made a moment ago is in the folder before the watches tell the list of it, and in git's list before
    /// its marker: the list read in between holds it without its parent until the watches tell of the marker.
    static func read(
        of place: AgentWorkspace,
        holding folder: URL,
        rows: WorkspaceRowsFacts? = nil,
        names named: String? = nil,
        readAgain: Bool = false,
        on engine: isolated some ToolProjectEngine
    ) async -> ToolProject {
        let project = await read(of: place, on: engine)
        let shown = (rows?.rows ?? []).map { URL(filePath: $0.path, directoryHint: .isDirectory) }
        // A list that lags may hold one workspace of a name two share, or none: a name is found only in a fresh one.
        let namesWorkspace = named != nil
        guard readAgain || namesWorkspace || !project.lists(folder) || project.listsUnmarked || project.misses(shown)
        else { return project }
        await engine.lists.readAgain(project.root)
        return await read(of: place, on: engine)
    }

    /// What `engine` knows now of the project of the pane placed in `place`.
    static func read(
        of place: AgentWorkspace,
        listsUnlaidOut: Bool = false,
        on engine: isolated some ToolProjectEngine
    ) async -> ToolProject {
        let root = URL(filePath: place.project, directoryHint: .isDirectory)
        let rootKey = PathKey.normalized(root)
        let names = await engine.preferences.entry(for: root).workspaceNames
        var listed = await engine.lists.current(of: root)
        if listed == nil, listsUnlaidOut { listed = await engine.lists.marked(of: root) }
        var workspaces: [ToolWorkspace] = []
        var otherEntries: [ClassifiedWorktree] = []
        var main = ToolWorkspace(name: EditScopeFacts.mainToolName, path: root, isMain: true)
        for entry in listed?.entries ?? [] {
            if entry.kind == .main {
                main.branch = entry.worktree.branch
                main.entry = entry
            }
            // A project's worktree of a workspace of several repositories is listed by its record.
            guard entry.kind.isWorkspace else {
                if entry.kind != .main { otherEntries.append(entry) }
                continue
            }
            guard entry.marker?.groupID == nil else { continue }
            let key = PathKey.normalized(entry.worktree.path)
            let name = WorkspaceTitle.shown(
                renamed: names[key],
                branch: entry.kind == .workspace ? await workingBranch(of: entry, on: engine) : nil,
                folderName: entry.marker?.name ?? entry.worktree.path.lastPathComponent
            )
            workspaces.append(
                ToolWorkspace(
                    name: name,
                    path: entry.worktree.path,
                    isMain: false,
                    branch: entry.worktree.branch,
                    entry: entry
                )
            )
        }
        for group in await engine.groups.load() where PathKey.normalized(group.root) == rootKey {
            let name = WorkspaceTitle.shown(
                renamed: names[PathKey.normalized(group.folder)],
                branch: group.branch,
                folderName: group.name
            )
            workspaces.append(
                ToolWorkspace(
                    name: name,
                    path: group.folder,
                    isMain: false,
                    branch: group.branch,
                    group: group,
                    groupPorts: await ports(of: group, listed: listed, on: engine)
                )
            )
        }
        let workspaceKeys = Set(workspaces.map(\.key))
        let others = otherEntries.map { entry in
            var copyParent: URL?
            if case .agent = entry.kind {
                copyParent = listed?.copyParent(of: entry, root: root, workspaces: workspaceKeys)
            }
            return ToolWorkspace(
                name: entry.marker?.name ?? entry.worktree.path.lastPathComponent,
                path: entry.worktree.path,
                isMain: false,
                branch: entry.worktree.branch,
                entry: entry,
                copyParent: copyParent
            )
        }
        return ToolProject(
            root: root,
            name: place.projectName ?? root.lastPathComponent,
            layout: await engine.lists.layout(of: root) ?? engine.editScopes.folderLayout(of: root),
            listed: listed,
            main: main,
            workspaces: workspaces,
            nested: NestedRepositories.firstLevel(in: root).sorted { $0.lastPathComponent < $1.lastPathComponent },
            rootIsRepository: listed != nil || NestedRepositories.holdsRepository(root),
            others: others
        )
    }

    /// The branch the workspace of `entry` works on: the one checked out, or while a rebase stopped in it the one that
    /// rebase replays, which git has no longer checked out.
    private static func workingBranch(of entry: ClassifiedWorktree, on engine: isolated some ToolProjectEngine) async
        -> String?
    {
        if let branch = entry.worktree.branch { return branch }
        guard let stopped = try? await engine.deleter.git.operationInProgress(in: entry.worktree.path),
            stopped.isRebase
        else { return nil }
        return stopped.branch
    }

    /// The block of ports of the workspace of several repositories `group`, as the markers of its projects' worktrees
    /// keep it, the root's own first; `nil` until one has it.
    private static func ports(of group: WorkspaceGroup, listed: Inventory?, on engine: isolated some ToolProjectEngine)
        async
        -> PortBlock?
    {
        let inGroup = { (entry: ClassifiedWorktree) in
            entry.marker?.groupID == group.id ? entry.marker?.groupPorts : nil
        }
        if let own = listed?.entries.lazy.compactMap(inGroup).first { return own }
        for member in group.members {
            if let ports = await engine.lists.current(of: member.project)?.entries.lazy.compactMap(inGroup).first {
                return ports
            }
        }
        return nil
    }
}
