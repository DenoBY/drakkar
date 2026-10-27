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
    /// The projects the child takes in a folder of several repositories, each with where its branch starts;
    /// empty in a single repository.
    package var projects: [ChildWorkspaceProject]

    package init(
        task: String,
        name: String,
        type: String? = nil,
        base: ChildWorkspaceBase = .parent,
        alsoIn: String? = nil,
        repos: [String]? = nil,
        projects: [ChildWorkspaceProject] = []
    ) {
        self.task = task
        self.name = name
        self.type = type
        self.base = base
        self.alsoIn = alsoIn
        self.repos = repos
        self.projects = projects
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
    /// The name asked for is taken, as the conflict says.
    case nameTaken(String, ChildNameConflict)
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
        case .nameTaken(let name, let conflict): conflict.message(for: name)
        case .creation(let failure): failure.message
        }
    }
}

/// Why a new child workspace cannot have the name its request asks for.
package enum ChildNameConflict: Sendable, Equatable {
    /// A workspace of that project goes by it, or one being created.
    case workspace(project: String)
    /// Another request of the same batch asks for it.
    case sameCall
    /// It is the main checkout's name in Drakkar's tools.
    case mainCheckout
    /// It is a `ws-N`, the kind of name Drakkar gives a workspace made without one.
    case numbered
    /// The branch it makes exists already in that project.
    case branch(String, project: String)

    /// One sentence for the agent that asked.
    func message(for name: String) -> String {
        switch self {
        case .workspace(let project):
            "A workspace named \(name) already exists in \(project), and Drakkar's tools tell workspaces apart by "
                + "name. Pick another name."
        case .sameCall: "\(name) is asked for twice in this call; each workspace needs its own name."
        case .mainCheckout: "\(name) is the main checkout's name in Drakkar's tools. Pick another name."
        case .numbered:
            "\(name) is the kind of name Drakkar gives a workspace made without one. Pick a name that says what "
                + "the task is."
        case .branch(let branch, let project): "Branch \(branch) already exists in \(project). Pick another name."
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
    /// The user stopped the setup; a shell waits in place of the agent.
    case setupStopped
}

/// A child workspace that was made.
package struct ChildWorkspace {
    package let workspace: WorkspaceModel
    /// The name it was asked for, its name in the tools.
    package let name: String
    package let branch: String
    /// The worktrees of the other projects when it is a linked pair.
    package let linkedPaths: [URL]
    /// Where its agent was when the call returned.
    package let stage: ChildWorkspaceStage
}

/// How one ``ChildWorkspaceRequest`` ended.
package typealias ChildWorkspaceResult = Result<ChildWorkspace, ChildWorkspaceFailure>

/// A child workspace whose worktree is added while its files are copied and its setup runs; its row
/// and its agent come when that ends.
package struct AddedChildWorkspace {
    /// The project that makes it.
    package let project: ProjectStore
    /// The name it was asked for, its name in the tools.
    package let name: String
    package let branch: String
    package let path: URL
    /// The worktrees of the other projects when it is a linked pair.
    package let linkedPaths: [URL]
    /// True when its setup will wait for "Run this setup?".
    package let waitsForApproval: Bool
}

/// Hears how each request of
/// ``ProjectStore/newChildWorkspaces(parent:requests:notifies:asker:requester:observer:)`` gets on, before
/// the whole batch ends.
package struct ChildCreationObserver: Sendable {
    /// The worktree of the request at the index is added; copy, setup and the agent follow.
    package var added: @MainActor @Sendable (Int, AddedChildWorkspace) -> Void
    /// The request at the index ended; may be told more than once.
    package var finished: @MainActor @Sendable (Int, ChildWorkspaceResult) -> Void

    package init(
        added: @escaping @MainActor @Sendable (Int, AddedChildWorkspace) -> Void,
        finished: @escaping @MainActor @Sendable (Int, ChildWorkspaceResult) -> Void
    ) {
        self.added = added
        self.finished = finished
    }

    /// The observer of a batch of one request that is the request at `index` of this batch.
    func single(at index: Int) -> ChildCreationObserver {
        ChildCreationObserver(
            added: { _, child in added(index, child) },
            finished: { _, result in finished(index, result) }
        )
    }
}

/// The first prompt a new workspace's claude gets, and the title of its tab.
struct AgentTask {
    var prompt: String
    var title: String
    /// The workspace made for the task: a later one at the same path must not start with it.
    let workspace: WorkspaceModel

    var start: ClaudeStart { .request(sessionID: UUID(), prompt: prompt) }
}

extension ProjectStore {
    /// Creates a child workspace of `parent` for each request, all at once, each with a claude that
    /// starts on its task in a background tab.
    ///
    /// Each branch is `type/name`; a request whose name is taken, as a workspace's name or a branch here or
    /// by another request of the batch, fails without a workspace. The markers keep the parent,
    /// its branch, the task and that an agent asked. Setups follow the usual approval: one "Run this
    /// setup?" for the whole batch, the agents starting after the answer. A linked parent's children
    /// are pairs, each half from its parent half; `alsoIn` makes a pair with another open project.
    ///
    /// - Parameters:
    ///   - parent: The workspace whose agent asks, or the main checkout.
    ///   - requests: One per task.
    ///   - notifies: Tells the user "claude created N workspaces" unless they look at the asking tab.
    ///   - asker: The tab of the agent that asks, which the notice opens.
    ///   - requester: The agent that asks, kept in the markers: it waits for its children once its turn is over.
    ///   - observer: Hears of each request as its worktree is added and as it ends, before the batch ends.
    /// - Returns: One result per request, in the order given.
    package func newChildWorkspaces(
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        notifies: Bool = true,
        asker: TabModel? = nil,
        requester: AgentRequester = AgentRequester(),
        observer: ChildCreationObserver? = nil
    ) async -> [ChildWorkspaceResult] {
        guard app?.settings.agentsCanCreateWorkspaces ?? true else { return requests.map { _ in .failure(.disabled) } }
        if case .multiRepo = repository {
            return await newGroupChildWorkspaces(
                parent: parent,
                requests: requests,
                notifies: notifies,
                asker: asker,
                requester: requester,
                observer: observer
            )
        }
        guard case .git(let hasCommits) = repository else {
            return requests.map { _ in .failure(.creation(.notARepository)) }
        }
        guard hasCommits else { return requests.map { _ in .failure(.creation(.needsFirstCommit)) } }
        let routes: [ChildRoute] = requests.map { route($0, parent: parent) }
        var planned = routes.map { plan($0, parent: parent, requester: requester) }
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
        for (index, plan) in planned.enumerated() {
            if case .failure(let failure) = plan, !routes[index].isElsewhere {
                observer?.finished(index, .failure(failure))
            }
        }
        async let made = create(planned, observer: observer)
        let delegated = await createElsewhere(routes, requester: requester, observer: observer)
        var results = await made
        for (index, result) in delegated { results[index] = result }
        if notifies {
            app?.notifyCreated(results.compactMap { try? $0.get().name }, parent: parent, in: self, asker: asker)
        }
        return results
    }

    /// The creation request of a route made here; a failure for one that fails or is made elsewhere.
    private func plan(
        _ route: ChildRoute,
        parent: WorkspaceModel,
        requester: AgentRequester
    ) -> Result<NewWorkspaceRequest, ChildWorkspaceFailure> {
        switch route {
        case .here(let request): childRequest(request, parent: parent, requester: requester)
        case .failed(let failure): .failure(failure)
        // A placeholder: ``createElsewhere(_:)`` makes it, so it is never named or created here.
        case .elsewhere: .failure(.parentGone)
        }
    }

    /// Has the other projects make the children routed to them, side by side, returning each result by
    /// its index.
    private func createElsewhere(
        _ routes: [ChildRoute],
        requester: AgentRequester,
        observer: ChildCreationObserver?
    ) async -> [Int: ChildWorkspaceResult] {
        await withTaskGroup(of: (Int, ChildWorkspaceResult?).self) { group in
            for (index, route) in routes.enumerated() {
                guard case .elsewhere(let store, let half, let request) = route else { continue }
                group.addTask {
                    // The project that asked tells the user about the whole batch.
                    let results = await store.newChildWorkspaces(
                        parent: half,
                        requests: [request],
                        notifies: false,
                        requester: requester,
                        observer: observer?.single(at: index)
                    )
                    return (index, results.first)
                }
            }
            var results: [Int: ChildWorkspaceResult] = [:]
            for await (index, result) in group {
                guard let result else { continue }
                results[index] = result
                // Again for a refusal the other project gave before it created anything.
                observer?.finished(index, result)
            }
            return results
        }
    }

    /// Where the child of one request is made.
    private enum ChildRoute {
        case here(ChildWorkspaceRequest)
        /// In another project, under its half of the linked parent.
        case elsewhere(ProjectStore, WorkspaceModel, ChildWorkspaceRequest)
        case failed(ChildWorkspaceFailure)

        var isElsewhere: Bool {
            if case .elsewhere = self { return true }
            return false
        }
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

    /// The creation request for one task, its name not yet checked against the taken ones.
    private func childRequest(
        _ request: ChildWorkspaceRequest,
        parent: WorkspaceModel,
        requester: AgentRequester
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
                requester: requester,
                startsWithTask: true
            )
        )
    }

    /// Checks the name each planned request asks for, free in every project it goes to and among the batch;
    /// a request whose name is taken fails.
    ///
    /// Drakkar's tools take a workspace only by its name, so a taken one is refused rather than changed:
    /// the agent goes on calling its workspace by the name it asked for.
    ///
    /// - Returns: The names of the requests that go on, lowercased.
    private func nameChildren(
        _ planned: inout [Result<NewWorkspaceRequest, ChildWorkspaceFailure>],
        takenBranches: [URL: Set<String>]
    ) -> Set<String> {
        var chosen: Set<String> = []
        for index in planned.indices {
            guard case .success(let request) = planned[index], let name = request.branchName else { continue }
            let roots = [project.root] + request.alsoIn.map(\.projectRoot)
            let branch = BranchName.compose(type: request.branchType, name: name)
            if let conflict = nameConflict(
                name,
                branch: branch,
                in: roots,
                chosen: chosen,
                takenBranches: takenBranches
            ) {
                planned[index] = .failure(.nameTaken(name, conflict))
            } else {
                chosen.insert(name.lowercased())
            }
        }
        return chosen
    }

    /// Why `name`, with its branch `branch`, cannot be a new child's in the projects at `roots`; `nil` when
    /// it is free.
    func nameConflict(
        _ name: String,
        branch: String,
        in roots: [URL],
        chosen: Set<String>,
        takenBranches: [URL: Set<String>]
    ) -> ChildNameConflict? {
        let key = name.lowercased()
        if key == Self.mainToolName { return .mainCheckout }
        if ChildWorkspaceNaming.isNumbered(name) { return .numbered }
        if chosen.contains(key) { return .sameCall }
        for root in roots {
            let store = projectStore(at: root)
            let projectName = store?.project.name ?? root.lastPathComponent
            if let store {
                let names =
                    store.workspaces.map { store.toolName(of: $0) } + store.creatingWorkspaces.map(Self.toolName(of:))
                if store.reservedChildNames.contains(key) || names.contains(where: { $0.lowercased() == key }) {
                    return .workspace(project: projectName)
                }
            }
            if reservedBranches.contains(branch) || takenBranches[root]?.contains(branch) == true {
                return .branch(branch, project: projectName)
            }
        }
        return nil
    }

    /// Creates the planned workspaces side by side and tells `observer` of each as it ends.
    private func create(
        _ planned: [Result<NewWorkspaceRequest, ChildWorkspaceFailure>],
        observer: ChildCreationObserver?
    ) async -> [ChildWorkspaceResult] {
        await withTaskGroup(of: (Int, ChildWorkspaceResult).self) { group in
            for (index, plan) in planned.enumerated() {
                guard case .success(let request) = plan else { continue }
                group.addTask { [self] in (index, await createChild(request, index: index, observer: observer)) }
            }
            var results: [ChildWorkspaceResult] = planned.map { plan in
                plan.flatMap { _ in .failure(.creation(.unavailable("The workspace was not created."))) }
            }
            for await (index, result) in group {
                results[index] = result
                observer?.finished(index, result)
            }
            return results
        }
    }

    /// Creates one planned child: an ordinary workspace through ``createWorkspace(_:onAdded:)``, a
    /// pair through ``createLinkedWorkspace(_:onAdded:)``.
    private func createChild(
        _ request: NewWorkspaceRequest,
        index: Int,
        observer: ChildCreationObserver?
    ) async -> ChildWorkspaceResult {
        let name = request.branchName
        var report: (@MainActor @Sendable ([Workspace]) -> Void)?
        if let observer {
            report = { [self] members in observer.added(index, addedChild(members, name: name)) }
        }
        let result: WorkspaceCreationResult
        if !request.alsoIn.isEmpty {
            result = await createLinkedWorkspace(request, onAdded: report)
        } else if let report {
            result = await createWorkspace(request, onAdded: { workspace in report([workspace]) })
        } else {
            result = await createWorkspace(request)
        }
        return result.map { child($0, request: request) }.mapError { .creation($0) }
    }

    /// What the caller learns of a child whose worktrees, this project's first, were just added.
    private func addedChild(_ members: [Workspace], name: String?) -> AddedChildWorkspace {
        let primary = members.first
        return AddedChildWorkspace(
            project: self,
            name: name ?? primary?.name ?? "",
            branch: primary?.branch ?? "",
            path: primary?.path ?? project.root,
            linkedPaths: members.dropFirst().map(\.path),
            waitsForApproval: setupNeedsApproval()
        )
    }

    /// True when a new workspace's setup is one the user did not type and neither approved as it is now
    /// nor skipped without a question about it open, so it waits for "Run this setup?".
    func setupNeedsApproval() -> Bool {
        let settings = workspaceSettings()
        guard settings.setup != nil, !settings.isApproved, let commands = settings.approvable else { return false }
        return !skipsWithoutAsking(commands)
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
        switch setupStatus(at: workspace.path) {
        case .failed: return .setupFailed
        case .stopped: return .setupStopped
        default: return .agentStarted
        }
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
            createdBy: request.createdBy,
            requester: request.requester
        )
    }

    /// The "creating…" row of a workspace made from `request`: under its parent, named as an agent asked.
    static func pending(for request: NewWorkspaceRequest) -> PendingWorkspace {
        PendingWorkspace(
            agent: request.agent,
            parent: request.parent,
            title: request.createdBy == .agent ? request.branchName : nil,
            createdBy: request.createdBy,
            requester: request.requester
        )
    }

    /// Keeps the task of a workspace whose claude starts with it, for when the agent starts.
    func holdTask(of request: NewWorkspaceRequest, for model: WorkspaceModel) {
        guard request.startsWithTask, request.agent == .claude, let task = request.task else { return }
        // The name the creator chose, which a fresh workspace's row also shows once its branch is read.
        agentTasks[PathKey.normalized(model.path)] = AgentTask(
            prompt: task,
            title: request.branchName ?? model.name,
            workspace: model
        )
    }
}
