import DrakkarModel
import DrakkarServices
import Foundation

/// What the YOUR FOLDER row of a folder of several repositories shows: `5 projects · uncommitted` and the
/// lines changed in every project's main checkout.
package struct MultiRepoRootRow: Sendable, Hashable {
    package var projectCount: Int
    /// True when any project's main checkout has tracked files changed.
    package var hasUncommitted: Bool
    package var additions: Int
    package var deletions: Int

    /// The row's second line: `5 projects · uncommitted`.
    package var note: String {
        let projects = projectCount == 1 ? "1 project" : "\(projectCount) projects"
        return hasUncommitted ? "\(projects) · uncommitted" : projects
    }
}

/// The project labels of a workspace row of a folder of several repositories: no more than two, the rest
/// counted as `+N`.
package struct GroupRowProjects: Sendable, Hashable {
    package var shown: [String]
    /// How many more projects the row counts after the labels.
    package var more: Int

    /// How many labels a row shows before `+N`.
    package static let limit = 2

    /// Labels for `names`, in their order.
    package init(_ names: [String]) {
        shown = Array(names.prefix(Self.limit))
        more = max(0, names.count - Self.limit)
    }
}

/// What a workspace row of a folder of several repositories shows besides an ordinary one's: its projects
/// and the lines changed in all of them.
package struct GroupRow: Sendable, Hashable {
    /// The name of every project but the root, in the members' order: the status bar lists them all.
    package var names: [String]
    package var additions: Int
    package var deletions: Int
    /// The projects with commits on the workspace's branch, which Merge and PR take.
    package var withCommits: Int
    /// The projects with lines changed or uncommitted files.
    package var changed: Int

    /// The row's labels of ``names``.
    package var projects: GroupRowProjects { GroupRowProjects(names) }

    /// How many projects the row's Merge and Push and create PRs name, as ``GroupFinishCount`` counts them.
    package var finishCount: Int {
        GroupFinishCount.of(withCommits: withCommits, changed: changed, all: names.count)
    }
}

/// A project of the folder that a workspace lacks, as Add project › offers it: `infra  from main`.
package struct AddableProject: Sendable, Hashable {
    package var name: String
    package var path: URL
    /// The branch its worktree starts from: its main checkout's.
    package var base: String
}

extension ProjectStore {
    /// The YOUR FOLDER row of a folder of several repositories; `nil` for any other project.
    package var multiRepoRootRow: MultiRepoRootRow? {
        guard owner == nil, case .multiRepo(let root) = repository else { return nil }
        let stores = rootRepositories.map(\.store)
        return MultiRepoRootRow(
            projectCount: root.projects.count,
            hasUncommitted: stores.contains { $0.trackedChangeCount > 0 },
            additions: stores.reduce(0) { $0 + $1.main.additions },
            deletions: stores.reduce(0) { $0 + $1.main.deletions }
        )
    }

    /// The row of `workspace` when it is a workspace of this folder of several repositories, `nil` otherwise.
    ///
    /// The labels name the projects on the folder's first level, not the root: a root that is a repository
    /// is in every workspace. The lines are every project's worktree's, each as its own store last read them.
    package func groupRow(of workspace: WorkspaceModel) -> GroupRow? {
        guard let group = workspaceGroup(of: workspace) else { return nil }
        let rootKey = PathKey.normalized(project.root)
        var names: [String] = []
        var additions = 0
        var deletions = 0
        var withCommits = 0
        var changed = 0
        for member in group.members {
            let key = PathKey.normalized(member.project)
            if key != rootKey { names.append(member.project.standardizedFileURL.lastPathComponent) }
            let store = key == rootKey ? self : members.first { PathKey.normalized($0.project.root) == key }
            let worktree = PathKey.normalized(member.worktree)
            guard let model = store?.workspaces.first(where: { PathKey.normalized($0.path) == worktree }) else {
                continue
            }
            additions += model.additions
            deletions += model.deletions
            if (model.commitsAhead ?? 0) > 0 { withCommits += 1 }
            if model.additions + model.deletions > 0 || (model.uncommittedCount ?? 0) > 0 { changed += 1 }
        }
        return GroupRow(
            names: names,
            additions: additions,
            deletions: deletions,
            withCommits: withCommits,
            changed: changed
        )
    }

    /// The projects of the folder that `workspace` lacks, in the folder's order, each with the branch its
    /// worktree would start from; empty for a workspace of one repository.
    package func addableProjects(to workspace: WorkspaceModel) -> [AddableProject] {
        guard let group = workspaceGroup(of: workspace) else { return [] }
        return rootRepositories.compactMap { repository in
            guard !repository.project.isRoot, group.member(of: repository.project.path) == nil else { return nil }
            return AddableProject(
                name: repository.project.name,
                path: repository.project.path,
                base: repository.store.main.branch ?? "HEAD"
            )
        }
    }

    /// Add project › of a workspace row: adds the project as ``addProject(_:to:)`` does and tells how it
    /// went in a notice.
    package func addProjectFromMenu(_ root: URL, to workspace: WorkspaceModel) async {
        let name = root.standardizedFileURL.lastPathComponent
        guard case .failure(let failure) = await addProject(root, to: workspace) else { return }
        notice = .failure(title: "\(name) not added to \(workspace.name)", detail: failure.message)
    }

    /// The notice after a project joined a workspace without problems: where its worktree came from and
    /// which setup ran.
    func addedProjectNotice(
        _ name: String,
        to workspace: WorkspaceModel,
        branch: String,
        base: String,
        setup: String?
    ) -> ProjectNotice {
        let setupText = setup.flatMap { $0.split(separator: "\n").first.map { "setup: \($0)" } } ?? "no setup"
        return .done(
            title: "Added \(name) to \(workspace.name)",
            detail: "worktree on \(branch) from \(base) · \(setupText)"
        )
    }
}
