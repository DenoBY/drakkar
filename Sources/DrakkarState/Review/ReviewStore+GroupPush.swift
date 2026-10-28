import DrakkarCore
import DrakkarServices
import Foundation

/// Push and pull requests of a workspace of a folder of several repositories: project by project, each with
/// commits; one that fails leaves the others pushed, and Retry runs only the failed ones again.
extension ReviewStore {
    /// Why Push and pull requests of the workspace `workspace` of several repositories are not offered, `nil`
    /// when they are: a merge or rebase stopped in any project, naming it, then no project with commits.
    package func groupPushBlock(of workspace: WorkspaceModel) -> FinishBlock? {
        if let stopped = stoppedProject(of: workspace) { return .stoppedIn(stopped.operation, project: stopped.name) }
        guard target === workspace, !projects.isEmpty else { return nil }
        if projects.contains(where: { !$0.facts.commits.isEmpty }) { return nil }
        return projects.contains { !$0.facts.status.changes.isEmpty } ? .commitFirst : .noCommits
    }

    /// The projects of `workspace` with commits to finish, read now; projects in `prefixes` only, when given.
    ///
    /// - Returns: The projects in the workspace's order; why none may finish, naming the project.
    private func finishingProjects(of workspace: WorkspaceModel, only prefixes: [String]?) async
        -> Result<[GroupFinishProject], GroupFinishRefusal>
    {
        guard let project else { return .failure(GroupFinishRefusal("The project closed.")) }
        if let stopped = stoppedProject(of: workspace) {
            return .failure(GroupFinishRefusal(FinishBlock.stoppedIn(stopped.operation, project: stopped.name).reason))
        }
        var found: [GroupFinishProject] = []
        for member in project.groupMembers(of: workspace) {
            if let prefixes, !prefixes.contains(member.place.prefix) { continue }
            do {
                guard let read = try await finishProject(member), !read.commits.isEmpty else { continue }
                found.append(read)
            } catch {
                return .failure(GroupFinishRefusal("\(member.place.name): " + ProjectStore.message(of: error)))
            }
        }
        guard !found.isEmpty else { return .failure(GroupFinishRefusal("No project has commits")) }
        return .success(found)
    }

    // MARK: - Push

    /// Pushes the branch of every project of the workspace `workspace` of several repositories that has
    /// commits, each under its own name on its origin with the upstream set, and tells the outcome a line per
    /// project with Retry for the ones that failed.
    ///
    /// - Parameters:
    ///   - workspace: The workspace's row in the folder's project.
    ///   - prefixes: Pushes only these projects: Retry of the ones that failed.
    ///   - name: The name the `ws-N` branch takes in every project before the push, all or none
    ///     (``nameGroupBranch(of:to:title:)``); `nil` pushes it as it is.
    /// - Returns: True when the push ran, whatever each project's outcome; false when it did not start.
    @discardableResult
    package func pushGroup(_ workspace: WorkspaceModel, only prefixes: [String]? = nil, renamingTo name: String? = nil)
        async -> Bool
    {
        guard isGroup(workspace), !isRunning else { return false }
        isRunning = true
        defer { isRunning = false }
        if let name, !(await nameGroupBranch(of: workspace, to: name, title: "Not pushed")) { return false }
        let projects: [GroupFinishProject]
        switch await finishingProjects(of: workspace, only: prefixes) {
        case .success(let found): projects = found
        case .failure(let refusal):
            notice = .failure(title: "Not pushed", detail: refusal.reason + ".")
            return false
        }
        var ends: [GroupProjectEnd] = []
        var failed: [String] = []
        for member in projects {
            let end = await push(member)
            if !end.succeeded { failed.append(member.place.prefix) }
            ends.append(end)
        }
        let pushed = ends.filter(\.succeeded).count
        notice = .groupFinished(
            GroupFinishReport(
                title: failed.isEmpty
                    ? "Pushed " + ReviewNaming.plural(pushed, "project", "projects") + " to origin"
                    : "Pushed \(pushed) of " + ReviewNaming.plural(ends.count, "project", "projects"),
                workspace: workspace.path,
                projects: ends,
                retry: failed.isEmpty ? nil : .push(prefixes: failed)
            )
        )
        if target === workspace { reload() }
        return true
    }

    /// Pushes one project's branch under the name it has on origin, or its own.
    private func push(_ member: GroupFinishProject) async -> GroupProjectEnd {
        guard let project else {
            return GroupProjectEnd(project: member.name, target: member.into.branch, state: .failed("closed"))
        }
        let git = project.services.git
        do {
            let status = try await git.status(in: member.place.folder)
            let remote = status.upstream.map { ReviewNaming.remoteBranch(fromUpstream: $0) } ?? member.branch
            try await git.push(
                PushRequest(branch: member.branch, remoteBranch: remote, setUpstream: true),
                in: member.place.folder
            )
            return GroupProjectEnd(
                project: member.name,
                target: member.into.branch,
                state: .pushed(remoteBranch: remote)
            )
        } catch {
            return GroupProjectEnd(
                project: member.name,
                target: member.into.branch,
                state: .failed(Self.pushMessage(error))
            )
        }
    }

    // MARK: - Pull requests

    /// Opens Create pull requests for the workspace `workspace` of several repositories and checks whether
    /// `gh` is ready.
    package func beginGroupPullRequests(_ workspace: WorkspaceModel) async {
        guard isGroup(workspace), let project else { return }
        let projects: [GroupFinishProject]
        switch await finishingProjects(of: workspace, only: nil) {
        case .success(let found): projects = found
        case .failure(let refusal):
            notice = .failure(title: "No pull request", detail: refusal.reason + ".")
            return
        }
        var repositories: [String: String] = [:]
        for member in projects {
            if let name = await originName(in: member.place.folder) { repositories[member.name] = name }
        }
        let proposal = await groupBranchProposal(of: workspace)
        let all = project.groupMembers(of: workspace).map(\.place.name)
        let commits = projects.flatMap(\.commits)
        let title =
            project.tab(for: workspace)?.agentPane?.sessionTitle
            ?? (commits.count == 1 ? commits[0].subject : workspace.name)
        // Re-check after await: the workspace may have been deleted meanwhile.
        guard isCurrent(workspace) else { return }
        github = .checking
        let checking = Task { await checkGitHub(in: projects[0].place.folder) }
        await DialogOpening.wait(for: checking)
        guard isCurrent(workspace) else { return }
        show(
            .groupPullRequest(
                GroupPullRequestFacts(
                    workspace: workspace,
                    branch: projects[0].branch,
                    projects: projects,
                    repositories: repositories,
                    leftOut: all.filter { name in !projects.contains { $0.name == name } },
                    title: title,
                    body: ReviewNaming.pullRequestBody(commits: commits),
                    proposal: proposal
                )
            )
        )
        await checking.value
    }

    /// Pushes and opens a pull request in every project of the open Create pull requests dialog, each into
    /// the branch its Merge goes to, then gives each a line linking the others.
    ///
    /// - Parameters:
    ///   - title: Title of every pull request.
    ///   - body: Description of every pull request, before the line of links.
    ///   - isDraft: Opens them as drafts.
    ///   - branch: The name a `ws-N` branch takes in every project first, all or none; `nil` keeps the name.
    package func createGroupPullRequests(title: String, body: String, isDraft: Bool, branch: String? = nil) async {
        guard case .groupPullRequest(let facts) = dialog, github == .ready, !isRunning else { return }
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let generation = dialogGeneration
        var projects = facts.projects
        if let branch, branch != facts.branch {
            isRunning = true
            let named = await nameGroupBranch(of: facts.workspace, to: branch, title: "Pick another name")
            if named {
                // The projects are read again: each one's branch has the new name now.
                let prefixes = facts.projects.map(\.place.prefix)
                switch await finishingProjects(of: facts.workspace, only: prefixes) {
                case .success(let found): projects = found
                case .failure(let refusal):
                    notice = .failure(title: "No pull request", detail: refusal.reason + ".")
                    isRunning = false
                    return
                }
                if dialogGeneration == generation, case .groupPullRequest(var shown) = dialog {
                    shown.branch = branch
                    shown.projects = projects
                    shown.proposal = nil
                    dialog = .groupPullRequest(shown)
                }
            }
            isRunning = false
            guard named else { return }
        }
        await openPullRequests(
            projects,
            of: facts.workspace,
            text: PullRequestText(title: title, body: body, isDraft: isDraft),
            closing: generation
        )
    }

    // MARK: - Branch name

    /// The name offered for the `ws-N` branch of the workspace `workspace` of several repositories before its
    /// first push, as for a workspace of one; `nil` when the branch has a name or a project's branch is on
    /// origin already, which keeps it.
    package func groupBranchProposal(of workspace: WorkspaceModel) async -> BranchProposal? {
        guard isGroup(workspace), let proposal = proposedBranchName(for: workspace) else { return nil }
        do {
            return try await pushedProject(of: workspace) == nil ? proposal : nil
        } catch {
            // Push reads the projects again and tells what failed.
            return nil
        }
    }

    /// The first project of `workspace` whose branch is on origin already, `nil` when none is.
    ///
    /// - Throws: git's error reading a project's status.
    private func pushedProject(of workspace: WorkspaceModel) async throws -> String? {
        guard let project else { throw CancellationError() }
        for member in project.groupMembers(of: workspace) {
            guard try await project.services.git.status(in: member.place.folder).upstream != nil else { continue }
            return member.place.name
        }
        return nil
    }

    /// Checks whether `name` can be the branch of every project of the workspace `workspace` of several
    /// repositories, here and on each project's origin; a taken name names the first project that has it,
    /// with a name free in all of them.
    func checkGroupBranchName(_ name: String, for workspace: WorkspaceModel) async -> PushNameCheck {
        guard let project else { return .free }
        let members = project.groupMembers(of: workspace)
        if members.contains(where: { $0.store.main.branch == name }) { return .mainBranch }
        let git = project.services.git
        do {
            // A name other than the branch's own must be free locally too, since the branch is renamed to it.
            if name != workspace.branch {
                for member in members {
                    guard try await git.branchExists(name, in: member.place.folder) else { continue }
                    let free = try await freeGroupName(near: name, in: members)
                    return .takenLocally(suggestion: free, project: member.place.name)
                }
            }
            for member in members {
                guard try await git.remoteBranchExists(name, remote: "origin", in: member.place.folder) else {
                    continue
                }
                let free = try await freeGroupName(near: name, in: members)
                return .takenOnOrigin(suggestion: free, project: member.place.name)
            }
            return .free
        } catch {
            Self.log.error("Checking a branch name failed: \(String(describing: error), privacy: .private)")
            // The rename checks again and fails on its own; the dialog must not block on this.
            return .free
        }
    }

    /// Returns `name-2`, `name-3`… up to `name-9`, the first free in every project, here and on its origin.
    private func freeGroupName(near name: String, in members: [GroupMember]) async throws -> String? {
        guard let git = project?.services.git else { return nil }
        for number in 2...9 {
            let candidate = "\(name)-\(number)"
            var free = true
            for member in members where free {
                let folder = member.place.folder
                if try await git.branchExists(candidate, in: folder) {
                    free = false
                } else if try await git.remoteBranchExists(candidate, remote: "origin", in: folder) {
                    free = false
                }
            }
            if free { return candidate }
        }
        return nil
    }

    /// Gives the branch of every project of the workspace `workspace` of several repositories the name
    /// `name`, all or none; false, with a notice titled `title` for a name that cannot be used, when the
    /// branch does not have it.
    ///
    /// A project's branch already on origin keeps the name it has there, so none is renamed then.
    func nameGroupBranch(of workspace: WorkspaceModel, to name: String, title: String) async -> Bool {
        guard let current = workspace.branch else {
            notice = .failure(title: title, detail: "\(workspace.name) has no branch checked out.")
            return false
        }
        guard name != current else { return true }
        if let stopped = stoppedProject(of: workspace) {
            let reason = FinishBlock.stoppedIn(stopped.operation, project: stopped.name).reason
            notice = .failure(title: "Not renamed", detail: reason)
            return false
        }
        do {
            if let pushed = try await pushedProject(of: workspace) {
                notice = .failure(title: "Not renamed", detail: "\(current) is on origin in \(pushed) already.")
                return false
            }
            switch try await renameGroup(workspace, from: current, to: name) {
            case .name(let problem)?:
                notice = .failure(title: title, detail: problem)
                return false
            case .busy(let refusal)?:
                notice = .failure(title: "Not renamed", detail: refusal)
                return false
            case nil:
                return true
            }
        } catch {
            notice = .failure(title: "Not renamed", detail: ProjectStore.message(of: error))
            return false
        }
    }

    /// Renames the branch of every project of `workspace` from `current` to `name` after checking the name
    /// is free in each, here and on its origin, and that no project's branch is in use; returns why it did
    /// not, `nil` once every project's branch is called `name`.
    ///
    /// A rename git refuses halfway puts the projects already renamed back, so the workspace keeps one
    /// branch.
    ///
    /// - Throws: git's error when a rename fails; the projects renamed before it have their old name again.
    private func renameGroup(_ workspace: WorkspaceModel, from current: String, to name: String) async throws
        -> RenameStop?
    {
        guard let project else { throw CancellationError() }
        if let problem = await branchNameProblem(name, for: workspace) { return .name(problem) }
        let members = project.groupMembers(of: workspace)
        // Re-check after await: the workspace may have gone or switched branches meanwhile, a project may not be
        // listed yet, or its agent may have woken up.
        guard isCurrent(workspace), workspace.branch == current, let group = project.workspaceGroup(of: workspace),
            members.count == group.members.count, members.allSatisfy({ $0.worktree.branch == current })
        else {
            return .name("\(workspace.name) changed meanwhile. Try again.")
        }
        if let refusal = renameRefusal(of: workspace) { return .busy(refusal) }
        var renamed: [GroupMember] = []
        do {
            for member in members {
                try await member.store.renameBranch(of: member.worktree, from: current, to: name)
                renamed.append(member)
            }
        } catch {
            for member in renamed.reversed() {
                do {
                    try await member.store.renameBranch(of: member.worktree, from: name, to: current)
                } catch {
                    Self.log.error("Renaming a branch back failed: \(String(describing: error), privacy: .private)")
                }
            }
            throw error
        }
        // A project added later takes the record's branch; the row of a root without git shows it.
        if var record = project.workspaceGroup(of: workspace) {
            record.branch = name
            project.app?.keepGroup(record)
        }
        workspace.update(branch: name)
        return nil
    }

    /// Retry of a pull requests notice: opens them again in the projects with `prefixes`.
    package func retryGroupPullRequests(_ workspace: WorkspaceModel, prefixes: [String], title: String, body: String)
        async
    {
        guard isGroup(workspace), !isRunning else { return }
        let projects: [GroupFinishProject]
        switch await finishingProjects(of: workspace, only: prefixes) {
        case .success(let found): projects = found
        case .failure(let refusal):
            notice = .failure(title: "No pull request", detail: refusal.reason + ".")
            return
        }
        let text = PullRequestText(title: title, body: body, isDraft: false)
        await openPullRequests(projects, of: workspace, text: text, closing: nil)
    }

    /// Pushes and opens a pull request in each of `projects`, then links each new one to every open pull
    /// request of the workspace's other projects.
    private func openPullRequests(
        _ projects: [GroupFinishProject],
        of workspace: WorkspaceModel,
        text: PullRequestText,
        closing generation: Int?
    ) async {
        let (title, body) = (text.title, text.body)
        // Re-checked here, where it is taken: Retry reads the projects first, and another run may start meanwhile.
        guard let github = services?.github, !isRunning, isCurrent(workspace) else { return }
        isRunning = true
        defer { isRunning = false }
        var ends: [GroupProjectEnd] = []
        var created: [(member: GroupFinishProject, request: PullRequest)] = []
        var failed: [String] = []
        for member in projects {
            var end = await push(member)
            if case .pushed(let remote) = end.state {
                let draft = PullRequestDraft(
                    base: member.into.branch,
                    head: remote,
                    title: title,
                    body: body,
                    isDraft: text.isDraft
                )
                do {
                    let request = try await github.createPullRequest(draft, in: member.place.folder)
                    pullRequests[PathKey.normalized(member.place.folder)] = ReviewPullRequest(request)
                    created.append((member, request))
                    end.state = .pullRequest(number: request.number, url: request.url)
                } catch {
                    end.state = .failed(Self.gitHubMessage(error))
                }
            }
            if !end.succeeded { failed.append(member.place.prefix) }
            ends.append(end)
        }
        await link(created, in: workspace, body: body)
        if let generation, failed.count < projects.count { closeDialog(ifStill: generation) }
        notice = .groupFinished(
            GroupFinishReport(
                title: failed.isEmpty
                    ? "Created " + ReviewNaming.plural(created.count, "pull request", "pull requests")
                    : "Created \(created.count) of " + ReviewNaming.plural(ends.count, "pull request", "pull requests"),
                workspace: workspace.path,
                projects: ends,
                retry: failed.isEmpty ? nil : .pullRequests(prefixes: failed, title: title, body: body)
            )
        )
        if target === workspace { reload() }
    }

    /// Ends the description of each pull request just opened with a line linking those of the workspace's
    /// other projects: `Goes with web#17: https://github.com/…/pull/17`; the open ones made before, by an
    /// earlier run that Retry follows, get the line again with the new ones in it.
    ///
    /// A pull request just opened has `body`. One made before is read from GitHub first and only its line is
    /// set: the rest of its description may have been edited there since; one that cannot be read stays.
    private func link(
        _ created: [(member: GroupFinishProject, request: PullRequest)],
        in workspace: WorkspaceModel,
        body: String
    )
        async
    {
        guard !created.isEmpty, let project, let github = services?.github else { return }
        // The ones just opened are among them: each was kept as it opened.
        let all = project.groupMembers(of: workspace).compactMap { member -> OpenPullRequest? in
            guard let open = pullRequests[PathKey.normalized(member.place.folder)],
                open.state == .open || open.state == .draft
            else { return nil }
            return OpenPullRequest(project: member.place.name, folder: member.place.folder, request: open)
        }
        let new = Set(created.map { PathKey.normalized($0.member.place.folder) })
        for open in all {
            let others = all.filter { $0.project != open.project }
            guard !others.isEmpty else { continue }
            let links = others.map { "\($0.project)#\($0.request.number): \($0.request.url.absoluteString)" }
                .joined(separator: " · ")
            do {
                let current =
                    new.contains(PathKey.normalized(open.folder))
                    ? body : try await github.pullRequestBody(open.request.number, in: open.folder)
                let text = PullRequestLinks.linking(current, line: PullRequestLinks.prefix + links)
                guard text != current else { continue }
                try await github.editPullRequestBody(open.request.number, body: text, in: open.folder)
            } catch {
                Self.log.error("Linking a pull request failed: \(String(describing: error), privacy: .private)")
            }
        }
    }
}

/// The line in the description of each pull request of a workspace of several repositories that links the
/// others: `Goes with web#17: https://github.com/…/pull/17`.
nonisolated enum PullRequestLinks {
    static let prefix = "Goes with "

    /// Sets the line of links of `body` to `line`.
    ///
    /// The last one is replaced where it stands, else `line` is added at the end after a blank line. The rest
    /// stays as it is.
    static func linking(_ body: String, line: String) -> String {
        var lines = body.components(separatedBy: "\n")
        if let index = lines.lastIndex(where: { $0.hasPrefix(prefix) }) {
            // GitHub's editor ends lines with \r\n.
            lines[index] = line + (lines[index].hasSuffix("\r") ? "\r" : "")
            return lines.joined(separator: "\n")
        }
        let kept = body.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return kept.isEmpty ? line : kept + "\n\n" + line
    }
}

/// The open pull request of one project of a workspace of several repositories.
private struct OpenPullRequest {
    var project: String
    /// The project's worktree, where `gh` finds its repository.
    var folder: URL
    var request: ReviewPullRequest
}

/// What every pull request of a workspace of several repositories says.
private struct PullRequestText {
    var title: String
    /// The description, before the line of links.
    var body: String
    var isDraft: Bool
}

/// Why Push or pull requests of a workspace of several repositories did not start.
private struct GroupFinishRefusal: Error {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}
