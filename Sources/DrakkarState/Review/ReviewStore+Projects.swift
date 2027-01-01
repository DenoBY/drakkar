import DrakkarModel
import DrakkarServices
import Foundation

/// What Review read of one project of a copy of several repositories.
package struct ReviewProjectSlice: Sendable {
    package var project: CopyProject
    /// The project's status and, in a workspace, the commits of its branch not in ``mergeBranch``.
    package var facts: CopyFacts
    /// The base found for the project's branch; `nil` when it has none.
    package var foundBase: ReviewBase?
    /// The base "vs" compares the project with: picked in its base list, else found; `nil` when none.
    package var compareBase: String?
    /// Commits of the project since it left ``compareBase``; 0 outside "vs".
    package var commitsAhead: Int
    package var baseAhead = 0
    /// The branch the project's work goes into: where its Merge goes, else the ref its worktree was made from or
    /// its main checkout's.
    package var mergeBranch: String
}

/// Review of a copy of a folder of several repositories: its main checkout or one of its workspaces. Each
/// project is read by its own git and its files are named from the copy's folder, `web/src/a.ts`.
extension ReviewStore {
    /// The projects CHANGED FILES heads its files with, each with the base it is compared with in "vs": every
    /// project of the target, or the one picked in the panel alone, whose files then start at its folder
    /// without a row; empty unless ``showsProjects``, and while a commit, which is one project's, is shown.
    package var treeProjects: [ReviewTreeProject] {
        let all = changes?.allTreeProjects ?? []
        guard let shown = shownProject else { return all }
        return all.filter { $0.prefix == shown }
    }

    /// The commits ahead of each project's base: `api: 3 ahead of main · web: 1 ahead of
    /// develop`; `nil` when no project is ahead.
    package var projectsAheadHint: String? {
        let ahead = projects.filter { $0.commitsAhead > 0 }
        guard !ahead.isEmpty else { return nil }
        return ahead.map { "\($0.project.name): \($0.commitsAhead) ahead of \($0.compareBase ?? $0.mergeBranch)" }
            .joined(separator: " · ")
    }

    // MARK: - Picked project

    /// The projects the panel's picker offers, in the target's order, each with the lines its tracked files add
    /// and remove in the comparison shown; empty unless ``showsProjects``.
    package var projectChoices: [ReviewProjectChoice] {
        guard showsProjects, comparison.commit == nil else { return [] }
        return targetProjects.map { project in
            let counts = ReviewFileGroups((changes?.allFiles ?? []).filter { $0.projectPrefix == project.prefix })
            return ReviewProjectChoice(
                name: project.name,
                prefix: project.prefix,
                additions: counts.additions,
                deletions: counts.deletions
            )
        }
    }

    /// Shows the project with the prefix `prefix` alone, or all projects for `nil`: its files, its base and its
    /// commits, as a copy of one shows them; the target keeps the pick until the project closes.
    ///
    /// Merge, Push and the notes stay the whole copy's.
    package func pickProject(_ prefix: String?) {
        guard let changes, changes.commit == nil, changes.showsProjects,
            memory.pickedProjects[changes.key] != prefix
        else { return }
        memory.pickedProjects[changes.key] = prefix
        if changes.branch != nil { return compare(changes.copy, .sinceBase) }
        changes.takeShownProject()
    }

    /// The uncommitted changes of every project of the target, their paths from the copy's folder.
    var projectChanges: [FileChange] {
        projects.flatMap { slice in
            slice.facts.status.changes.map(slice.project.prefixed)
        }
    }

    /// Picked bases follow the project's branch; a detached worktree keeps its own.
    static func branchKey(of project: CopyProject, branch: String?) -> String {
        PathKey.normalized(project.root) + "\u{0}" + (branch ?? PathKey.normalized(project.folder))
    }

    /// The files of `files` by the repository of `workspace` that holds each, their paths inside it: one
    /// group without a project for a copy of one repository, a group per project with files for a copy of
    /// several.
    func byRepository(_ files: [ReviewFile], in workspace: WorkspaceModel) -> [(
        place: CopyProject?, files: [ReviewFile]
    )] {
        let places = project?.projects(of: workspace) ?? []
        guard !places.isEmpty else { return [(nil, files)] }
        return places.compactMap { place in
            let own = files.filter { $0.projectPrefix == place.prefix }
            guard !own.isEmpty else { return nil }
            return (
                place,
                own.map { file in
                    var inner = file
                    inner.path = place.path(of: file.path)
                    inner.oldPath = file.oldPath.map(place.path(of:))
                    return inner
                }
            )
        }
    }

    // MARK: - Bases

    /// Compares the project with the prefix `prefix` with `base` from its base list, for its branch until the
    /// project closes; the found base forgets an earlier pick.
    package func pickBase(_ base: String, inProject prefix: String) {
        guard let target, let slice = slice(of: prefix) else { return }
        let key = Self.branchKey(of: slice.project, branch: slice.facts.branch)
        memory.pickedBases[key] = base == slice.foundBase?.name ? nil : base
        if let changes, changes.branch != nil {
            return show(ReviewedBranch(name: base, project: prefix), besides: changes)
        }
        compare(target, .sinceBase)
    }

    /// The branches the base list of a project offers below its found base, as ``baseChoices()`` does for a
    /// copy of one.
    package func baseChoices(inProject prefix: String) async -> [BaseBranch] {
        guard let project, let target, let slice = slice(of: prefix),
            let store = project.reviewedRepository(of: slice.project)
        else { return [] }
        let refs = await store.reviewGit.branchRefs()
        // Re-check after await: the review may have moved to another copy.
        guard self.target === target else { return [] }
        return Self.baseChoices(
            refs,
            branch: slice.facts.branch,
            found: slice.foundBase?.name,
            busy: store.busyBranches
        )
    }
}
