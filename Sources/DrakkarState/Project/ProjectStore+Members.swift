import DrakkarModel
import DrakkarServices
import Foundation

/// The repositories of a folder of several: each has a hidden member store, which reads its git, while
/// the folder's own store watches the disk for all of them.
extension ProjectStore {
    /// The state of a project folder from what was found in it.
    ///
    /// - Parameters:
    ///   - root: The project folder.
    ///   - hasCommits: Whether the folder's own repository has a commit; `nil` when the folder is none.
    ///   - nested: The repositories on its first level.
    /// - Returns: A folder of several when `nested` holds any, else a repository or a plain folder.
    static func repositoryState(of root: URL, hasCommits: Bool?, nested: [URL]) -> RepositoryState {
        guard !nested.isEmpty else { return hasCommits.map { .git(hasCommits: $0) } ?? .plainFolder }
        let own = hasCommits == nil ? [] : [RootProject(name: root.lastPathComponent, path: root, isRoot: true)]
        let projects = own + nested.map { RootProject(name: $0.lastPathComponent, path: $0, isRoot: false) }
        return .multiRepo(MultiRepoRoot(projects: projects, rootHasCommits: hasCommits))
    }

    /// The repositories of a folder of several, each with the store that reads it, the root first.
    ///
    /// Empty for a single repository or a plain folder; a repository whose member is not made yet is left out.
    package var rootRepositories: [RootRepository] {
        let projects = repository.projects
        guard !projects.isEmpty else { return [] }
        let byFolder = Dictionary(members.map { (PathKey.normalized($0.project.root), $0) }) { first, _ in first }
        return projects.compactMap { project in
            if project.isRoot { return RootRepository(project: project, store: self) }
            return byFolder[PathKey.normalized(project.path)].map { RootRepository(project: project, store: $0) }
        }
    }

    /// The merge or rebase stopped in the main checkout: the project's own, or in a folder of several
    /// repositories the first stopped one in the folder's order; `nil` while none waits.
    package var mainStop: MainStop? {
        guard repository.isMultiRepo, owner == nil else {
            return inProgress.map { MainStop(store: self, operation: $0, project: nil) }
        }
        for repository in rootRepositories {
            guard let operation = repository.store.inProgress else { continue }
            let name = repository.project.isRoot ? nil : repository.project.name
            return MainStop(store: repository.store, operation: operation, project: name)
        }
        return nil
    }

    /// The first of `worktrees` some project lists as a workspace, with that project: this one, a repository
    /// of this folder of several, or another open project.
    package func listedWorkspace(at worktrees: [URL]) -> (store: ProjectStore, workspace: WorkspaceModel)? {
        let stores = [self] + members + (app?.projects.filter { $0 !== self } ?? [])
        for path in worktrees {
            let key = PathKey.normalized(path)
            for store in stores {
                if let found = store.workspaces.first(where: { PathKey.normalized($0.path) == key }) {
                    return (store, found)
                }
            }
        }
        return nil
    }

    /// Reads git again in this project and in each repository of this folder of several.
    package func refreshGitWithMembers() async {
        await refreshGit()
        for member in members { await member.refreshGit() }
    }

    /// True for a folder of several repositories that is no repository itself: nothing runs in it, and its
    /// workspaces take its copied and synced entries as their own.
    package var isPlainRoot: Bool {
        owner == nil && repository.isMultiRepo && !repository.isGit
    }

    /// What the project list of Workspace settings offers in the window of a folder of several repositories:
    /// the folder itself when it is no repository, then its repositories in the folder's order, the root
    /// first when it is one; empty for any other project.
    package var workspaceSettingsChoices: [WorkspaceSettingsChoice] {
        guard owner == nil, repository.isMultiRepo else { return [] }
        let folder = isPlainRoot ? [WorkspaceSettingsChoice(name: project.name, store: self, kind: .folder)] : []
        return folder
            + rootRepositories.map { repository in
                WorkspaceSettingsChoice(
                    name: repository.project.name,
                    store: repository.store,
                    kind: .project(hasSetup: repository.store.workspaceSettings().setup != nil)
                )
            }
    }

    /// The folder of the repository called `name` in a folder of several; the project's own folder for `nil`.
    package func repositoryFolder(of name: String?) -> URL? {
        guard let name else { return project.root }
        return repository.projects.first { $0.name == name }?.path
    }

    /// This project when `root` is its own, else its member or the open project at `root`.
    func projectStore(at root: URL) -> ProjectStore? {
        let key = PathKey.normalized(root)
        guard key != PathKey.normalized(project.root) else { return self }
        return members.first { PathKey.normalized($0.project.root) == key } ?? app?.project(at: root)
    }

    /// Makes a member store for each repository of `folders` that has none and closes the members of those
    /// gone.
    ///
    /// - Returns: The new members, not loaded yet.
    func adoptMembers(_ folders: [URL]) -> [ProjectStore] {
        let existing = Dictionary(members.map { (PathKey.normalized($0.project.root), $0) }) { first, _ in first }
        var added: [ProjectStore] = []
        let wanted = folders.map { folder in
            if let member = existing[PathKey.normalized(folder)] { return member }
            let member = ProjectStore(project: Project(root: folder), services: services, app: app, owner: self)
            added.append(member)
            return member
        }
        for member in members where !wanted.contains(where: { $0 === member }) {
            member.close()
        }
        if !wanted.elementsEqual(members, by: ===) {
            members = wanted
            // A member that came on a machine the folder is on catches up with its settings there.
            app?.replicas.refresh()
        }
        return added
    }

    /// Reads the repositories of new members, a few side by side, then makes the records of the workspaces
    /// of several repositories from all of their lists in one pass.
    func loadMembers(_ added: [ProjectStore]) async {
        guard !added.isEmpty else { return }
        membersLoading += 1
        await withTaskGroup(of: Void.self) { group in
            var waiting = added[...]
            for member in waiting.prefix(Self.memberReadsAtOnce) {
                group.addTask { await member.load() }
            }
            waiting = waiting.dropFirst(Self.memberReadsAtOnce)
            while await group.next() != nil, let member = waiting.popFirst() {
                group.addTask { await member.load() }
            }
        }
        membersLoading -= 1
        await syncGroupModels()
    }

    /// How many members are read at once: each read runs its git processes one after another, and a folder
    /// of hundreds of repositories would otherwise start hundreds of them together.
    static let memberReadsAtOnce = max(4, ProcessInfo.processInfo.activeProcessorCount)

    /// Hands each event inside a member's folder to that member and returns the others; a change on the
    /// first level checks again which repositories the folder holds.
    ///
    /// - Returns: The events of the folder itself; `nil` when every one went to a member. An empty batch,
    ///   which stands for dropped events, reaches every member and comes back.
    func routeToMembers(_ events: [FileEvent]) -> [FileEvent]? {
        if mayChangeProjects(events) { scheduleProjectsCheck() }
        guard !members.isEmpty else { return events }
        guard !events.isEmpty else {
            for member in members { member.takeEvents([]) }
            return events
        }
        let folders = members.map { (member: $0, spellings: WorktreeEventFilter.spellings(of: $0.project.root)) }
        var own: [FileEvent] = []
        var routed: [(member: ProjectStore, events: [FileEvent])] = []
        for event in events {
            let path = event.path.hasSuffix("/") ? event.path : event.path + "/"
            if let folder = folders.first(where: { $0.spellings.contains(where: path.hasPrefix) }) {
                if let index = routed.firstIndex(where: { $0.member === folder.member }) {
                    routed[index].events.append(event)
                } else {
                    routed.append((folder.member, [event]))
                }
                continue
            }
            own.append(event)
            // Dropped events above a member's folder: it reads everything again too.
            guard event.flags.contains(.mustRescan) else { continue }
            for folder in folders where folder.spellings.contains(where: { $0.hasPrefix(path) }) {
                folder.member.takeEvents([])
            }
        }
        for (member, events) in routed {
            member.takeEvents(events)
        }
        return own.isEmpty ? nil : own
    }

    /// Hands each event inside a project's worktree of a workspace of this folder of several repositories to
    /// the store that reads that project, and returns the others.
    ///
    /// The worktrees lie in the folder's workspaces folder, `<location>/<root key>/<name>/<project>`: only
    /// the folder's stream sees them, and the folder's refresh reads none of them.
    ///
    /// - Returns: The events of no project's worktree; `nil` when every one went to a project. An empty batch,
    ///   which stands for dropped events, reaches every project with a worktree there and comes back.
    func routeToGroupMembers(_ events: [FileEvent]) -> [FileEvent]? {
        guard owner == nil, !members.isEmpty else { return events }
        let worktrees = groupWorktrees()
        guard !worktrees.isEmpty else { return events }
        var own: [FileEvent] = []
        var routed: [(store: ProjectStore, events: [FileEvent])] = []
        func route(_ events: [FileEvent], to store: ProjectStore) {
            if let index = routed.firstIndex(where: { $0.store === store }) {
                routed[index].events += events
            } else {
                routed.append((store, events))
            }
        }
        if events.isEmpty {
            for worktree in worktrees { route([], to: worktree.store) }
        }
        for event in events {
            let path = event.path.hasSuffix("/") ? event.path : event.path + "/"
            if let worktree = worktrees.first(where: { $0.spellings.contains(where: path.hasPrefix) }) {
                route([event], to: worktree.store)
                continue
            }
            own.append(event)
            // Dropped events above a worktree: its project reads everything again too.
            guard event.flags.contains(.mustRescan) else { continue }
            for worktree in worktrees where worktree.spellings.contains(where: { $0.hasPrefix(path) }) {
                route([event], to: worktree.store)
            }
        }
        for (store, events) in routed { store.scheduleRefresh(for: events) }
        return events.isEmpty || !own.isEmpty ? own : nil
    }

    /// Every project's worktree of the workspaces of this folder that a member reads, with that member and
    /// the spellings of its path.
    private func groupWorktrees() -> [(store: ProjectStore, spellings: [String])] {
        workspaceGroups.flatMap { group in
            group.members.compactMap { member in
                let key = PathKey.normalized(member.project)
                guard let store = members.first(where: { PathKey.normalized($0.project.root) == key }) else {
                    return nil
                }
                return (store, WorktreeEventFilter.spellings(of: member.worktree))
            }
        }
    }

    /// Whether `events` may add or remove a repository: the folder's own `.git`, a folder on the first level, its
    /// `.git` or `.gitmodules` changed, or events were dropped.
    ///
    /// While the folder is no repository itself, anything inside its `.git` counts too: `git init` or a clone may
    /// still be writing it when the first check reads it.
    private func mayChangeProjects(_ events: [FileEvent]) -> Bool {
        guard owner == nil else { return false }
        if events.isEmpty || events.contains(where: { $0.flags.contains(.mustRescan) }) { return true }
        let roots = WorktreeEventFilter.spellings(of: project.root)
        let isRepository = repository.isGit
        return events.contains { event in
            guard let root = roots.first(where: { event.path.hasPrefix($0) }) else { return false }
            let parts = event.path.dropFirst(root.count).split(separator: "/")
            guard let first = parts.first else { return false }
            if first == ".git" { return parts.count == 1 || !isRepository }
            switch parts.count {
            case 1: return event.flags.contains(.isDirectory) || first == ".gitmodules"
            case 2: return parts[1] == ".git"
            default: return false
            }
        }
    }

    /// Checks soon which repositories the folder holds; bursts of calls make one check.
    private func scheduleProjectsCheck() {
        guard projectsCheck == nil else { return }
        projectsCheck = Task { [weak self] in
            try? await Task.sleep(for: Self.watchLatency)
            guard let self, !Task.isCancelled else { return }
            self.projectsCheck = nil
            await self.checkProjects()
        }
    }

    /// Reads the repository state again when the folder became a repository or stopped being one, or the
    /// repositories on its first level are not those shown.
    ///
    /// The read is the one of opening the project, so a repository made outside Drakkar gets all that
    /// Initialize git turns on.
    func checkProjects() async {
        guard owner == nil, repository != .unknown else { return }
        let root = project.root
        let isGit: Bool?
        do {
            isGit = try await services.git.repositoryRoot(containing: root) != nil
        } catch {
            // Git failed rather than answered: the folder stays what it was shown.
            Self.log.error("Repository check failed", error: error)
            isGit = nil
        }
        let nested = await services.files.nestedRepositories(in: root)
        // Re-check after await: the project may have closed meanwhile.
        guard !isClosed else { return }
        let shown = repository.projects.filter { !$0.isRoot }.map { PathKey.normalized($0.path) }
        let rootChanged = isGit.map { $0 != repository.isGit } ?? false
        guard rootChanged || nested.map(PathKey.normalized) != shown else { return }
        await refreshRepository()
    }
}

/// A merge or rebase stopped in a main checkout, with the store of its repository.
package struct MainStop {
    /// The repository's store: the folder's own, or a member's.
    package var store: ProjectStore
    package var operation: GitOperation
    /// The repository's name in a folder of several; `nil` for the folder's own.
    package var project: String?
}

/// One repository of a folder of several, with the store that reads its git.
package struct RootRepository {
    package var project: RootProject
    /// The folder's own store for the root, a hidden member for the others.
    package var store: ProjectStore

    /// Where its paths start in the folder: `web/`, empty for the root itself.
    package var prefix: String {
        project.isRoot ? "" : project.name + "/"
    }
}

/// An entry of the project list of Workspace settings in the window of a folder of several repositories.
package struct WorkspaceSettingsChoice {
    package enum Kind: Hashable {
        /// The folder itself, which is no repository: only its files for workspaces.
        case folder
        /// A repository, with a setup or without.
        case project(hasSetup: Bool)
    }

    package var name: String
    /// The store whose settings the entry shows: the folder's own for the folder and a root repository.
    package var store: ProjectStore
    package var kind: Kind

    package init(name: String, store: ProjectStore, kind: Kind) {
        self.name = name
        self.store = store
        self.kind = kind
    }
}
