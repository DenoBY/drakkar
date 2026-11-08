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

    /// The project rows of CHANGED FILES in the target's order, each with the base it is compared with in
    /// "vs"; empty unless ``showsProjects``.
    package var treeProjects: [ReviewTreeProject] {
        let projects = targetProjects
        guard projects.count > 1 else { return [] }
        return projects.map { project in
            let base = comparison == .sinceBase ? slice(of: project.prefix)?.compareBase : nil
            return ReviewTreeProject(name: project.name, prefix: project.prefix, base: base)
        }
    }

    /// What was read of the target's project with the prefix `prefix`, `nil` before it is read.
    package func slice(of prefix: String) -> ReviewProjectSlice? {
        projects.first { $0.project.prefix == prefix }
    }

    /// The pull request of a project's branch, once `gh` told it.
    package func pullRequest(of slice: ReviewProjectSlice) -> ReviewPullRequest? {
        pullRequests[PathKey.normalized(slice.project.folder)]
    }

    /// The pull requests of the target's projects, by project, for the header's chip: `api#41 · web#17`.
    package var projectPullRequests: [(project: String, request: ReviewPullRequest)] {
        projects.compactMap { slice in pullRequest(of: slice).map { (slice.project.name, $0) } }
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
        targetProjects.isEmpty ? compareBase != nil : projects.contains { $0.compareBase != nil }
    }

    /// What the stores of the target's projects last read of them; empty for a copy of one repository.
    ///
    /// When it changes, git saw a project change and the review reads it again.
    package var projectsSignature: [Int] {
        guard let project, let target else { return [] }
        return targetProjects.flatMap { place -> [Int] in
            guard let store = project.store(of: place) else { return [] }
            let key = PathKey.normalized(place.folder)
            let copy = target.isMain ? store.main : store.copies.first { PathKey.normalized($0.path) == key }
            guard let copy else { return [] }
            let uncommitted = copy.isMain ? store.uncommittedCount : copy.uncommittedCount ?? -1
            return [copy.gitRevision, uncommitted, copy.additions, copy.deletions, copy.changedFiles]
        }
    }

    /// The one project of a copy of several holding a single one; the review then shows it as a copy of one.
    var soleProject: ReviewProjectSlice? {
        projects.count == 1 ? projects.first : nil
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
        pickedBases[key] = base == slice.foundBase?.name ? nil : base
        comparisons[Self.key(target)] = .sinceBase
        comparison = .sinceBase
        readAgain()
    }

    /// The branches the base list of a project offers below its found base, as ``baseChoices()`` does for a
    /// copy of one.
    package func baseChoices(inProject prefix: String) async -> [BaseBranch] {
        guard let project, let target, let slice = slice(of: prefix), let store = project.store(of: slice.project)
        else { return [] }
        let refs = await store.branchRefs()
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
    /// project's own repository: its pull request, the ref its worktree was made from, its main checkout's
    /// branch and origin's default branch.
    private func findBase(of place: CopyProject, isMain: Bool, branch: String?) async -> ReviewBase? {
        guard let project else { return nil }
        let store = project.store(of: place)
        let refs = await store?.branchRefs() ?? []
        let defaultBranch: String?
        do {
            defaultBranch = try await project.services.git.defaultBranch(remote: Self.remote, in: place.root)
        } catch {
            Self.log.error("Reading origin/HEAD failed: \(String(describing: error), privacy: .private)")
            defaultBranch = nil
        }
        let lookup = ReviewBaseLookup(
            branch: branch,
            isMain: isMain,
            parent: nil,
            pullRequest: pullRequestBases[PathKey.normalized(place.folder)],
            defaultBranch: defaultBranch,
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
        await notesReady()
        do {
            let wanted = comparisons[key] ?? .initial(kind: workspace.kind)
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
            let noted = await readNotedFiles(in: workspace, found: found, read: lines, agent: nil)
            lines.merge(noted.lines) { read, _ in read }
            let keptForNotes = keptForNotes(of: workspace, found: found, agent: nil, unreadable: noted.unreadable)
            found += keptForNotes
            let anchored = await anchoredNotes(of: workspace, found: found, lines: lines, agent: nil)
            // Re-check after await: the target picker or ⌘4 may have pointed the review elsewhere.
            guard !Task.isCancelled, self.target === workspace else { return }
            projects = slices
            foundBase = soleProject?.foundBase
            self.comparison = comparison
            commitsAhead = slices.reduce(0) { $0 + $1.commitsAhead }
            targetMergeRefusal = nil
            if agentFiles != ReviewAgentFiles() { take(nil) }
            take(anchored, of: workspace)
            apply(found, lines: lines, facts: nil, keptForNotes: Set(keptForNotes.map(\.change.path)))
            if !workspace.isMain { loadPullRequests(of: workspace, slices) }
        } catch {
            guard !Task.isCancelled, self.target === workspace else { return }
            Self.log.error("Review failed to read changes: \(String(describing: error), privacy: .private)")
            loadError = ProjectStore.message(of: error)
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
            ?? place.base ?? project.store(of: place)?.main.branch ?? "HEAD"
        var commits: [Commit] = []
        if !workspace.isMain, let branch = status.branch {
            commits = try await git.log(LogQuery(scope: .revisions(["\(mergeBranch)..\(branch)"])), in: place.root)
        }
        let base = await findBase(of: place, isMain: workspace.isMain, branch: status.branch)
        let compared = pickedBases[Self.branchKey(of: place, branch: status.branch)] ?? base?.name
        let diffBase = comparison == .sinceBase ? compared : nil
        let target: DiffTarget = diffBase.map { .sinceMergeBase(base: $0) } ?? .workingTree
        let nested = places.map(\.prefix).filter { !$0.isEmpty }
        var diffs = try await git.diff(target, paths: [], contextLines: Self.contextLines, in: place.folder)
            .filter { !place.prefix.isEmpty || !RootRepository.isInside($0.change.path, nested) }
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

    // MARK: - Pull requests

    /// Looks up the pull request of each pushed project branch, as ``loadPullRequest(of:facts:)`` does for a
    /// copy of one; a project's open one becomes its base.
    private func loadPullRequests(of workspace: WorkspaceModel, _ slices: [ReviewProjectSlice]) {
        guard let github = services?.github else { return }
        var due: [(lookup: PullRequestLookup, folder: URL)] = []
        for slice in slices {
            let status = slice.facts.status
            guard let upstream = status.upstream else { continue }
            let key = PathKey.normalized(slice.project.folder)
            let lookup = PullRequestLookup(
                copy: key,
                branch: ReviewNaming.remoteBranch(fromUpstream: upstream),
                pushedHead: status.ahead == 0 ? status.head : nil,
                behind: status.behind
            )
            if let last = projectPullRequestLookups[key], last.of == lookup,
                ContinuousClock.now - last.started < Self.pullRequestEvery
            {
                continue
            }
            projectPullRequestLookups[key] = (lookup, .now)
            due.append((lookup, slice.project.folder))
        }
        guard !due.isEmpty else { return }
        Task { [weak self] in
            for item in due {
                do {
                    let found = try await github.pullRequest(
                        forBranch: item.lookup.branch,
                        head: item.lookup.behind == 0 ? item.lookup.pushedHead : nil,
                        in: item.folder
                    )
                    guard let self else { return }
                    if let found { self.pullRequests[item.lookup.copy] = ReviewPullRequest(found) }
                    self.useProjectPullRequestBase(found, key: item.lookup.copy, of: workspace)
                } catch {
                    // No gh, signed out or offline: no PR chip, and the base is found without it.
                    Self.log.debug("No pull request info: \(String(describing: error), privacy: .private)")
                }
            }
        }
    }

    /// Takes the target of a project's open pull request as its base; the changes are read again when that
    /// moves the base of a project under review.
    private func useProjectPullRequestBase(_ request: PullRequest?, key: String, of workspace: WorkspaceModel) {
        let base = request.flatMap {
            $0.state == .open ? ReviewBase(name: $0.base, source: .pullRequest(number: $0.number)) : nil
        }
        guard pullRequestBases[key] != base else { return }
        pullRequestBases[key] = base
        guard target === workspace,
            let slice = projects.first(where: { PathKey.normalized($0.project.folder) == key }),
            pickedBases[Self.branchKey(of: slice.project, branch: slice.facts.branch)] == nil
        else { return }
        reload()
    }
}
