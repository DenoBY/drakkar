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
    /// The branch the project's work goes into: where its Merge goes, else the ref its worktree was made from or
    /// its main checkout's.
    package var mergeBranch: String
}

/// What one read of a project of a copy of several found.
private struct ProjectRead {
    var slice: ReviewProjectSlice
    /// The project's diffs, their paths from the copy's folder.
    var diffs: [FileDiff]
    /// Lines of its new files, by path.
    var lines: [String: [String]]
}

/// Review of a copy of a folder of several repositories: its main checkout or one of its workspaces. Each
/// project is read by its own git and its files are named from the copy's folder, `web/src/a.ts`.
extension ReviewStore {
    // MARK: - Derived

    /// The repositories of the target when it is a copy of a folder of several; empty for any other copy.
    package var targetProjects: [CopyProject] {
        guard let target, let project else { return [] }
        return project.projects(of: target)
    }

    /// True when CHANGED FILES heads each project's files with a row of its own: the target holds several.
    package var showsProjects: Bool {
        targetProjects.count > 1
    }

    /// The projects CHANGED FILES heads its files with, each with the base it is compared with in "vs": every
    /// project of the target, or the one picked in the header alone, whose files then start at its folder
    /// without a row; empty unless ``showsProjects``, and while a commit, which is one project's, is shown.
    package var treeProjects: [ReviewTreeProject] {
        let all = targetTreeProjects
        guard let shown = shownProject else { return all }
        return all.filter { $0.prefix == shown }
    }

    /// The project rows of CHANGED FILES for every project of the target, as ``treeProjects`` without a pick.
    var targetTreeProjects: [ReviewTreeProject] {
        let projects = targetProjects
        guard projects.count > 1, comparison.commit == nil else { return [] }
        return projects.map { project in
            let base = comparison == .sinceBase ? slice(of: project.prefix)?.compareBase : nil
            return ReviewTreeProject(name: project.name, prefix: project.prefix, base: base)
        }
    }

    /// What was read of the target's project with the prefix `prefix`, `nil` before it is read.
    package func slice(of prefix: String) -> ReviewProjectSlice? {
        projects.first { $0.project.prefix == prefix }
    }

    /// What the `N ahead` of the header holds, a project at a time: `api: 3 ahead of main · web: 1 ahead of
    /// develop`; `nil` when no project is ahead.
    package var projectsAheadHint: String? {
        let ahead = projects.filter { $0.commitsAhead > 0 }
        guard !ahead.isEmpty else { return nil }
        return ahead.map { "\($0.project.name): \($0.commitsAhead) ahead of \($0.compareBase ?? $0.mergeBranch)" }
            .joined(separator: " · ")
    }

    /// True when "vs" has a base to compare with: the target's, or in a copy of several that of any project.
    package var canCompareWithBase: Bool {
        guard !targetProjects.isEmpty else { return compareBase != nil }
        return shownSlice.map { $0.compareBase != nil } ?? projects.contains { $0.compareBase != nil }
    }

    /// What the stores of the target's projects last read of them; empty for a copy of one repository.
    ///
    /// When it changes, git saw a project change and the review reads it again.
    package var projectsSignature: [Int] {
        guard let project, let target else { return [] }
        return targetProjects.flatMap { place -> [Int] in
            guard let store = project.reviewedRepository(of: place) else { return [] }
            let key = PathKey.normalized(place.folder)
            let copy = target.isMain ? store.main : store.copies.first { PathKey.normalized($0.path) == key }
            guard let copy else { return [] }
            let uncommitted = copy.isMain ? store.reviewGit.uncommittedCount : copy.uncommittedCount ?? -1
            return [copy.gitRevision, uncommitted, copy.additions, copy.deletions, copy.changedFiles]
        }
    }

    /// The one project of a copy of several holding a single one; the review then shows it as a copy of one.
    var soleProject: ReviewProjectSlice? {
        projects.count == 1 ? projects.first : nil
    }

    // MARK: - Picked project

    /// The prefix of the project the header of a copy of several shows alone, `nil` for All projects; never while
    /// a commit, which is one project's, is shown.
    package var shownProject: String? {
        guard let target, comparison.commit == nil, let prefix = memory.pickedProjects[Self.key(target)] else {
            return nil
        }
        let projects = targetProjects
        guard projects.count > 1, projects.contains(where: { $0.prefix == prefix }) else { return nil }
        return prefix
    }

    /// What was read of the one project Review shows as a copy of one: the only project of the target, or the one
    /// picked in the header; `nil` while it shows several.
    var shownSlice: ReviewProjectSlice? {
        soleProject ?? shownProject.flatMap(slice(of:))
    }

    /// The projects the header's picker offers, in the target's order, each with the lines its tracked files add
    /// and remove in the comparison shown; empty unless ``showsProjects``.
    package var projectChoices: [ReviewProjectChoice] {
        guard showsProjects, comparison.commit == nil else { return [] }
        return targetProjects.map { project in
            let counts = ReviewFileGroups(targetFiles.filter { $0.projectPrefix == project.prefix })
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
        guard let target, comparison.commit == nil, showsProjects else { return }
        let key = Self.key(target)
        guard memory.pickedProjects[key] != prefix else { return }
        memory.pickedProjects[key] = prefix
        takeShownProject()
        keepSelectionShown()
    }

    /// Picks the project of `file` when the header picked another one: a file asked for shows with its project.
    func showProject(of file: ReviewFile) {
        guard let target, let shown = shownProject, file.projectPrefix != shown else { return }
        memory.pickedProjects[Self.key(target)] = file.projectPrefix
        takeShownProject()
    }

    /// Takes the comparison, the base and the commits ahead of the projects shown: the picked one's, else of all
    /// of them.
    ///
    /// A project without a base shows its uncommitted changes, as a copy without one does, while "vs" stays the
    /// copy's choice for the other projects.
    func takeShownProject() {
        guard let target, !projects.isEmpty, comparison.commit == nil else { return }
        let shown = shownSlice
        foundBase = shown?.foundBase
        commitsAhead = shown?.commitsAhead ?? projects.reduce(0) { $0 + $1.commitsAhead }
        let wanted = memory.comparisons[Self.key(target)] ?? .initial(kind: target.kind)
        let comparison = canCompareWithBase ? wanted : .uncommitted
        if self.comparison != comparison { self.comparison = comparison }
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
        memory.comparisons[Self.key(target)] = .sinceBase
        comparison = .sinceBase
        readAgain()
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

    /// Finds the base of a project's branch as ``findBase(of:branch:)`` does for a copy of one, from the
    /// project's own repository: the ref its worktree was made from, its main checkout's
    /// branch and origin's default branch.
    private func findBase(of place: CopyProject, isMain: Bool, branch: String?) async -> ReviewBase? {
        guard let project else { return nil }
        let store = project.reviewedRepository(of: place)
        let refs = await store?.reviewGit.branchRefs() ?? []
        let defaultBranch = await readDefaultBranch(in: place.root, branch: branch)
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: isMain,
            parent: nil,
            defaultBranch: defaultBranch.name,
            defaultBranchIsGuessed: defaultBranch.isGuessed,
            mainBranch: store?.main.branch,
            workspaceBase: place.base,
            branches: Set(refs.filter { $0.kind != .tag }.map(\.name))
        )
        return lookup.base(remote: Self.remote)
    }

    // MARK: - Load

    /// Reads the changes of every project of `workspace`, then shows them as one list.
    func loadProjects(_ workspace: WorkspaceModel, _ places: [CopyProject]) async {
        let key = Self.key(workspace)
        await notebook.notesReady()
        do {
            let wanted = memory.comparisons[key] ?? .initial(kind: workspace.kind)
            var slices: [ReviewProjectSlice] = []
            var found: [FileDiff] = []
            var lines: [String: [String]] = [:]
            for place in places {
                let read = try await readProject(place, of: workspace, among: places, comparison: wanted)
                // A newer read replaced this one.
                guard !Task.isCancelled else { return }
                slices.append(read.slice)
                found += read.diffs
                lines.merge(read.lines) { first, _ in first }
            }
            let comparison = slices.contains { $0.compareBase != nil } ? wanted : .uncommitted
            let noted = await notebook.readNotedFiles(in: workspace, found: found, read: lines, agent: nil)
            lines.merge(noted.lines) { read, _ in read }
            let keptForNotes = notebook.keptForNotes(
                of: workspace,
                found: found,
                agent: nil,
                unreadable: noted.unreadable
            )
            found += keptForNotes
            let anchored = await notebook.anchoredNotes(
                of: workspace,
                found: found,
                lines: lines,
                agent: nil,
                previous: fileLines
            )
            // Re-check after await: the target picker or View › Review may have pointed the review elsewhere.
            guard !Task.isCancelled, self.target === workspace else { return }
            projects = slices
            self.comparison = comparison
            takeShownProject()
            targetMergeRefusal = nil
            if agentFiles != ReviewAgentFiles() { take(nil) }
            notebook.take(anchored, of: workspace)
            apply(found, lines: lines, facts: nil, keptForNotes: Set(keptForNotes.map(\.change.path)))
        } catch {
            guard !Task.isCancelled, self.target === workspace else { return }
            Self.log.error("Review failed to read changes", error: error)
            loadError = ErrorText.of(error)
            isLoading = false
        }
    }

    /// Reads one project of `workspace`: its status, base and diff, and the lines of its new files.
    ///
    /// - Returns: What was read, the diffs' paths from the copy's folder.
    private func readProject(
        _ place: CopyProject,
        of workspace: WorkspaceModel,
        among places: [CopyProject],
        comparison: ReviewComparison
    ) async throws -> ProjectRead {
        guard let project else { throw CancellationError() }
        let git = project.services.git
        let status = try await project.status(of: place, in: workspace, among: places)
        // Where its Merge goes: its main checkout's branch, or a child's parent workspace's; a subagent's copy
        // goes into the workspace's branch it was made from.
        let member =
            workspace.isMain
            ? nil : project.groupMembers(of: workspace).first { $0.place == place && $0.worktree.isWorkspace }
        let mergeBranch =
            member.map { $0.store.mergeTarget(of: $0.worktree).branch }
            ?? place.base ?? project.reviewedRepository(of: place)?.main.branch ?? "HEAD"
        var commits: [Commit] = []
        if !workspace.isMain, let branch = status.branch {
            commits = try await git.log(LogQuery(scope: .revisions(["\(mergeBranch)..\(branch)"])), in: place.root)
        }
        let base = await findBase(of: place, isMain: workspace.isMain, branch: status.branch)
        let compared = memory.pickedBases[Self.branchKey(of: place, branch: status.branch)] ?? base?.name
        let diffBase = comparison == .sinceBase ? compared : nil
        let target: DiffTarget = diffBase.map { .sinceMergeBase(base: $0) } ?? .workingTree
        let nested = places.map(\.prefix).filter { !$0.isEmpty }
        var diffs = try await git.diff(target, paths: [], contextLines: Self.contextLines, in: place.folder)
            .filter { row in !place.prefix.isEmpty || !nested.contains { PathKey.isWithin(row.change.path, $0) } }
            .map { diff in
                var diff = diff
                diff.change = place.prefixed(diff.change)
                return diff
            }
        var ahead = 0
        if let diffBase { ahead = try await git.commitCount("\(diffBase)..HEAD", in: place.folder) }
        var lines: [String: [String]] = [:]
        for change in status.changes where change.kind == .untracked && !NoisePaths.isNoise(change.path) {
            guard !Task.isCancelled else { break }
            let path = place.prefix + change.path
            // Read from the copy's folder, which holds the project's folder under its name.
            let untracked = await untrackedDiff(path, in: workspace.path)
            diffs.append(untracked.diff)
            lines[path] = untracked.lines
        }
        let slice = ReviewProjectSlice(
            project: place,
            facts: CopyFacts(status: status, commits: commits),
            foundBase: base,
            compareBase: compared,
            commitsAhead: ahead,
            mergeBranch: mergeBranch
        )
        return ProjectRead(slice: slice, diffs: diffs, lines: lines)
    }
}
