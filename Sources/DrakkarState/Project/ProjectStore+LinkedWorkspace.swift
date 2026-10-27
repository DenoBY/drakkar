import DrakkarCore
import DrakkarServices
import Foundation

extension ProjectStore {
    // MARK: - Create

    /// Creates a linked workspace: a worktree here and one in each project of `request.alsoIn`, on one
    /// branch, side by side in `<root>/links/<ws-N>/`; all of them or none.
    ///
    /// Works as ``createLinkedWorkspace(_:)`` and shows what went wrong: a branch or name problem as a
    /// notice, a refused creation as the rolled back card in place of the "creating…" row.
    ///
    /// - Parameter request: The form's fields; `alsoIn` names projects other than this one.
    func newLinkedWorkspace(_ request: NewWorkspaceRequest) async {
        guard case .failure(let failure) = await createLinkedWorkspace(request) else { return }
        switch failure {
        case .refused(let card):
            workspaceError = card
        case .notARepository, .needsFirstCommit, .branchName, .unavailable, .linked:
            notice = .failure(title: "Workspace not created", detail: failure.message)
        }
    }

    /// Creates a linked workspace and returns its member in this project, or why none was made.
    ///
    /// The name is the next `ws-N` free in every project; the branch must be free in every one. The
    /// agent's tab opens here, `claude` reaching the other worktrees through `--add-dir`. The other
    /// projects' rows appear in their windows when they are open, else when they open next. When any
    /// project refuses, what the others made is removed again; nothing is shown, the caller decides.
    ///
    /// - Parameters:
    ///   - request: Branch, base, task and the other projects; `alsoIn` names projects other than this one.
    ///   - onAdded: Called with every member's workspace, this project's first, once all are added,
    ///     while files are still copied and setups run; it may come after the creation has returned.
    /// - Returns: This project's member, or why nothing was made; `.refused` carries the rolled back card.
    func createLinkedWorkspace(
        _ request: NewWorkspaceRequest,
        onAdded: (@MainActor @Sendable ([Workspace]) -> Void)? = nil
    ) async -> WorkspaceCreationResult {
        let others = request.alsoIn.map(\.projectRoot)
        let branch = Self.branch(for: request)
        // Before the first await: a creation alongside that names the same branch is refused here.
        if let branch, !reservedBranches.insert(branch).inserted { return .failure(.branchName(.taken(branch))) }
        let pending = Self.pending(for: request)
        creatingWorkspaces.append(pending)
        var reservedName: String?
        defer {
            creatingWorkspaces.removeAll { $0.id == pending.id }
            if let branch { reservedBranches.remove(branch) }
            if let reservedName { releaseWorkspaceName(reservedName) }
        }
        if let problem = await branchNameProblem(type: request.branchType, name: request.branchName, alsoIn: others) {
            return .failure(.branchName(problem))
        }
        var options: LinkedWorkspaceOptions
        do {
            options = try await linkedOptions(for: request)
            reservedName = try await reserveLinkName(members: options.members)
            options.name = reservedName
        } catch {
            return .failure(.unavailable(Self.message(of: error)))
        }
        guard let name = reservedName else { return .failure(.unavailable("No free workspace name.")) }
        nameCreating(pending.id, name)
        do {
            let created = try await services.worktrees.createLinked(
                options,
                progress: { [weak self] copied in
                    Task { @MainActor in self?.noteCopyProgress(copied, of: pending.id) }
                },
                added: Self.hop(onAdded)
            )
            guard let model = adoptLink(created, options: options, request: request, pending: pending.id) else {
                return .failure(.unavailable("The linked workspace has no member here."))
            }
            return .success(model)
        } catch {
            for failure in error.leftBehind {
                projectStore(at: failure.project)?.scheduleRefresh()
            }
            return .failure(.refused(linkedCreationError(error, options: options, request: request)))
        }
    }

    /// Picks the next `ws-N` free in every member that no creation running alongside holds, and holds it.
    private func reserveLinkName(members: [LinkedMemberOptions]) async throws -> String? {
        for _ in 0..<100 {
            let releases = releasedWorkspaceNames
            let name = try await services.worktrees.nextFreeLinkName(in: members, excluding: reservedWorkspaceNames)
            // Re-check after await: a creation alongside may have reserved the same name, or made it and
            // given it back, meanwhile.
            if reserveWorkspaceName(name, readAt: releases) { return name }
        }
        return nil
    }

    /// "Create in <project> only" on the rolled back card: the same fields without Also in.
    package func retryWorkspaceWithoutAlsoIn() async {
        guard var request = workspaceError?.request else { return }
        request.alsoIn = []
        workspaceError = nil
        await newWorkspace(request)
    }

    /// The name the next linked workspace with the projects at `alsoIn` gets: the next `ws-N` free in all.
    package func suggestedLinkName(alsoIn: [AlsoIn]) async -> String {
        do {
            return try await services.worktrees.nextFreeLinkName(
                in: try await linkedOptions(for: NewWorkspaceRequest(alsoIn: alsoIn)).members
            )
        } catch {
            Self.log.error("Next linked workspace name failed: \(String(describing: error), privacy: .private)")
            return await suggestedWorkspaceName()
        }
    }

    /// The folders a linked workspace named `name` gets, this project's first, for the form's preview.
    ///
    /// - Returns: `nil` until a refresh has read where workspaces live, or when they live inside the
    ///   repository, where linked workspaces cannot go.
    package func newLinkFolders(named name: String, alsoIn: [URL]) -> [URL]? {
        guard let root = worktreeLayout?.root else { return nil }
        return WorktreeLayout.linkFolders(root: root, name: name, projects: [project.root] + otherProjects(in: alsoIn))
    }

    /// The projects of `alsoIn` other than this one, each once.
    func otherProjects(in alsoIn: [AlsoIn]) -> [AlsoIn] {
        var seen: Set<String> = [PathKey.normalized(project.root)]
        return alsoIn.filter { seen.insert(PathKey.normalized($0.projectRoot)).inserted }
    }

    private func otherProjects(in roots: [URL]) -> [URL] {
        otherProjects(in: roots.map { AlsoIn(projectRoot: $0) }).map(\.projectRoot)
    }

    /// This project when `root` is its own, else its member or the open project at `root`.
    func projectStore(at root: URL) -> ProjectStore? {
        let key = PathKey.normalized(root)
        guard key != PathKey.normalized(project.root) else { return self }
        return members.first { PathKey.normalized($0.project.root) == key } ?? app?.project(at: root)
    }

    /// What the service needs to create the linked workspace of `request`, this project as the primary.
    private func linkedOptions(for request: NewWorkspaceRequest) async throws -> LinkedWorkspaceOptions {
        let settings = app?.settings ?? Settings()
        let primary = LinkedMemberOptions(
            project: project.root,
            layout: try await services.worktrees.layout(for: project.root, settings: settings),
            base: request.base ?? main.branch ?? "HEAD",
            preferences: app?.preferences(for: project.root) ?? ProjectPreferences(root: project.root),
            parent: request.parent,
            parentBranch: request.parentBranch
        )
        var others: [LinkedMemberOptions] = []
        for also in request.alsoIn {
            let root = also.projectRoot
            let layout = try await services.worktrees.layout(for: root, settings: settings)
            let base: String
            if let chosen = also.base {
                base = chosen
            } else {
                base = await checkedOutBranch(of: root)
            }
            others.append(
                LinkedMemberOptions(
                    project: root,
                    layout: layout,
                    base: base,
                    preferences: app?.preferences(for: root) ?? ProjectPreferences(root: root),
                    parent: also.parent,
                    parentBranch: also.parentBranch
                )
            )
        }
        return LinkedWorkspaceOptions(
            id: UUID(),
            branch: Self.branch(for: request),
            primary: primary,
            others: others,
            task: request.task,
            createdBy: request.createdBy,
            paneID: request.requester.pane,
            sessionID: request.requester.session
        )
    }

    /// The branch of a project's main checkout: Also in's "Based on" default.
    private func checkedOutBranch(of root: URL) async -> String {
        if let branch = projectStore(at: root)?.main.branch { return branch }
        do {
            return try await services.git.status(in: root).branch ?? "HEAD"
        } catch {
            Self.log.error("Reading a linked project's branch failed: \(String(describing: error), privacy: .private)")
            return "HEAD"
        }
    }

    /// Keeps the link, lists its members in the open projects and starts the agent here.
    ///
    /// - Returns: This project's member; `nil` when the service made none.
    private func adoptLink(
        _ created: CreatedLink,
        options: LinkedWorkspaceOptions,
        request: NewWorkspaceRequest,
        pending: PendingWorkspace.ID
    ) -> WorkspaceModel? {
        let agent = request.agent
        let members = zip(options.members, created.members).map { member, made in
            // Resolved like git prints worktrees, so the link's check finds them in the lists.
            WorkspaceLink.Member(
                projectRoot: member.project,
                worktree: made.workspace.path.resolvingSymlinksInPath(),
                base: member.base
            )
        }
        let link = WorkspaceLink(
            id: options.id,
            name: created.name,
            branch: created.branch,
            primary: project.root,
            members: members
        )
        app?.addLink(link)
        var problems: [String] = []
        for (member, made) in zip(options.others, created.members.dropFirst()) {
            let repository = member.project.standardizedFileURL.lastPathComponent
            if let store = app?.project(at: member.project) {
                store.workspaceGeneration += 1
                let origin = WorkspaceOrigin(
                    parent: member.parent,
                    parentBranch: member.parentBranch,
                    task: options.task,
                    createdBy: options.createdBy,
                    requester: request.requester
                )
                store.forgetEarlierWorkspace(at: made.workspace.path)
                let model = store.adoptCreated(made.workspace, linkID: link.id, origin: origin, ports: made.ports)
                store.followRequesterSession(of: model)
                store.reportProblems(of: made)
                // The agent runs here; the other project only answers for its own setup.
                store.finishSetup(
                    made.setup,
                    run: made.setupRun,
                    in: made.workspace.path,
                    agent: agent,
                    agentRuns: true
                )
                store.scheduleRefresh()
            } else if let problem = Self.setupProblem(of: made) {
                problems.append("\(repository): \(problem)")
            }
        }
        guard let primary = created.members.first else { return nil }
        workspaceGeneration += 1
        // Nothing kept for an earlier workspace at this path belongs to this one.
        forgetEarlierWorkspace(at: primary.workspace.path)
        let model = adoptCreated(
            primary.workspace,
            linkID: link.id,
            origin: Self.origin(of: request),
            ports: primary.ports
        )
        followRequesterSession(of: model)
        creatingWorkspaces.removeAll { $0.id == pending }
        if !problems.isEmpty {
            notice = .failure(title: "\(created.name) created with problems", detail: problems.joined(separator: " · "))
        }
        reportProblems(of: primary)
        holdTask(of: request, for: model)
        finishSetup(primary.setup, run: primary.setupRun, in: primary.workspace.path, agent: agent, agentRuns: false)
        scheduleRefresh()
        return model
    }

    /// What went wrong with the copy or setup of a member whose project is not open to show it.
    static func setupProblem(of created: CreatedWorkspace) -> String? {
        var problems: [String] = []
        if !created.failedCopies.isEmpty {
            problems.append("not copied: " + created.failedCopies.map(\.path).joined(separator: ", "))
        }
        switch created.setup {
        case .needsApproval(_, _, .repository):
            problems.append("its setup from \(WorkspaceConfig.relativePath) is not approved, so it did not run")
        case .needsApproval(_, _, .agent):
            problems.append("its setup waits for Allow, so it did not run")
        case .needsApproval(_, _, .projectFile):
            problems.append(
                "its setup moved from \(WorkspaceConfig.relativePath) waits for Allow, so it did not run"
            )
        case .needsApproval(_, _, .thisMac):
            problems.append("its setup is not approved, so it did not run")
        case .finished(let result) where !result.succeeded:
            problems.append("its setup exited with code \(result.status)")
        case .couldNotStart(let reason):
            problems.append("its setup did not start: \(reason)")
        case .keptChanges(let file):
            problems.append("its setup did not run: \(file) was changed there")
        case .finished, .cancelled, .timedOut, nil:
            break
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    /// Turns a failed linked creation into the card: who refused, what was removed again, what stays.
    func linkedCreationError(
        _ failure: LinkedCreationError,
        options: LinkedWorkspaceOptions,
        request: NewWorkspaceRequest
    ) -> WorkspaceCreationError {
        let name = options.name ?? ""
        var card = Self.creationError(failure.error, name: name, agent: request.agent, request: request)
        if case .needsWorkspaceRoot = failure.error {
            card.explanation =
                "Linked workspaces go in the workspace Location, which is inside the repository now. Nothing was created."
            return card
        }
        let refusing = Self.repositoryName(failure.project)
        let refusingKey = PathKey.normalized(failure.project)
        card.gitMessage = card.gitMessage.map { "\(refusing): \($0)" }
        let made = options.members.prefix { PathKey.normalized($0.project) != refusingKey }.map(\.project)
        guard !made.isEmpty else {
            if refusingKey != PathKey.normalized(project.root) {
                card.explanation = "\(refusing): \(card.explanation)"
            }
            return card
        }
        let kept = failure.leftBehind.compactMap(\.worktree)
        card.leftBehind = kept
        let keptRoots = Set(failure.leftBehind.filter { $0.worktree != nil }.map { PathKey.normalized($0.project) })
        let removed = made.filter { !keptRoots.contains(PathKey.normalized($0)) }
        let owners = { (roots: [URL]) in roots.map(Self.repositoryName).joined(separator: ", ") }
        if kept.isEmpty {
            card.explanation = "\(refusing) refused, so \(owners(removed))’s copy and branch were removed too."
            let strayBranches = failure.leftBehind.map(\.branch)
            card.explanation +=
                strayBranches.isEmpty
                ? " Nothing was created." : " Branch \(strayBranches[0]) could not be deleted and stays."
        } else {
            let keptOwners = owners(made.filter { keptRoots.contains(PathKey.normalized($0)) })
            card.explanation =
                "\(refusing) refused, and \(keptOwners)’s copy could not be removed. It is left as an ordinary workspace."
        }
        return card
    }

    private static func repositoryName(_ root: URL) -> String {
        root.standardizedFileURL.lastPathComponent
    }
}
