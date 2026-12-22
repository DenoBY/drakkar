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

    /// The YOUR FOLDER row of a folder of several repositories; `nil` for any other project.
    package var multiRepoRootRow: MultiRepoRootRow? {
        guard owner == nil, case .multiRepo(let root) = repository else { return nil }
        let stores = rootRepositories.map(\.store)
        return MultiRepoRootRow(
            projectCount: root.projects.count,
            hasUncommitted: stores.contains { $0.gitState.trackedChangeCount > 0 },
            additions: stores.reduce(0) { $0 + $1.main.additions },
            deletions: stores.reduce(0) { $0 + $1.main.deletions }
        )
    }

    /// The merge or rebase stopped in the main checkout: the project's own, or in a folder of several
    /// repositories the first stopped one in the folder's order; `nil` while none waits.
    package var mainStop: MainStop? {
        guard repository.isMultiRepo, owner == nil else {
            return gitState.inProgress.map { MainStop(store: self, operation: $0, project: nil) }
        }
        for repository in rootRepositories {
            guard let operation = repository.store.gitState.inProgress else { continue }
            let name = repository.project.isRoot ? nil : repository.project.name
            return MainStop(store: repository.store, operation: operation, project: name)
        }
        return nil
    }

    /// The first of `worktrees` some project lists as a workspace, with that project: this one, a repository
    /// of this folder of several, or another open project.
    package func listedWorkspace(at worktrees: [URL]) -> (store: ProjectStore, workspace: WorkspaceModel)? {
        let stores = [self] + members + (app?.windowsApp.projects.filter { $0 !== self } ?? [])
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
                    kind: .project(hasSetup: repository.store.settings.snapshot().setup != nil)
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
        return members.first { PathKey.normalized($0.project.root) == key } ?? app?.windowsApp.project(at: root)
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
            let member =
                app?.memberStore(at: folder, of: self)
                ?? ProjectStore(project: Project(root: folder), services: services, app: nil, owner: self)
            added.append(member)
            return member
        }
        for member in members where !wanted.contains(where: { $0 === member }) {
            member.close()
        }
        if !wanted.elementsEqual(members, by: ===) {
            members = wanted
            // A member that came on a machine the folder is on catches up with its settings there.
            app?.machinesApp.refreshReplicas()
        }
        return added
    }

    /// Reads the repositories of new members, a few side by side, then makes the records of the workspaces
    /// of several repositories from all of their lists in one pass.
    func loadMembers(_ added: [ProjectStore]) async {
        guard !added.isEmpty else { return }
        groups.startLoadingMembers()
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
        groups.endLoadingMembers()
        await groups.syncGroupModels()
    }

    /// How many members are read at once: each read runs its git processes one after another, and a folder
    /// of hundreds of repositories would otherwise start hundreds of them together.
    static let memberReadsAtOnce = max(4, ProcessInfo.processInfo.activeProcessorCount)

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
    // swiftlint:disable:previous whole_store_carried - carries a repository's store to the views that list it
    package var operation: GitOperation
    /// The repository's name in a folder of several; `nil` for the folder's own.
    package var project: String?
}

/// One repository of a folder of several, with the store that reads its git.
package struct RootRepository {
    package var project: RootProject
    /// The folder's own store for the root, a hidden member for the others.
    package var store: ProjectStore
    // swiftlint:disable:previous whole_store_carried - carries a repository's store to the views that list it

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
    // swiftlint:disable:previous whole_store_carried - carries a repository's store to the views that list it
    package var kind: Kind

    package init(name: String, store: ProjectStore, kind: Kind) {
        self.name = name
        self.store = store
        self.kind = kind
    }
}
