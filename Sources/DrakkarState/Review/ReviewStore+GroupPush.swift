import DrakkarModel
import DrakkarServices
import Foundation

/// Push of a workspace of a folder of several repositories: project by project, each with
/// commits; one that fails leaves the others pushed, and Retry runs only the failed ones again.
extension ReviewStore {
    /// Why Push of the workspace `workspace` of several repositories is not offered, `nil` when it is: a merge
    /// or rebase stopped in any project, naming it, then no project with commits.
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
    /// commits, each to its origin as Push of a workspace of one does, and tells the outcome a line per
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

    /// Pushes one project's branch where Push of a workspace of one sends it (``pushRoute(of:status:in:)``).
    private func push(_ member: GroupFinishProject) async -> GroupProjectEnd {
        guard let project else {
            return GroupProjectEnd(project: member.name, target: member.into.branch, state: .failed("closed"))
        }
        let git = project.services.git
        do {
            let status = try await git.status(in: member.place.folder)
            let destination: PushStore.Destination
            switch try await pushRoute(of: member.branch, status: status, in: member.place.folder) {
            case .to(let found, _): destination = found
            case .refused(let reason):
                return GroupProjectEnd(project: member.name, target: member.into.branch, state: .failed(reason))
            }
            try await git.push(PushRequest(member.branch, to: destination), in: member.place.folder)
            return GroupProjectEnd(
                project: member.name,
                target: member.into.branch,
                state: .pushed(remoteBranch: destination.branch)
            )
        } catch {
            return GroupProjectEnd(
                project: member.name,
                target: member.into.branch,
                state: .failed(Self.pushMessage(error))
            )
        }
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
        // Re-check after await: the workspace may have gone or switched branches meanwhile, a project may not be
        // listed yet, or its agent may have woken up.
        guard isCurrent(workspace), let members = project.groupMembers(of: workspace, allOn: current) else {
            return .name("\(workspace.name) changed meanwhile. Try again.")
        }
        if let refusal = renameRefusal(of: workspace) { return .busy(refusal) }
        try await project.renameGroupBranch(of: workspace, members: members, from: current, to: name)
        return nil
    }
}

/// Why Push of a workspace of several repositories did not start.
private struct GroupFinishRefusal: Error {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }
}
