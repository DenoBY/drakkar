import DrakkarCore
import DrakkarServices
import Foundation

/// Where a child workspace's branch starts.
package enum ChildWorkspaceBase: Sendable, Hashable {
    /// The parent's current branch; for a linked parent, each half's own.
    case parent
    /// The main checkout's branch.
    case main
    /// A branch or commit the agent named; the other half of a linked one starts from its parent half.
    case ref(String)
}

/// One task an agent hands to a new child workspace.
package struct ChildWorkspaceRequest: Sendable, Hashable {
    /// The first prompt of the child's agent; it does not see the parent's conversation.
    package var task: String
    /// Short name the branch is made from after the type, such as `login-form`; normalized to kebab-case.
    package var name: String
    /// Branch type from Settings, such as `feature`; an unknown one becomes the first offered.
    package var type: String?
    package var base: ChildWorkspaceBase
    /// Name of another project open in Drakkar that gets the second half of a new linked pair; ignored
    /// when the parent is linked, whose children are pairs already.
    package var alsoIn: String?
    /// The projects of a linked parent's halves the task changes, `nil` for all of them.
    ///
    /// One project makes an ordinary child of that project's half. Ignored for any other parent.
    package var repos: [String]?

    package init(
        task: String,
        name: String,
        type: String? = nil,
        base: ChildWorkspaceBase = .parent,
        alsoIn: String? = nil,
        repos: [String]? = nil
    ) {
        self.task = task
        self.name = name
        self.type = type
        self.base = base
        self.alsoIn = alsoIn
        self.repos = repos
    }
}

/// Why a child workspace was not made.
package enum ChildWorkspaceFailure: Error {
    /// Settings say agents may not create workspaces.
    case disabled
    /// `alsoIn` names no other project open in Drakkar.
    case unknownProject(String)
    /// `repos` names a project that is not one of the linked parent's halves, which are `valid`.
    case unknownRepository(String, valid: [String])
    /// The half of the linked parent in `repos` is in a project that is not open in Drakkar.
    case repositoryNotOpen(String)
    /// The workspace that asked is no longer listed.
    case parentGone
    /// The creation itself failed.
    case creation(WorkspaceCreationFailure)

    /// One sentence for the agent that asked.
    @MainActor package var message: String {
        switch self {
        case .disabled: "Agents may not create workspaces: it is turned off in Drakkar's Settings."
        case .unknownProject(let name): "No other project named \(name) is open in Drakkar."
        case .unknownRepository(let name, let valid):
            "\(name) is not a repository of this linked workspace; use \(valid.joined(separator: ", "))."
        case .repositoryNotOpen(let name): "Project \(name) is not open in Drakkar."
        case .parentGone: "The workspace this request came from is gone."
        case .creation(let failure): failure.message
        }
    }
}

/// How far a new child workspace's agent has got.
package enum ChildWorkspaceStage: Sendable, Hashable {
    /// Its claude runs with the task sent.
    case agentStarted
    /// The setup waits for "Run this setup?"; the agent starts after the answer.
    case waitingForSetupApproval
    /// The setup failed; a shell waits in place of the agent.
    case setupFailed
}

/// A child workspace that was made.
package struct ChildWorkspace {
    package let workspace: WorkspaceModel
    /// The name it got, `-2`… added when the asked one was taken.
    package let name: String
    package let branch: String
    /// The worktrees of the other projects when it is a linked pair.
    package let linkedPaths: [URL]
    /// Where its agent was when the call returned.
    package let stage: ChildWorkspaceStage
}

/// How one ``ChildWorkspaceRequest`` ended.
package typealias ChildWorkspaceResult = Result<ChildWorkspace, ChildWorkspaceFailure>

/// The first prompt a new workspace's claude gets, and the title of its tab.
struct AgentTask {
    var prompt: String
    var title: String

    var start: ClaudeStart { .request(sessionID: UUID(), prompt: prompt) }
}

extension ProjectStore {
    /// Creates a child workspace of `parent` for each request, all at once, each with a claude that
    /// starts on its task in a background tab.
    ///
    /// Each branch is `type/name`; a name whose branch or workspace name is taken, here or by another
    /// request of the batch, gets `-2`, `-3`…, and the result says which. The markers keep the parent,
    /// its branch, the task and that an agent asked. Setups follow the usual approval: one "Run this
    /// setup?" for the whole batch, the agents starting after the answer. A linked parent's children
    /// are pairs, each half from its parent half; `alsoIn` makes a pair with another open project.
    ///
    /// - Parameters:
    ///   - parent: The workspace whose agent asks, or the main checkout.
    ///   - requests: One per task.
    ///   - notifies: Tells the user "claude created N workspaces" unless they look at the asking tab.
    ///   - asker: The tab of the agent that asks, which the notice opens.
    /// - Returns: One result per request, in the order given.
    package func newChildWorkspaces(
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        notifies: Bool = true,
        asker: TabModel? = nil
    ) async -> [ChildWorkspaceResult] {
        guard app?.settings.agentsCanCreateWorkspaces ?? true else { return requests.map { _ in .failure(.disabled) } }
        guard case .git(let hasCommits) = repository else {
            return requests.map { _ in .failure(.creation(.notARepository)) }
        }
        guard hasCommits else { return requests.map { _ in .failure(.creation(.needsFirstCommit)) } }
        let routes: [ChildRoute] = requests.map { route($0, parent: parent) }
        var planned = routes.map { plan($0, parent: parent) }
        let roots = Set(planned.compactMap { try? $0.get() }.flatMap { [project.root] + $0.alsoIn.map(\.projectRoot) })
        var branches: [URL: Set<String>] = [:]
        for root in roots {
            branches[root] = await takenBranches(in: root)
        }
        // Re-check after await: the parent may have been deleted meanwhile.
        guard parent.isMain || workspaces.contains(where: { $0 === parent }) else {
            return requests.map { _ in .failure(.parentGone) }
        }
        let chosen = nameChildren(&planned, takenBranches: branches)
        reservedChildNames.formUnion(chosen)
        defer { reservedChildNames.subtract(chosen) }
        async let made = create(planned)
        let delegated = await createElsewhere(routes)
        var results = await made
        for (index, result) in delegated { results[index] = result }
        if notifies {
            app?.notifyCreated(results.compactMap { try? $0.get().name }, parent: parent, in: self, asker: asker)
        }
        return results
    }

    /// The creation request of a route made here; a failure for one that fails or is made elsewhere.
    private func plan(_ route: ChildRoute, parent: WorkspaceModel) -> Result<NewWorkspaceRequest, ChildWorkspaceFailure>
    {
        switch route {
        case .here(let request): childRequest(request, parent: parent)
        case .failed(let failure): .failure(failure)
        // A placeholder: ``createElsewhere(_:)`` makes it, so it is never named or created here.
        case .elsewhere: .failure(.parentGone)
        }
    }

    /// Has the other projects make the children routed to them, returning each result by its index.
    private func createElsewhere(_ routes: [ChildRoute]) async -> [Int: ChildWorkspaceResult] {
        var results: [Int: ChildWorkspaceResult] = [:]
        for (index, route) in routes.enumerated() {
            guard case .elsewhere(let store, let half, let request) = route else { continue }
            // The project that asked tells the user about the whole batch.
            results[index] = await store.newChildWorkspaces(parent: half, requests: [request], notifies: false).first
        }
        return results
    }

    /// Where the child of one request is made.
    private enum ChildRoute {
        case here(ChildWorkspaceRequest)
        /// In another project, under its half of the linked parent.
        case elsewhere(ProjectStore, WorkspaceModel, ChildWorkspaceRequest)
        case failed(ChildWorkspaceFailure)
    }

    /// Decides which project makes the child of `request`: for a linked parent whose `repos` leave this
    /// project out, the first project listed, under its half of the parent.
    private func route(_ request: ChildWorkspaceRequest, parent: WorkspaceModel) -> ChildRoute {
        guard !parent.isMain, let link = app?.link(of: parent), let repos = request.repos?.compactMap(Self.trimmed),
            !repos.isEmpty
        else { return .here(request) }
        let halves = link.members.map(\.projectRoot)
        var chosen: [URL] = []
        for repo in repos {
            guard let root = halves.first(where: { repositoryName(of: $0, matches: repo) }) else {
                return .failed(.unknownRepository(repo, valid: halves.map(repositoryName(of:))))
            }
            if !chosen.contains(root) { chosen.append(root) }
        }
        let own = PathKey.normalized(project.root)
        guard let first = chosen.first, !chosen.contains(where: { PathKey.normalized($0) == own }) else {
            return .here(request)
        }
        guard let store = projectStore(at: first),
            let member = link.members.first(where: { PathKey.normalized($0.projectRoot) == PathKey.normalized(first) }),
            let half = store.copies.first(where: { PathKey.normalized($0.path) == PathKey.normalized(member.worktree) })
        else { return .failed(.repositoryNotOpen(repositoryName(of: first))) }
        return .elsewhere(store, half, request)
    }

    /// The name a linked half's project goes by in `repos`: the open project's name, else its folder's.
    private func repositoryName(of root: URL) -> String {
        projectStore(at: root)?.project.name ?? root.lastPathComponent
    }

    private func repositoryName(of root: URL, matches name: String) -> Bool {
        [repositoryName(of: root), root.lastPathComponent].contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    private static func trimmed(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The creation request for one task, its name not yet made free.
    private func childRequest(
        _ request: ChildWorkspaceRequest,
        parent: WorkspaceModel
    ) -> Result<NewWorkspaceRequest, ChildWorkspaceFailure> {
        let parentBranch = parent.isMain ? main.branch : parent.branch
        let parentRef = parent.isMain ? main.branch ?? "HEAD" : countBase(of: parent.path)
        let base: String =
            switch request.base {
            case .parent: parentRef
            case .main: main.branch ?? "HEAD"
            case .ref(let ref): ref
            }
        var alsoIn: [AlsoIn] = []
        if let link = parent.isMain ? nil : app?.link(of: parent) {
            // `route(_:parent:)` checked the names and kept this project among them.
            let repos = request.repos?.compactMap(Self.trimmed) ?? []
            let others = link.others(than: parent.path).filter { half in
                repos.isEmpty || repos.contains { repositoryName(of: half.projectRoot, matches: $0) }
            }
            alsoIn = others.map { half in
                let halfBranch = branch(of: half.worktree, in: half.projectRoot) ?? link.branch
                return AlsoIn(
                    projectRoot: half.projectRoot,
                    base: request.base == .main ? nil : halfBranch,
                    parent: half.worktree,
                    parentBranch: halfBranch
                )
            }
        } else if let name = request.alsoIn?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
            guard let other = openProject(named: name) else { return .failure(.unknownProject(name)) }
            alsoIn = [AlsoIn(projectRoot: other)]
        }
        return .success(
            NewWorkspaceRequest(
                branchType: ChildWorkspaceNaming.branchType(request.type, offered: app?.settings.branchTypes ?? []),
                branchName: ChildWorkspaceNaming.name(request.name, task: request.task),
                base: base,
                agent: .claude,
                alsoIn: alsoIn,
                task: request.task,
                parent: parent.isMain ? nil : parent.path,
                parentBranch: parentBranch,
                createdBy: .agent,
                startsWithTask: true
            )
        )
    }

    /// Gives each planned request a name free in every project it goes to and among the batch.
    ///
    /// - Returns: The names chosen.
    private func nameChildren(
        _ planned: inout [Result<NewWorkspaceRequest, ChildWorkspaceFailure>],
        takenBranches: [URL: Set<String>]
    ) -> Set<String> {
        var names = reservedChildNames
        var chosen: Set<String> = []
        for index in planned.indices {
            guard case .success(var request) = planned[index], let wanted = request.branchName else { continue }
            let roots = [project.root] + request.alsoIn.map(\.projectRoot)
            var branches = reservedBranches
            for root in roots {
                branches.formUnion(takenBranches[root] ?? [])
                for workspace in projectStore(at: root)?.workspaces ?? [] {
                    names.formUnion([workspace.name, workspace.folderName])
                }
            }
            let type = request.branchType
            let name = ChildWorkspaceNaming.freeName(wanted) { candidate in
                names.contains(candidate) || branches.contains(BranchName.compose(type: type, name: candidate))
            }
            request.branchName = name
            names.insert(name)
            chosen.insert(name)
            planned[index] = .success(request)
        }
        return chosen
    }

    /// Creates the planned workspaces side by side: plain ones through ``createWorkspaces(_:)``, pairs
    /// through ``createLinkedWorkspace(_:)``.
    private func create(
        _ planned: [Result<NewWorkspaceRequest, ChildWorkspaceFailure>]
    ) async -> [ChildWorkspaceResult] {
        let requests = planned.compactMap { try? $0.get() }
        let plain = requests.filter(\.alsoIn.isEmpty)
        let linked = requests.filter { !$0.alsoIn.isEmpty }
        async let plainResults = createWorkspaces(plain)
        async let linkedResults = createLinkedWorkspaces(linked)
        var made = Array(zip(plain, await plainResults)) + Array(zip(linked, await linkedResults))
        return planned.map { plan in
            switch plan {
            case .failure(let failure):
                return .failure(failure)
            case .success(let request):
                let index = made.firstIndex { $0.0 == request }
                // Requests of one batch differ by name, so each finds its own result.
                guard let index else { return .failure(.creation(.unavailable("The workspace was not created."))) }
                let result = made.remove(at: index).1
                return result.map { child($0, request: request) }.mapError { .creation($0) }
            }
        }
    }

    /// Creates linked workspaces at once, returning how each ended in the order given.
    private func createLinkedWorkspaces(_ requests: [NewWorkspaceRequest]) async -> [WorkspaceCreationResult] {
        await withTaskGroup(of: (Int, WorkspaceCreationResult).self) { group in
            for (index, request) in requests.enumerated() {
                group.addTask { [self] in (index, await createLinkedWorkspace(request)) }
            }
            var results: [WorkspaceCreationResult?] = Array(repeating: nil, count: requests.count)
            for await (index, result) in group {
                results[index] = result
            }
            return results.compactMap(\.self)
        }
    }

    private func child(_ model: WorkspaceModel, request: NewWorkspaceRequest) -> ChildWorkspace {
        let linkedPaths = app?.link(of: model)?.others(than: model.path).map(\.worktree) ?? []
        return ChildWorkspace(
            workspace: model,
            name: request.branchName ?? model.name,
            branch: model.branch ?? Self.branch(for: request) ?? "",
            linkedPaths: linkedPaths,
            stage: agentStage(of: model)
        )
    }

    /// Where the agent of a workspace made with a task is: waiting for the setup, stopped by it, or running.
    package func agentStage(of workspace: WorkspaceModel) -> ChildWorkspaceStage {
        if waitsForApproval(workspace.path) { return .waitingForSetupApproval }
        if case .failed = setupStatus(at: workspace.path) { return .setupFailed }
        return .agentStarted
    }

    /// The open project, other than this one, named `name`.
    private func openProject(named name: String) -> URL? {
        let own = PathKey.normalized(project.root)
        return app?.projects.first { store in
            PathKey.normalized(store.project.root) != own
                && (store.project.name.caseInsensitiveCompare(name) == .orderedSame
                    || store.project.root.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame)
        }?.project.root
    }

    /// The branch checked out in `worktree` of the project at `root`, as its open project lists it.
    private func branch(of worktree: URL, in root: URL) -> String? {
        let key = PathKey.normalized(worktree)
        return projectStore(at: root)?.copies.first { PathKey.normalized($0.path) == key }?.branch
    }

    // MARK: - Task of a new workspace

    /// Where a workspace made from `request` came from.
    static func origin(of request: NewWorkspaceRequest) -> WorkspaceOrigin {
        WorkspaceOrigin(
            parent: request.parent,
            parentBranch: request.parentBranch,
            task: request.task,
            createdBy: request.createdBy
        )
    }

    /// The "creating…" row of a workspace made from `request`: under its parent, named as an agent asked.
    static func pending(for request: NewWorkspaceRequest) -> PendingWorkspace {
        PendingWorkspace(
            agent: request.agent,
            parent: request.parent,
            title: request.createdBy == .agent ? request.branchName : nil,
            createdBy: request.createdBy
        )
    }

    /// Keeps the task of a workspace whose claude starts with it, for when the agent starts.
    func holdTask(of request: NewWorkspaceRequest, for model: WorkspaceModel) {
        guard request.startsWithTask, request.agent == .claude, let task = request.task else { return }
        // The name the creator chose, which a fresh workspace's row also shows once its branch is read.
        agentTasks[PathKey.normalized(model.path)] = AgentTask(prompt: task, title: request.branchName ?? model.name)
    }
}
