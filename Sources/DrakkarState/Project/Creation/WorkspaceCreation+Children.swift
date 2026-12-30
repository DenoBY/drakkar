import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// Where a child workspace's branch starts.
package enum ChildWorkspaceBase: Sendable, Hashable {
    /// The parent's current branch.
    case parent
    /// The main checkout's branch.
    case main
    /// A branch or commit the agent named.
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
    /// The projects the child takes in a folder of several repositories, each with where its branch starts;
    /// empty in a single repository.
    package var projects: [ChildWorkspaceProject]
    /// The number of the backlog task the child is made for; it goes in progress there.
    package var backlogTask: Int?
    /// The agent the child starts: its creator's.
    package var agent: AgentKind
    package var model: String?
    /// The paired device that asked, ``PairedDevice/id``.
    package var device: String?

    package init(
        task: String,
        name: String,
        type: String? = nil,
        base: ChildWorkspaceBase = .parent,
        projects: [ChildWorkspaceProject] = [],
        backlogTask: Int? = nil,
        agent: AgentKind,
        model: String? = nil,
        device: String? = nil
    ) {
        self.task = task
        self.name = name
        self.type = type
        self.base = base
        self.projects = projects
        self.backlogTask = backlogTask
        self.agent = agent
        self.model = model
        self.device = device
    }
}

/// Why a child workspace was not made.
package enum ChildWorkspaceFailure: Error {
    /// Settings say agents may not create workspaces.
    case disabled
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
        case .parentGone: "The workspace this request came from is gone."
        case .nameTaken(let name, let conflict): conflict.message(for: name)
        case .creation(let failure): failure.message
        }
    }

    /// One sentence for the agent that asked, of a failure once the worktree at `folder` was added.
    @MainActor func messageAfterAdd(at folder: URL) -> String {
        guard case .creation(.refused(let error)) = self else { return message }
        return CreationFailureWords.failedAfterAdd(at: WorkspaceEnvironment.path(of: folder), cause: error.gitMessage)
    }
}

/// How far a new child workspace's agent has got.
package enum ChildWorkspaceStage: Sendable, Hashable {
    /// Its agent runs with the task sent.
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
    /// Where its agent was when the call returned.
    package let stage: ChildWorkspaceStage
}

/// How one ``ChildWorkspaceRequest`` ended.
package typealias ChildWorkspaceResult = Result<ChildWorkspace, ChildWorkspaceFailure>

/// A child workspace whose worktree is added while its files are copied and its setup runs; its row
/// and its agent come when that ends.
package struct AddedChild {
    /// The name it was asked for, its name in the tools.
    package let name: String
    package let branch: String
    package let path: URL
    /// True when its setup will wait for "Run this setup?".
    package let waitsForApproval: Bool
    var groupID: UUID?
}

/// An ``AddedChild`` with the project that makes it.
package struct AddedChildWorkspace {
    /// The project that makes it.
    package let project: ProjectStore
    // swiftlint:disable:previous whole_store_carried - carries the project that makes the child
    let child: AddedChild

    package var name: String { child.name }
    package var branch: String { child.branch }
    package var path: URL { child.path }
    package var waitsForApproval: Bool { child.waitsForApproval }
    var groupID: UUID? { child.groupID }
}

/// Hears how each request of
/// ``WorkspaceCreation/newChildWorkspaces(parent:requests:checksAgentSetting:notifies:asker:requester:observer:)``
/// gets on, before the whole batch ends.
package struct ChildCreationObserver: Sendable {
    /// The worktree of the request at the index is added; copy, setup and the agent follow.
    package var added: @MainActor @Sendable (Int, AddedChild) -> Void
    /// The request at the index ended; may be told more than once.
    package var finished: @MainActor @Sendable (Int, ChildWorkspaceResult) -> Void

    package init(
        added: @escaping @MainActor @Sendable (Int, AddedChild) -> Void,
        finished: @escaping @MainActor @Sendable (Int, ChildWorkspaceResult) -> Void
    ) {
        self.added = added
        self.finished = finished
    }
}

/// The first prompt a new workspace's agent gets, and the title of its tab.
struct AgentTask {
    var agent: AgentKind
    var prompt: String
    var model: String?
    var title: String
    /// The paired device that last set it going: once that is removed, the agent waits for the user.
    var device: String?
    /// The workspace made for the task: a later one at the same path must not start with it.
    let workspace: WorkspaceModel

    var start: AgentStart { .request(prompt: prompt) }
}

extension WorkspaceCreation {
    /// Creates a child workspace of `parent` for each request, all at once, each with an agent that
    /// starts on its task in a background tab.
    ///
    /// Each branch is `type/name`; a request whose name is taken, as a workspace's name or a branch here or
    /// by another request of the batch, fails without a workspace. The folders' `ws-N` go in the order of the
    /// requests. The markers keep the parent,
    /// its branch, the task and that an agent asked. Setups follow the usual approval: one "Run this
    /// setup?" for the whole batch, the agents starting after the answer.
    ///
    /// - Parameters:
    ///   - parent: The workspace whose agent asks, or the main checkout.
    ///   - requests: One per task.
    ///   - checksAgentSetting: False when the user asked, so the setting for agents doesn't apply.
    ///   - notifies: Tells the user "claude created N workspaces" unless they look at the asking tab.
    ///   - asker: The tab of the agent that asks, which the notice opens.
    ///   - requester: The agent that asks, kept in the markers: it waits for its children once its turn is over.
    ///   - observer: Hears of each request as its worktree is added and as it ends, before the batch ends.
    /// - Returns: One result per request, in the order given.
    package func newChildWorkspaces(
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        checksAgentSetting: Bool = true,
        notifies: Bool = true,
        asker: TabModel? = nil,
        requester: AgentRequester = AgentRequester(),
        observer: ChildCreationObserver? = nil
    ) async -> [ChildWorkspaceResult] {
        guard !checksAgentSetting || app?.settings.agentsCanCreateWorkspaces ?? true else {
            return requests.map { _ in .failure(.disabled) }
        }
        if case .multiRepo = model.repository {
            let caller = ChildBatchCaller(notifies: notifies, asker: asker, requester: requester, observer: observer)
            return await newGroupChildWorkspaces(parent: parent, requests: requests, caller: caller)
        }
        guard case .git(let hasCommits) = model.repository else {
            return requests.map { _ in .failure(.creation(.notARepository)) }
        }
        guard hasCommits else { return requests.map { _ in .failure(.creation(.needsFirstCommit)) } }
        var planned = requests.map { childRequest($0, parent: parent, requester: requester) }
        let root = model.project.root
        let branches = [root: await takenBranches(in: root)]
        // Re-check after await: the parent may have been deleted meanwhile.
        guard parent.isMain || model.workspaces.contains(where: { $0 === parent }) else {
            return requests.map { _ in .failure(.parentGone) }
        }
        let chosen = nameChildren(&planned, takenBranches: branches) { _ in [root] }
        reservedChildNames.formUnion(chosen)
        defer { reservedChildNames.subtract(chosen) }
        for (index, plan) in planned.enumerated() {
            if case .failure(let failure) = plan { observer?.finished(index, .failure(failure)) }
        }
        let results = await create(planned, observer: observer) { [self] request, turn in
            await createChild(request, turn: turn, observer: observer)
        }
        if notifies {
            delegate?.notifyCreated(results.compactMap { try? $0.get().name }, parent: parent, asker: asker)
        }
        return results
    }

    /// The creation request for one task, its name not yet checked against the taken ones.
    private func childRequest(
        _ request: ChildWorkspaceRequest,
        parent: WorkspaceModel,
        requester: AgentRequester
    ) -> Result<NewWorkspaceRequest, ChildWorkspaceFailure> {
        let main = model.main
        let parentBranch = parent.isMain ? main.branch : parent.branch
        let parentRef = parent.isMain ? main.branch ?? "HEAD" : delegate?.countBase(of: parent.path) ?? "HEAD"
        let base: String =
            switch request.base {
            case .parent: parentRef
            case .main: main.branch ?? "HEAD"
            case .ref(let ref): ref
            }
        return .success(
            NewWorkspaceRequest(
                branchType: ChildWorkspaceNaming.branchType(request.type, offered: app?.settings.branchTypes ?? []),
                branchName: ChildWorkspaceNaming.name(request.name, task: request.task),
                base: base,
                agent: request.agent,
                model: request.model,
                task: request.task,
                parent: parent.isMain ? nil : parent.path,
                parentBranch: parentBranch,
                createdBy: .agent,
                requester: requester,
                startsWithTask: true,
                backlogTask: request.backlogTask,
                device: request.device
            )
        )
    }

    /// Checks the name each planned request asks for, free in every project it goes to and among the batch;
    /// a request whose name is taken fails.
    ///
    /// Drakkar's tools take a workspace only by its name, so a taken one is refused rather than changed:
    /// the agent goes on calling its workspace by the name it asked for.
    ///
    /// - Parameters:
    ///   - planned: The requests; one whose name is taken becomes a failure.
    ///   - takenBranches: The branches each project has, by its root.
    ///   - roots: The projects a request goes to.
    /// - Returns: The names of the requests that go on, lowercased.
    func nameChildren(
        _ planned: inout [Result<NewWorkspaceRequest, ChildWorkspaceFailure>],
        takenBranches: [URL: Set<String>],
        roots: (NewWorkspaceRequest) -> [URL]
    ) -> Set<String> {
        var chosen: Set<String> = []
        for index in planned.indices {
            guard case .success(let request) = planned[index], let name = request.branchName else { continue }
            let branch = BranchName.compose(type: request.branchType, name: name)
            if let conflict = nameConflict(
                name,
                branch: branch,
                in: roots(request),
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
        let projects = roots.map { root in
            let creations = delegate?.creations(at: root)
            return ChildNameHolders(
                project: creations?.model.project.name ?? root.lastPathComponent,
                names: creations?.toolNames ?? [],
                branches: reservedBranches.union(takenBranches[root] ?? [])
            ) { self.trashedHolder(of: $0, in: root) }
        }
        return ChildWorkspaceNaming.conflict(name, branch: branch, chosen: chosen, in: projects)
    }

    /// The names Drakkar's tools give the project's workspaces and those being made, and the names chosen for
    /// children not reserved yet, lowercased.
    var toolNames: Set<String> {
        let listed = model.workspaces.map { delegate?.toolName(of: $0) ?? $0.name }
        return Set((listed + pending.map(ProjectStore.toolName(of:))).map { $0.lowercased() }).union(reservedChildNames)
    }

    /// The deleted workspace whose worktree of the project at `root`, waiting in the trash, holds `branch`.
    private func trashedHolder(of branch: String, in root: URL) -> TrashedBranchHolder? {
        guard let app, let held = app.trash.holding(branch: branch, in: root) else { return nil }
        let folder = held.group?.folder ?? held.record.original
        let names = app.preferencesApp.preferences(for: held.group?.root ?? root).workspaceNames
        let name = WorkspaceTitle.shown(
            renamed: names[PathKey.normalized(folder)],
            branch: branch,
            folderName: held.group?.name ?? held.record.name
        )
        return TrashedBranchHolder(workspace: name, undoLeft: held.undoLeft)
    }

    /// Creates the planned workspaces side by side, each through `child`, and tells `observer` of each as it
    /// ends.
    func create(
        _ planned: [Result<NewWorkspaceRequest, ChildWorkspaceFailure>],
        observer: ChildCreationObserver?,
        child: @escaping @MainActor @Sendable (NewWorkspaceRequest, NameTurn) async -> ChildWorkspaceResult
    ) async -> [ChildWorkspaceResult] {
        let turns = NameTurns()
        return await withTaskGroup(of: (Int, ChildWorkspaceResult).self) { group in
            for (index, plan) in planned.enumerated() {
                guard case .success(let request) = plan else {
                    turns.turn(index).pass()
                    continue
                }
                group.addTask { (index, await child(request, turns.turn(index))) }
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

    /// Creates one planned child through ``createWorkspace(_:turn:onAdded:)``.
    private func createChild(
        _ request: NewWorkspaceRequest,
        turn: NameTurn,
        observer: ChildCreationObserver?
    ) async -> ChildWorkspaceResult {
        let name = request.branchName
        let result: WorkspaceCreationResult
        if let observer {
            result = await createWorkspace(request, turn: turn) { [self] workspace in
                observer.added(turn.index, addedChild(workspace, name: name))
            }
        } else {
            result = await createWorkspace(request, turn: turn)
        }
        return result.map { child($0, request: request) }.mapError { .creation($0) }
    }

    /// What the caller learns of a child whose worktree was just added.
    private func addedChild(_ workspace: Workspace, name: String?) -> AddedChild {
        AddedChild(
            name: name ?? workspace.name,
            branch: workspace.branch ?? "",
            path: workspace.path,
            waitsForApproval: setups.setupNeedsApproval()
        )
    }

    private func child(_ workspace: WorkspaceModel, request: NewWorkspaceRequest) -> ChildWorkspace {
        ChildWorkspace(
            workspace: workspace,
            name: request.branchName ?? workspace.name,
            branch: workspace.branch ?? Self.branch(for: request) ?? "",
            stage: agentStage(of: workspace)
        )
    }

    /// Where the agent of a workspace made with a task is: waiting for the setup, stopped by it, or running.
    package func agentStage(of workspace: WorkspaceModel) -> ChildWorkspaceStage {
        if setups.waitsForApproval(workspace.path) { return .waitingForSetupApproval }
        switch setups.status(at: workspace.path) {
        case .failed: return .setupFailed
        case .stopped: return .setupStopped
        // In a workspace of several repositories the setups' coordinator knows of a failed project.
        default: return setups.group(at: workspace.path)?.phase == .failed ? .setupFailed : .agentStarted
        }
    }

    /// Forgets the start of the agent a new workspace waits for, as when the task it was made for is deleted.
    ///
    /// Its first prompt goes, and its place in "Run this setup?": no answer to the question starts its agent, and the
    /// agent Run again on a Setup failed strip starts gets no task.
    ///
    /// A question goes on for the other workspaces in it. An agent on its way, after a setup that runs or passed, is
    /// left alone: it is ended as it comes.
    func forgetAgentStart(at path: URL) {
        guard let workspace = delegate?.workspace(at: path), agentStage(of: workspace) != .agentStarted else { return }
        let key = PathKey.normalized(path)
        agentTasks[key] = nil
        guard setups.waitsForApproval(path) else { return }
        setups.forgetQuestions(of: key)
    }

    // MARK: - Rows being made

    /// The "creating…" row of a workspace made from `request`: under its parent as the list spells it, named as an
    /// agent asked.
    func pending(for request: NewWorkspaceRequest) -> PendingWorkspace {
        PendingWorkspace(
            agent: request.agent,
            parent: request.parent.map(listedSpelling),
            title: request.createdBy == .agent ? request.branchName : nil,
            createdBy: request.createdBy,
            requester: request.requester
        )
    }

    /// The workspaces being made with a name, under `workspace`; `nil` takes those whose parent is not listed.
    package func namedPending(under workspace: WorkspaceModel?) -> [PendingWorkspace] {
        let listed = Set(model.workspaces.map { PathKey.standard($0.path) })
        let key = workspace.map { PathKey.standard($0.path) }
        return pending.filter { pending in
            guard !pending.name.isEmpty else { return false }
            let parent = pending.parent.map(PathKey.standard)
            return key.map { parent == $0 } ?? parent.map { !listed.contains($0) } ?? true
        }
    }

    /// `folder` as the list of workspaces spells it when one of them is there, as given otherwise.
    private func listedSpelling(of folder: URL) -> URL {
        let key = PathKey.normalized(folder)
        return model.workspaces.first { PathKey.normalized($0.path) == key }?.path ?? folder
    }
}
