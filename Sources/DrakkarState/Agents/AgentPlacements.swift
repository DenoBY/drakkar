import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization

/// Keeps this Mac's host told where the agent of each pane works: the host's registry answers which workspace an
/// agent's hooks and tools come from, so the window never works that out for it.
///
/// An agent's start carries its pane's placement itself; ``update(_:)`` places the rest, such as a shell pane whose
/// claude the shim starts, moves a pane that went to another workspace's tab and forgets one that closed. It tells the
/// host what only the window knows of an agent's turn too (``tell(_:of:)``), of the workspaces agents created
/// (``tell(setups:)``), of its dialogs and what it runs in its workspaces (``tell(dialogs:)``, ``tell(running:)``), and
/// starts the agents (``start(_:)``). The calls go out one by one in the order they were made:
/// a forget never overtakes the place before it, nor an exit the start after it, nor the end of a workspace's setup the
/// start of its agent.
final class AgentPlacements {
    private enum Call {
        case place(AgentPlacement)
        case forget(String)
        case turn(AgentTurnParams)
        case start(AgentStartParams, CheckedContinuation<TerminalLaunch, any Error>)
        case childSetup(AgentChildSetupParams)
        case workspaces(WorkspaceDialogsParams)
        case sent(SentMark)
    }

    /// The panes the host was told of, by agent id, with their workspaces.
    private var told: [String: AgentWorkspace?] = [:]
    /// The setups of the workspaces agents created the host was told of, by folder.
    private var toldSetups: [String: ChildSetupState] = [:]
    /// The workspaces whose setup the host did not take: told again, ready included.
    private var untoldSetups: Set<String> = []
    /// The dialogs and what runs in the workspaces the host was told of, `nil` before the first telling.
    private var toldWorkspaces: WorkspaceDialogsParams?
    /// What the window last gave to tell: a call the host did not take is told again from it.
    private var latest = Latest()
    /// The next telling again of what the host did not take, while one waits.
    private var retry: Task<Void, Never>?
    /// How long a call the host did not take waits before it is told again.
    let retryDelay: Duration
    private let calls: AsyncStream<Call>.Continuation
    private var sender: Task<Void, Never>?
    private let client: HostClient

    private static let log = DrakkarLog(.agents)

    /// What the window last gave.
    private struct Latest {
        var setups: [String: ChildSetupState]?
        var dialogs: [String: String] = [:]
        var running: [String: WorkspaceRunning] = [:]
    }

    init(client: HostClient, retryDelay: Duration = .seconds(1)) {
        let (stream, calls) = AsyncStream.makeStream(of: Call.self)
        self.calls = calls
        self.retryDelay = retryDelay
        self.client = client
        sender = Task { [weak self] in
            for await call in stream {
                if case .start(let params, let started) = call {
                    do {
                        started.resume(returning: try await client.call(.agentStart, params))
                    } catch {
                        started.resume(throwing: error)
                    }
                    continue
                }
                if case .sent(let mark) = call {
                    mark.reached()
                    continue
                }
                do {
                    try await Self.send(call, to: client)
                } catch {
                    Self.log.error("The host did not take what a pane told", error: error)
                    self?.untell(call)
                }
            }
        }
    }

    /// Tells the host what `call` says; a start goes its own way, with its answer.
    private static func send(_ call: Call, to client: HostClient) async throws {
        switch call {
        case .place(let placement): _ = try await client.call(.agentPlace, placement)
        case .forget(let agentID): _ = try await client.call(.agentForget, AgentForgetParams(agentID: agentID))
        case .turn(let told): _ = try await client.call(.agentTurn, told)
        case .childSetup(let told): _ = try await client.call(.agentChildSetup, told)
        case .workspaces(let told):
            try await HostWorkspaceDeletes(client: client).tell(dialogs: told.dialogs, running: told.running ?? [:])
        case .start, .sent: break
        }
    }

    isolated deinit {
        calls.finish()
        sender?.cancel()
        retry?.cancel()
    }

    /// Tells the host of the panes in `placements` whose workspace it does not know yet, and forgets the panes it
    /// was told of that are no longer among them.
    func update(_ placements: [AgentPlacement]) {
        var current: [String: AgentWorkspace?] = [:]
        for placement in placements { current[placement.agentID] = .some(placement.workspace) }
        for (agentID, workspace) in current where told[agentID] != .some(workspace) {
            calls.yield(.place(AgentPlacement(agentID: agentID, workspace: workspace)))
        }
        for agentID in told.keys where current[agentID] == nil {
            calls.yield(.forget(agentID))
        }
        told = current
    }

    /// Tells the host a fact about the turn of the agent in the pane `agentID` that only the window knows, such as
    /// the exit of its process, in order with the panes' placements.
    func tell(_ fact: AgentTurnFact, of agentID: String) {
        calls.yield(.turn(AgentTurnParams(agentID: agentID, fact: fact)))
    }

    /// Has the host start an agent in a terminal, after every call made before.
    ///
    /// - Returns: How the terminal runs it.
    /// - Throws: What the host answered, or `CancellationError` once the window's calls ended.
    func start(_ params: AgentStartParams) async throws -> TerminalLaunch {
        try await withCheckedThrowingContinuation { started in
            if case .terminated = calls.yield(.start(params, started)) { started.resume(throwing: CancellationError()) }
        }
    }

    /// Has the host run one of Drakkar's tools for the agent of a pane, after every placement made before: the host
    /// knows the caller only by where it placed its pane.
    ///
    /// The call goes in the caller's task, without holding the calls after it while the tool runs: a cancelled caller
    /// cancels it on the host too.
    ///
    /// - Returns: The host's answer.
    /// - Throws: What the host answered; `.cancelled` when the caller was cancelled before the call went out, or once
    ///   the window's calls ended.
    func tool(_ params: AgentToolParams) async throws(HostError) -> AgentToolAnswer {
        guard await reached(), !Task.isCancelled else { throw .cancelled }
        return try await client.agentTool(params)
    }

    /// Has the host list Drakkar's tools and instructions for the agent of a pane, after every placement made before:
    /// a pane placed a moment ago is listed.
    ///
    /// - Returns: The host's list.
    /// - Throws: What the host answered; `.cancelled` when the caller was cancelled before the call went out, or once
    ///   the window's calls ended.
    func toolList(_ params: AgentToolListParams) async throws(HostError) -> AgentToolList {
        guard await reached(), !Task.isCancelled else { throw .cancelled }
        return try await client.agentToolList(params)
    }

    /// Waits until every call made before has gone to the host, such as the dialogs the user just closed, which a
    /// Delete the host runs next reads.
    ///
    /// A cancelled caller stops waiting: its own call to the host fails cancelled next.
    func sent() async {
        _ = await reached()
    }

    /// Waits until every call made before has gone to the host, or the caller was cancelled.
    ///
    /// - Returns: `false` once the window's calls ended: none goes to the host any more.
    private func reached() async -> Bool {
        let mark = SentMark()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                mark.wait(continuation)
                if case .terminated = calls.yield(.sent(mark)) { mark.ended() }
            }
        } onCancel: {
            mark.reached()
        }
        return !mark.isEnded
    }

    /// Notes a placement an agent's start carried to the host.
    func started(_ placement: AgentPlacement) {
        told[placement.agentID] = .some(placement.workspace)
    }

    /// Forgets the pane `agentID` once more, after a start that may have reached the host after its forget did.
    func forgetAgain(_ agentID: String) {
        guard told[agentID] == nil else { return }
        calls.yield(.forget(agentID))
    }

    /// Tells the host of each workspace an agent created whose setup changed since: `setups` has those made ready or
    /// whose setup failed, by folder; one left out is ready, and its agent's start went out before.
    func tell(setups: [String: ChildSetupState]) {
        latest.setups = setups
        for (folder, setup) in setups.sorted(by: { $0.key < $1.key }) where toldSetups[folder] != setup {
            calls.yield(.childSetup(AgentChildSetupParams(workspace: folder, setup: setup)))
        }
        for folder in Set(toldSetups.keys).union(untoldSetups).sorted() where setups[folder] == nil {
            calls.yield(.childSetup(AgentChildSetupParams(workspace: folder, setup: nil)))
        }
        toldSetups = setups
        untoldSetups = []
    }

    /// Tells the host the workspaces the Review dialogs are open about, by normalized path with the dialog's name, when
    /// they changed since: a Delete it runs at an agent's end of turn keeps such a workspace.
    func tell(dialogs: [String: String]) {
        latest.dialogs = dialogs
        tellWorkspaces()
    }

    /// Tells the host what the window runs in its workspaces, by normalized path, when it changed since: the host's
    /// tools tell it as running, before the host hears of it and until the window saw it end.
    func tell(running: [String: WorkspaceRunning]) {
        latest.running = running
        tellWorkspaces()
    }

    /// Tells the host the dialogs and what runs in the workspaces as the window last gave them, when they changed.
    private func tellWorkspaces() {
        let workspaces = WorkspaceDialogsParams(dialogs: latest.dialogs, running: latest.running)
        guard toldWorkspaces != workspaces else { return }
        toldWorkspaces = workspaces
        calls.yield(.workspaces(workspaces))
    }

    /// Forgets what `call` told, which the host did not take: a placement goes out again with the next update, a setup
    /// after ``retryDelay``, from what the window last gave, unless an update told it before.
    private func untell(_ call: Call) {
        switch call {
        case .place(let placement):
            told[placement.agentID] = nil
            return
        case .childSetup(let params):
            toldSetups[params.workspace] = nil
            untoldSetups.insert(params.workspace)
        case .workspaces:
            toldWorkspaces = nil
            return
        case .forget, .turn, .start, .sent: return
        }
        guard retry == nil else { return }
        retry = Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            self?.tellAgain()
        }
    }

    /// Tells again what the host did not take.
    private func tellAgain() {
        retry = nil
        if let setups = latest.setups { tell(setups: setups) }
    }
}

extension AppStore {
    /// Tells this Mac's host of the panes it does not know where yet, and of the panes that closed.
    func placeAgents() {
        let inProjects = projects.flatMap { project in
            project.tabs.flatMap { tab in
                let workspace = project.agentWorkspace(of: tab)
                return tab.orderedPanes.map { AgentPlacement(agentID: $0.agentID, workspace: workspace) }
            }
        }
        let outside = panesOutsideTabs.map { AgentPlacement(agentID: $0.agentID, workspace: nil) }
        agentPlacements.update(inProjects + outside)
        serverAgents.placeServerAgents()
    }

    /// Tells this Mac's host a fact about the turn of the agent in `pane` that only the window knows, such as that its
    /// tab closed with its folder; the pane's own turn has it already, or needs it no more.
    func tellTurn(_ fact: AgentTurnFact, of pane: PaneModel) {
        serverAgents.placements(of: pane).tell(fact, of: pane.agentID)
    }

    /// The process of the agent in `pane` ended with `code`: its turn takes the exit, and the host is told.
    func agentExited(_ pane: PaneModel, code: Int32) {
        pane.noteExit(code: code)
        tellTurn(.exited(code: code), of: pane)
    }

    /// Where the agent of `pane` works: its tab's workspace, none outside a project.
    func agentPlacement(of pane: PaneModel) -> AgentPlacement {
        AgentPlacement(
            agentID: pane.agentID,
            workspace: owner(of: pane).map { project, tab in project.agentWorkspace(of: tab) }
        )
    }
}

extension ProjectStore {
    /// The workspace the agents of `tab` work in, as this Mac's host keeps it: the tab's own folder, which the host
    /// works out the agents' edit scope from, a gone workspace's too, and the folders its agents read beside it, whose
    /// files a flow's check on changed files compares.
    func agentWorkspace(of tab: TabModel) -> AgentWorkspace {
        let added = worktrees.additionalDirectories(of: tab).map { $0.path(percentEncoded: false) }
        return AgentWorkspace(
            project: project.root.path(percentEncoded: false),
            folder: tab.workspacePath.path(percentEncoded: false),
            id: workspace(of: tab).markerID?.uuidString,
            addedFolders: added.isEmpty ? nil : added,
            projectName: project.name
        )
    }
}

/// The point of the queue a ``AgentPlacements/sent()`` waits for: reached once its call is next, or given up once the
/// waiter is cancelled, whichever comes first.
private nonisolated final class SentMark: Sendable {
    private struct State {
        var waiter: CheckedContinuation<Void, Never>?
        var isReached = false
        var isEnded = false
    }

    private let state = Mutex(State())

    /// Whether the window's calls ended before the mark was reached.
    var isEnded: Bool { state.withLock { $0.isEnded } }

    func wait(_ continuation: CheckedContinuation<Void, Never>) {
        let reachedAlready = state.withLock { state in
            if !state.isReached { state.waiter = continuation }
            return state.isReached
        }
        if reachedAlready { continuation.resume() }
    }

    /// The window's calls ended: the mark is never reached.
    func ended() {
        state.withLock { $0.isEnded = true }
        reached()
    }

    func reached() {
        let waiter = state.withLock { state in
            state.isReached = true
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}
