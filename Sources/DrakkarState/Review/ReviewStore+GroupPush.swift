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
    package func pushGroup(_ workspace: WorkspaceModel, only prefixes: [String]? = nil) async {
        guard isGroup(workspace), !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        let projects: [GroupFinishProject]
        switch await finishingProjects(of: workspace, only: prefixes) {
        case .success(let found): projects = found
        case .failure(let refusal):
            notice = .failure(title: "Not pushed", detail: refusal.reason + ".")
            return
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
                    body: ReviewNaming.pullRequestBody(commits: commits)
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
    package func createGroupPullRequests(title: String, body: String, isDraft: Bool) async {
        guard case .groupPullRequest(let facts) = dialog, github == .ready, !isRunning else { return }
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let generation = dialogGeneration
        await openPullRequests(
            facts.projects,
            of: facts.workspace,
            text: PullRequestText(title: title, body: body, isDraft: isDraft),
            closing: generation
        )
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
    /// other projects: `Goes with web#17: https://github.com/…/pull/17`.
    private func link(
        _ created: [(member: GroupFinishProject, request: PullRequest)],
        in workspace: WorkspaceModel,
        body: String
    )
        async
    {
        guard let project, let github = services?.github else { return }
        let all = project.groupMembers(of: workspace).compactMap { member -> (name: String, open: ReviewPullRequest)? in
            guard let open = pullRequests[PathKey.normalized(member.place.folder)],
                open.state == .open || open.state == .draft
            else { return nil }
            return (member.place.name, open)
        }
        for made in created {
            let others = all.filter { $0.name != made.member.name }
            guard !others.isEmpty else { continue }
            let links = others.map { "\($0.name)#\($0.open.number): \($0.open.url.absoluteString)" }
                .joined(separator: " · ")
            let linked = (body.isEmpty ? "" : body + "\n\n") + "Goes with " + links
            do {
                try await github.editPullRequestBody(made.request.number, body: linked, in: made.member.place.folder)
            } catch {
                Self.log.error("Linking a pull request failed: \(String(describing: error), privacy: .private)")
            }
        }
    }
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
