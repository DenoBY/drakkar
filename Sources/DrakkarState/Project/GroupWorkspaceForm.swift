import DrakkarCore
import DrakkarServices
import Foundation

/// One project in the New workspace form of a folder of several repositories.
package struct GroupFormProject: Sendable, Hashable {
    package var name: String
    package var path: URL
    /// True for the root folder itself: it is in every workspace, as the workspace's folder.
    package var isRoot: Bool
    /// The branch its main checkout is on, `on main`; a new worktree starts there unless another base is chosen.
    package var branch: String
    /// Files changed in its main checkout, which a new worktree does not take.
    package var uncommitted: Int
    /// True when its workspace settings run a setup in a new worktree.
    package var hasSetup: Bool

    package init(name: String, path: URL, isRoot: Bool, branch: String, uncommitted: Int = 0, hasSetup: Bool = false) {
        self.name = name
        self.path = path
        self.isRoot = isRoot
        self.branch = branch
        self.uncommitted = uncommitted
        self.hasSetup = hasSetup
    }
}

/// One line of the Folder preview: a project's worktree or a link to a file of the root.
package struct GroupFolderLine: Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        case worktree
        case link
    }

    package var kind: Kind
    /// `api/`, `CLAUDE.md`.
    package var name: String
    /// `worktree · feature/refunds from main`, `→ ivroshe/CLAUDE.md`.
    package var note: String
}

/// The Projects and Folder parts of the New workspace form of a folder of several repositories: which
/// projects get a worktree, from which base, and what the workspace's folder holds.
package struct GroupWorkspaceForm: Sendable, Hashable {
    /// The folder's name, `ivroshe`.
    package var root: String
    /// Every project of the folder, the root first when it is a repository.
    package var projects: [GroupFormProject]
    /// The root's files each workspace's folder links to; empty for a root that is a repository, whose
    /// files come with its worktree.
    package var rootFiles: [String]
    /// Where the workspaces of the folder go; `nil` when it cannot be read.
    package var workspacesFolder: URL?
    private var checked: Set<String>
    private var bases: [String: String] = [:]

    /// Creates the form with nothing checked but the root itself.
    package init(root: String, projects: [GroupFormProject], rootFiles: [String] = [], workspacesFolder: URL? = nil) {
        self.root = root
        self.projects = projects
        self.rootFiles = rootFiles
        self.workspacesFolder = workspacesFolder
        checked = Set(projects.filter(\.isRoot).map(\.name))
    }

    /// Returns true when `project` gets a worktree.
    package func isChecked(_ project: GroupFormProject) -> Bool {
        checked.contains(project.name)
    }

    /// The branch the worktree of `project` starts from.
    package func base(of project: GroupFormProject) -> String {
        bases[project.name] ?? project.branch
    }

    /// Checks or unchecks the project named `name`; the root stays checked.
    package mutating func toggle(_ name: String) {
        guard let project = projects.first(where: { $0.name == name }), !project.isRoot else { return }
        if checked.contains(name) { checked.remove(name) } else { checked.insert(name) }
    }

    /// Makes `base` the branch the project named `name` starts from.
    package mutating func setBase(_ base: String, of name: String) {
        bases[name] = base
    }

    /// Checks the projects of `request` with their bases, as Try again… fills the form.
    package mutating func fill(from request: NewWorkspaceRequest) {
        for choice in request.projects {
            let key = PathKey.normalized(choice.projectRoot)
            guard let project = projects.first(where: { PathKey.normalized($0.path) == key }) else { continue }
            checked.insert(project.name)
            if let base = choice.base { bases[project.name] = base }
        }
    }

    /// The checked projects, in the folder's order.
    package var chosen: [GroupFormProject] { projects.filter(isChecked) }

    /// The projects left out: the agent reads them in the root.
    package var leftOut: [GroupFormProject] { projects.filter { !isChecked($0) } }

    /// True once a project besides the root is checked: a workspace needs one.
    package var canCreate: Bool { chosen.contains { !$0.isRoot } }

    /// The note at the right of Projects: `2 of 5 · the agent edits only checked ones`.
    package var countNote: String {
        "\(chosen.count) of \(projects.count) · the agent edits only checked ones"
    }

    /// The checked projects whose main checkout has uncommitted changes: `web has 3`.
    package var uncommittedNote: String? {
        let dirty = chosen.filter { $0.uncommitted > 0 }
        guard !dirty.isEmpty else { return nil }
        return dirty.map { "\($0.name) has \($0.uncommitted)" }.joined(separator: ", ")
    }

    /// The note at the right of the settings line: `setup in api, web`, or `no setup`.
    ///
    /// Only projects: the root's setup is its window's and never runs for a workspace.
    package var setupNote: String {
        let names = chosen.filter { $0.hasSetup && !$0.isRoot }.map(\.name)
        return names.isEmpty ? "no setup" : "setup in " + names.joined(separator: ", ")
    }

    /// The folder a workspace named `name` gets.
    package func folder(named name: String) -> URL? {
        workspacesFolder?.appending(path: name, directoryHint: .isDirectory)
    }

    /// What the workspace's folder holds with the branch `branch`: a worktree per checked project, then the
    /// links to the root's files.
    package func preview(branch: String) -> [GroupFolderLine] {
        let worktrees = chosen.map { project in
            GroupFolderLine(
                kind: .worktree,
                name: project.isRoot ? "./" : project.name + "/",
                note: "worktree · \(branch) from \(base(of: project))"
            )
        }
        let links = rootFiles.map { GroupFolderLine(kind: .link, name: $0, note: "→ \(root)/\($0)") }
        return worktrees + links
    }

    /// The request's projects: every checked one with its base.
    package var requestProjects: [GroupProject] {
        chosen.map { GroupProject(projectRoot: $0.path, base: base(of: $0)) }
    }
}

extension ProjectStore {
    /// The Projects and Folder parts of the New workspace form, read now; `nil` for any project but a folder
    /// of several repositories.
    package func groupWorkspaceForm() async -> GroupWorkspaceForm? {
        guard owner == nil, case .multiRepo = repository else { return nil }
        // Right after the folder opens its projects may not be read yet: each would offer HEAD as its branch.
        for repository in rootRepositories where repository.store.main.branch == nil {
            let store = repository.store
            if store.repository.isGit { await store.refreshGit() } else { await store.refreshRepository() }
        }
        // Re-check after await: the folder may have closed meanwhile.
        guard !isClosed else { return nil }
        let projects = rootRepositories.map { repository in
            GroupFormProject(
                name: repository.project.name,
                path: repository.project.path,
                isRoot: repository.project.isRoot,
                branch: repository.store.main.branch ?? "HEAD",
                uncommitted: repository.store.uncommittedCount,
                hasSetup: repository.store.workspaceSettings().setup != nil
            )
        }
        let layout = try? await services.worktrees.groupLayout(
            for: project.root,
            isRepository: repository.isGit,
            settings: app?.settings ?? Settings()
        )
        var files: [String] = []
        if !repository.isGit {
            let leaving = repository.projects.map(\.path) + (layout?.root.map { [$0] } ?? [])
            do {
                files = try await services.worktrees.rootFileNames(
                    project.root,
                    leaving: leaving,
                    preferences: app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root)
                )
            } catch {
                Self.log.error("Reading the root's files failed: \(String(describing: error), privacy: .private)")
            }
        }
        return GroupWorkspaceForm(
            root: project.name,
            projects: projects,
            rootFiles: files,
            workspacesFolder: layout?.workspacesFolder(project: project.root)
        )
    }

    /// The next `ws-N` a workspace of the projects of `request` would get, for the form's placeholder.
    package func suggestedGroupWorkspaceName(for request: NewWorkspaceRequest) async -> String {
        do {
            let options = try await groupOptions(for: request, chosen: chosenProjects(of: request))
            return try await services.worktrees.nextFreeGroupName(in: options, excluding: reservedWorkspaceNames)
        } catch {
            Self.log.error("Next workspace name failed: \(String(describing: error), privacy: .private)")
            return "ws-\(workspaces.count + 1)"
        }
    }

    /// What is wrong with the branch of `type` and `name` in the projects at `roots`; `nil` without a name or
    /// when every one can take it.
    package func groupBranchNameProblem(type: String?, name: String?, in roots: [URL]) async -> BranchNameProblem? {
        guard let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return await groupBranchProblem(BranchName.compose(type: type, name: name), in: roots)
    }
}
