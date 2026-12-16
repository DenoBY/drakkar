import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a host knows of a project when it works out where an agent in it may edit (``scope(ofFolder:)``).
///
/// The workspaces are the project's lists as the host read them, without the ones its creations are still making: a
/// workspace in creation is nobody's yet, its own agent's scope is its folder alone and it is read-only to nobody.
struct EditScopeFacts: Sendable {
    /// One repository on the first level of a folder of several.
    struct Member: Sendable {
        var path: URL
        /// Its worktrees, `nil` when they cannot be read.
        var listed: Inventory?
    }

    /// The project's main checkout.
    var project: URL
    /// Where its workspaces and their subagents' copies live; `nil` for a project never laid out.
    var layout: WorktreeLayout?
    /// The project's own worktrees; `nil` for a folder that is no repository.
    var listed: Inventory?
    /// The repositories on its first level, by name: it is a folder of several when there is one.
    var members: [Member] = []
    /// Its workspaces of several repositories.
    var groups: [WorkspaceGroup] = []
    /// The names the user gave its workspaces, by path.
    var names: [String: String] = [:]
    /// The folders of the workspaces being created.
    var creating: [URL] = []

    /// One copy of a project: a workspace, an agent's copy or an external worktree.
    struct Copy {
        var path: URL
        var kind: WorktreeKind
        var branch: String?
        var folderName: String
        var groupID: UUID?
        /// The main checkout or workspace an agent's copy is shown under.
        var owner: URL?

        var isWorkspace: Bool { kind == .workspace || kind == .inRepositoryWorkspace }
    }

    /// The copies of the project itself and of one of its members.
    private struct Copies {
        var workspaces: [Copy] = []
        var agents: [Copy] = []
        var external: [Copy] = []

        var all: [Copy] { workspaces + agents + external }
    }

    /// Returns the folders the agent of a tab at `folder` may edit files in.
    ///
    /// An agent in a workspace, however the workspace was made and however the agent was started, edits only its
    /// workspace: its folder, the projects of a workspace of a folder of several, and its subagents' copies; the
    /// projects that workspace left out are read-only. A tab of a workspace that is gone keeps its folder, so its
    /// agent cannot fall back on the main checkout. An agent in a tab of an agent's copy edits that copy and what
    /// the agent of the workspace or main checkout it belongs to edits: the agent files there are links to it.
    ///
    /// - Returns: The scope; `nil` for the main checkout's agent, which edits anywhere.
    func scope(ofFolder folder: URL) -> AgentEditScope? {
        let mainKey = Self.key(project)
        let root = copies()
        let owner = root.agents.first { Self.key($0.path) == Self.key(folder) }?.owner
        let home = owner ?? folder
        guard owner != nil || Self.key(folder) != mainKey else { return nil }
        let homeKey = Self.key(home)
        let workspace = copy(at: home, in: root)
        var extra = agentsFolder(of: owner ?? folder, in: root).map { [$0] } ?? []
        extra += root.agents.filter { $0.owner.map(Self.key) == homeKey }.map(\.path)
            .filter { Self.key($0) != Self.key(folder) }
        let group = workspace.flatMap(group(of:))
        let groupMembers = group?.members.map(\.worktree) ?? []
        let folders = [folder] + (owner.map { [$0] } ?? []) + groupMembers
        let own = Set(folders.map(Self.key))
        // The projects' own workspaces too: each project of a folder of several has its own list.
        let listed = root.workspaces + members.flatMap { copies(of: $0.listed, project: $0.path).workspaces }
        let others = listed.map(\.path).filter { !own.contains(Self.key($0)) }
        let main = homeKey == mainKey ? [] : [project]
        let projects = members.map(\.path)
        let leftOut = group.map { group in projects.filter { group.member(of: $0) == nil } } ?? []
        // A root that is a repository has a worktree of its own in the workspace; any other is linked to.
        let sharedRoot = group.flatMap { group in
            group.member(of: group.root) == nil ? SharedRoot(root: group.root, projects: projects) : nil
        }
        return AgentEditScope(
            name: workspace.map { Self.toolName(of: $0, names: names) } ?? folder.lastPathComponent,
            folders: folders,
            extraFolders: extra,
            readOnly: main + leftOut + others,
            projectsLeftOut: leftOut,
            sharedRoot: sharedRoot
        )
    }

    /// True for a folder of several repositories.
    private var isMultiRepo: Bool { !members.isEmpty }

    /// The project's own copies: its worktrees, or the workspaces of several repositories of a root without git.
    private func copies() -> Copies {
        guard listed != nil || !isMultiRepo else {
            var copies = Copies()
            copies.workspaces = groups.map { group in
                Copy(
                    path: group.folder,
                    kind: .workspace,
                    branch: group.branch,
                    folderName: group.name,
                    groupID: group.id
                )
            }
            return copies
        }
        return copies(of: listed, project: project)
    }

    /// The copies a list of `project` holds, as its store lists them: without the main checkout and the workspaces
    /// being created.
    private func copies(of inventory: Inventory?, project: URL) -> Copies {
        guard let inventory else { return Copies() }
        let projectKey = Self.key(project)
        let entries = inventory.entries.filter { entry in
            // The checkout the project was opened from may itself be a linked worktree.
            // A single repository leaves out the worktrees a workspace of several repositories made in it.
            entry.kind != .main && Self.key(entry.worktree.path) != projectKey
                && (isMultiRepo || entry.marker?.groupID == nil)
        }
        var copies = Copies()
        for entry in entries where entry.kind == .workspace || entry.kind == .inRepositoryWorkspace {
            guard !isBeingCreated(entry.worktree.path) else { continue }
            copies.workspaces.append(Self.copy(of: entry))
        }
        let mainKeys = Set([projectKey] + (inventory.entries.first.map { [Self.key($0.worktree.path)] } ?? []))
        for entry in entries where entry.kind != .workspace && entry.kind != .inRepositoryWorkspace {
            var copy = Self.copy(of: entry)
            if case .agent = entry.kind {
                copy.owner = owner(of: entry, in: inventory, mainKeys: mainKeys, workspaces: copies.workspaces)
                copies.agents.append(copy)
            } else {
                copies.external.append(copy)
            }
        }
        return copies
    }

    static func copy(of entry: ClassifiedWorktree) -> Copy {
        Copy(
            path: entry.worktree.path,
            kind: entry.kind,
            branch: entry.worktree.branch,
            // A project of a workspace of several repositories lives in `<name>/<project>`: the marker keeps its name.
            folderName: entry.marker?.name ?? entry.worktree.path.lastPathComponent,
            groupID: entry.marker?.groupID
        )
    }

    /// The main checkout or workspace an agent's copy is shown under: the one its marker names, else the first of its
    /// parents that is one; the main checkout when none is.
    private func owner(
        of entry: ClassifiedWorktree,
        in inventory: Inventory,
        mainKeys: Set<String>,
        workspaces: [Copy]
    ) -> URL {
        func shown(_ key: String) -> URL? {
            if mainKeys.contains(key) { return project }
            return workspaces.first { Self.key($0.path) == key }?.path
        }
        if let root = entry.marker?.root, let owner = shown(Self.key(URL(filePath: root, directoryHint: .isDirectory)))
        {
            return owner
        }
        var parent = entry.parent
        // Bounded: the parents come from paths and markers, a loop must not hang.
        for _ in 0..<inventory.entries.count {
            guard let current = parent else { break }
            let key = Self.key(current)
            if let owner = shown(key) { return owner }
            parent = inventory.entries.first { Self.key($0.worktree.path) == key }?.parent
        }
        return project
    }

    /// True for a workspace at `path` one of the host's creations is still making.
    private func isBeingCreated(_ path: URL) -> Bool {
        let key = Self.key(path)
        return creating.contains { PathKey.isWithin(key, Self.key($0)) }
    }

    /// The main checkout, or the copy at `path`; in a folder of several repositories, the workspace one of whose
    /// projects' worktrees is there too. `nil` when the project has none there.
    private func copy(at path: URL, in copies: Copies) -> Copy? {
        let key = Self.key(path)
        if key == Self.key(project) {
            return Copy(path: project, kind: .main, folderName: project.lastPathComponent)
        }
        if let copy = copies.all.first(where: { Self.key($0.path) == key }) { return copy }
        guard
            let group = groups(isMultiRepo).first(where: { group in
                group.members.contains { Self.key($0.worktree) == key }
            })
        else { return nil }
        return copies.workspaces.first { Self.key($0.path) == Self.key(group.folder) }
    }

    /// The workspace of several repositories `copy` is, `nil` for any other copy.
    private func group(of copy: Copy) -> WorkspaceGroup? {
        groups(isMultiRepo).first { group in
            group.id == copy.groupID || Self.key(group.folder) == Self.key(copy.path)
        }
    }

    /// The workspaces of several repositories, for a folder of several only.
    private func groups(_ isMultiRepo: Bool) -> [WorkspaceGroup] {
        isMultiRepo ? groups : []
    }

    /// The folder the subagents' copies of the main checkout or the workspace at `path` go to; `nil` for any other
    /// folder, and while workspaces live inside the repository, where the hook leaves them in the agent's own place.
    private func agentsFolder(of path: URL, in copies: Copies) -> URL? {
        let name: String
        if Self.key(path) == Self.key(project) {
            name = WorktreeLocation.mainAgentsName
        } else if let workspace = copies.workspaces.first(where: { Self.key($0.path) == Self.key(path) }),
            workspace.isWorkspace
        {
            name = workspace.path.lastPathComponent
        } else {
            return nil
        }
        guard let layout, let root = layout.root else { return nil }
        return WorktreeLocation.agentsPath(root: root, key: layout.repoKey, workspace: name)
    }

    /// The name Drakkar's tools give `copy`: `main` for the main checkout; else the name the sidebar shows, the one
    /// the user gave it in `names` (by path), or the branch without its type such as `login-form`, or its folder's.
    static func toolName(of copy: Copy, names: [String: String]) -> String {
        if copy.kind == .main { return Self.mainToolName }
        if copy.isWorkspace, let name = names.first(where: { Self.key(URL(filePath: $0.key)) == Self.key(copy.path) }) {
            return name.value
        }
        if copy.kind == .workspace, let branch = copy.branch, let slash = branch.firstIndex(of: "/") {
            let title = branch[branch.index(after: slash)...]
            if !title.isEmpty { return String(title) }
        }
        return copy.folderName
    }

    /// The name `group`, a workspace of several repositories, goes by in Drakkar's tools, as one of a single
    /// repository: its name from `names`, keyed by path, else its branch without its type, else its folder's.
    static func toolName(of group: WorkspaceGroup, names: [String: String]) -> String {
        let copy = Copy(
            path: group.folder,
            kind: .workspace,
            branch: group.branch,
            folderName: group.folder.lastPathComponent,
            groupID: group.id
        )
        return toolName(of: copy, names: names)
    }

    /// The name the main checkout goes by in Drakkar's tools.
    static let mainToolName = "main"

    /// A path to compare by: every link resolved, without the `/private` macOS links `/var` and `/tmp` from and
    /// without a trailing `/`.
    static func key(_ url: URL) -> String {
        var path = WorktreePaths.realPath(url)
        for linked in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(linked) {
            path.removeFirst("/private".count)
        }
        return path
    }
}
