import DrakkarCore
import Foundation
import Observation

/// How the turn of an agent ended, as ``AppStore/endTurn(of:)`` decides it.
enum TurnOutcome {
    /// The agent is not done: it works or waits.
    case goesOn
    case done
    /// At the usage limit a workspace it created ran into.
    case limit
    /// In error: a workspace it created failed.
    case error
}

/// Which agents wait for the child workspaces they created with `create_workspaces`.
///
/// A child holds the agent its marker names while it is being created, its setup runs or waits for "Run
/// this setup?", or an agent in its tabs is busy, waiting for its own children included. The agent is
/// the pane with the marker's pane id, else the one on its session: after a relaunch the pane has a new
/// id and the resumed session the old one, or the one `/clear` or a fork moved the markers to
/// (``AppStore/followSession(of:from:)``). Children the user made, and those made before markers named
/// the agent, hold nobody; so do the agents' copies of subagents.
///
/// A child that holds no more ended in failure when its setup failed or its agent ended in error, an
/// agent that a failed child of its own released included.
@MainActor
struct WorkspaceHolds {
    /// The children of one agent: how many hold it, and those that hold it, those that ended in failure and
    /// those at the usage limit by ``Child/keys``.
    struct Agent {
        var count = 0
        var holding: Set<String> = []
        var failed: Set<String> = []
        var limited: [String: UsageLimit] = [:]
        /// The names of the children that hold it, as Drakkar's tools give them.
        var names: [String] = []
    }

    /// One child workspace an agent created, whether or not that agent's pane is open.
    struct ChildState {
        /// The key of its folder name under its project's root.
        let key: String
        /// Its name as Drakkar's tools give it.
        let name: String
        let project: ProjectStore
        /// `nil` while it is being created.
        let workspace: WorkspaceModel?
        /// True while it is made ready or an agent in its tabs is busy: while it would hold its agent.
        let isBusy: Bool
        /// True while it is created, its setup runs or waits for "Run this setup?".
        let isPreparing: Bool
        /// True when its setup failed or its agent ended in failure.
        let failed: Bool
        let setupFailed: Bool
        /// The agent panes of its tabs.
        let agents: [PaneModel]
    }

    /// What one count reads: each agent's children by its pane's id, an agent without children left out,
    /// and every child of an agent.
    struct Reading {
        var agents: [UUID: Agent] = [:]
        var children: [ChildState] = []
    }

    /// One child workspace of an agent.
    private struct Child {
        /// Its folder name, and its link's name, under its project's root: the same as its "creating…" entry
        /// had once named, so a child whose setup failed as it was created matches the entry that held.
        let keys: Set<String>
        /// The key of its folder name, which names it among the keys.
        let key: String
        let name: String
        let project: ProjectStore
        let workspace: WorkspaceModel?
        /// True while it is created, its setup runs or waits for "Run this setup?".
        let isPreparing: Bool
        let setupFailed: Bool
        /// The agent panes of its tabs.
        let agents: [PaneModel]
    }

    /// The children of each agent, by its pane's id.
    private var children: [UUID: [Child]] = [:]
    /// Every child, whether its agent's pane is open or not.
    private var all: [Child] = []
    /// The children that hold each agent, by its pane's id, as counted so far.
    private var counted: [UUID: [Child]] = [:]
    /// Agents being counted: a child that names its own ancestor does not hold it twice over.
    private var counting: Set<UUID> = []

    /// Reads the children of each agent of `projects`, the projects open in Drakkar, by its pane's id, and
    /// every child an agent created there, whose end makes its report (``AppStore/takeReports(of:)``).
    static func read(in projects: [ProjectStore]) -> Reading {
        var holds = WorkspaceHolds(projects: projects)
        var reading = Reading()
        for id in holds.children.keys {
            let holding = holds.holding(id)
            reading.agents[id] = Agent(
                count: holding.count,
                holding: Set(holding.flatMap(\.keys)),
                failed: holds.failed(of: id),
                limited: holds.limited(of: id),
                names: holding.map(\.name)
            )
        }
        for child in holds.all {
            let isBusy = child.isPreparing || child.agents.contains { holds.isBusy($0) }
            let failed = child.setupFailed || child.agents.contains { holds.endedInFailure($0) }
            reading.children.append(
                ChildState(
                    key: child.key,
                    name: child.name,
                    project: child.project,
                    workspace: child.workspace,
                    isBusy: isBusy,
                    isPreparing: child.isPreparing,
                    failed: failed,
                    setupFailed: child.setupFailed,
                    agents: child.agents
                )
            )
        }
        return reading
    }

    /// The key of the child named `folder` under `root`, a normalized project root.
    static func key(root: String, folder: String) -> String {
        "\(root)/\(folder)"
    }

    /// The open agent pane that `requester` names: the pane with its pane id, else the one on its session.
    ///
    /// - Parameters:
    ///   - requester: What a child's marker says of the agent that asked for it.
    ///   - agents: The open agent panes.
    ///   - starting: A pane starting on a session the panes may not show yet, with that session.
    /// - Returns: `nil` when no open pane is that agent.
    static func pane(
        of requester: AgentRequester,
        among agents: [PaneModel],
        starting: (pane: PaneModel, session: String)? = nil
    ) -> PaneModel? {
        if let id = requester.pane, let pane = agents.first(where: { $0.agentID == id }) { return pane }
        guard let session = requester.session else { return nil }
        if let starting, starting.session == session { return starting.pane }
        return agents.first { $0.sessionID == session }
    }

    /// Reads the children of the agents in `projects`.
    private init(projects: [ProjectStore]) {
        let agents = projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter {
            $0.kind.isAgent && $0.retirement == nil
        }
        // Read under the count's tracking: the end of an awaited wake releases the agent (`take`).
        for agent in agents { _ = agent.awaitedReportWake }
        let byPane = Dictionary(agents.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        let bySession = Dictionary(
            agents.compactMap { pane in pane.sessionID.map { ($0, pane) } },
            uniquingKeysWith: { first, _ in first }
        )
        func holder(of requester: AgentRequester) -> PaneModel? {
            requester.pane.flatMap { byPane[$0] } ?? requester.session.flatMap { bySession[$0] }
        }
        for project in projects {
            let root = PathKey.normalized(project.project.root)
            for pending in project.creatingWorkspaces where pending.createdBy == .agent {
                // Not named yet: the next free `ws-N` has not come back.
                let key = pending.name.isEmpty ? pending.id.uuidString : Self.key(root: root, folder: pending.name)
                let child = Child(
                    keys: [key],
                    key: key,
                    name: ProjectStore.toolName(of: pending),
                    project: project,
                    workspace: nil,
                    isPreparing: true,
                    setupFailed: false,
                    agents: []
                )
                all.append(child)
                guard let holder = holder(of: pending.requester) else { continue }
                children[holder.id, default: []].append(child)
            }
            for workspace in project.workspaces where workspace.createdBy == .agent {
                // Its "creating…" entry above holds already.
                guard !project.isBeingCreated(workspace) else { continue }
                let isPreparing =
                    project.runningSetups[PathKey.normalized(workspace.path)] != nil
                    || project.waitsForApproval(workspace.path)
                    || project.groupSetup(at: workspace.path)?.phase == .running
                let setupFailed = project.agentStage(of: workspace) == .setupFailed
                let agents = project.tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind.isAgent }
                let child = Child(
                    keys: [Self.key(root: root, folder: workspace.folderName)],
                    key: Self.key(root: root, folder: workspace.folderName),
                    name: project.toolName(of: workspace),
                    project: project,
                    workspace: workspace,
                    isPreparing: isPreparing,
                    setupFailed: setupFailed,
                    agents: agents
                )
                all.append(child)
                guard let holder = holder(of: workspace.requester) else { continue }
                children[holder.id, default: []].append(child)
            }
        }
    }

    private mutating func holding(_ id: UUID) -> [Child] {
        if let known = counted[id] { return known }
        guard counting.insert(id).inserted else { return [] }
        defer { counting.remove(id) }
        var holding: [Child] = []
        for child in children[id] ?? [] where child.isPreparing || child.agents.contains(where: { isBusy($0) }) {
            holding.append(child)
        }
        counted[id] = holding
        return holding
    }

    /// The children of agent `id` that hold it no more and ended in failure.
    private mutating func failed(of id: UUID) -> Set<String> {
        let holding = Set(holding(id).flatMap(\.keys))
        var failed: Set<String> = []
        for child in children[id] ?? [] where holding.isDisjoint(with: child.keys) {
            if child.setupFailed || child.agents.contains(where: { endedInFailure($0) }) {
                failed.formUnion(child.keys)
            }
        }
        return failed
    }

    /// The children of agent `id` that hold it no more because their agent is at the usage limit, with it.
    private mutating func limited(of id: UUID) -> [String: UsageLimit] {
        let holding = Set(holding(id).flatMap(\.keys))
        var limited: [String: UsageLimit] = [:]
        for child in children[id] ?? [] where holding.isDisjoint(with: child.keys) {
            guard let latest = UsageLimit.latest(child.agents.compactMap { UsageLimit(of: $0) }) else { continue }
            for key in child.keys { limited[key] = latest }
        }
        return limited
    }

    /// True when `pane` is busy, its own children holding it counted.
    private mutating func isBusy(_ pane: PaneModel) -> Bool {
        let own = pane.ownDisplayStatus
        if own == .idle, pane.idleSettle != nil { return true }
        guard own == .done else { return own.isBusy }
        // Its last workspace let it go just now: the reports wake it, or the count releases it first.
        guard pane.wakesForReports else { return false }
        return !holding(pane.id).isEmpty || pane.holdingWorkspaces > 0 || pane.awaitedReportWake != nil
    }

    /// True when the agent of `pane` ended in error, or is done and about to be: the release by a failed
    /// child that this count brings is taken after it.
    private mutating func endedInFailure(_ pane: PaneModel) -> Bool {
        let own = pane.ownDisplayStatus
        if own == .error { return true }
        guard own == .done, holding(pane.id).isEmpty, !pane.heldInWait.isEmpty, counting.insert(pane.id).inserted
        else { return false }
        defer { counting.remove(pane.id) }
        return !pane.heldInWait.isDisjoint(with: failed(of: pane.id))
    }
}

extension AppStore {
    /// Keeps each agent's count of the workspaces it created that still work, again whenever what the
    /// count reads changes: an agent's status, a tab, a creation, a setup or the workspaces of a project.
    func watchWorkspaceHolds() {
        // Counted inside the tracking: the statuses the count reads must be tracked too.
        let reading = withObservationTracking {
            WorkspaceHolds.read(in: projects)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchWorkspaceHolds() }
        }
        // Reports first: one on its way to an agent keeps the release below from making it done.
        let failed = takeReports(of: reading.children, holds: reading.agents)
        take(reading.agents, failed: failed)
    }

    /// Gives each pane its count; an agent no child holds any more is done, an error when a child that held
    /// it ended in failure, or at the usage limit when one ran into it (``endTurn(of:)``), with a ring on its tab
    /// when the user did not see it but no notice: each child told of its own end.
    ///
    /// An agent that still waits for its own background work, or still works, then keeps the failure or the limit
    /// for the end of its turn.
    ///
    /// - Parameters:
    ///   - agents: Each agent's children by its pane's id, as just counted.
    ///   - failed: The keys of the children whose agent just ended its work in failure: an exit, unlike an
    ///     error, does not tell a failure from a quit after the work was done.
    private func take(_ agents: [UUID: WorkspaceHolds.Agent], failed: Set<String>) {
        for project in projects {
            for tab in project.tabs {
                for pane in tab.orderedPanes {
                    let agent = agents[pane.id]
                    let count = agent?.count ?? 0
                    let names = agent?.names ?? []
                    if pane.holdingNames != names { pane.holdingNames = names }
                    pane.heldInWait.formUnion(agent?.holding ?? [])
                    guard pane.holdingWorkspaces != count else { continue }
                    guard count == 0 else {
                        if pane.holdingWorkspaces == 0 { dropFalseDone(of: pane, in: tab, of: project) }
                        pane.reportWakeLapsed = false
                        pane.holdingWorkspaces = count
                        continue
                    }
                    let childFailed = !pane.heldInWait.isDisjoint(with: (agent?.failed ?? []).union(failed))
                    let childLimit = UsageLimit.latest(pane.heldInWait.compactMap { agent?.limited[$0] })
                    release(pane, in: tab, of: project, childFailed: childFailed, childLimit: childLimit)
                }
            }
        }
    }

    /// Takes off the done ring of the agent in `pane`, held again just now, if it wrote nothing since `tab` was seen.
    ///
    /// Only the end of a wait rang then, such as a workspace done for a moment while its background work handed
    /// back a result. A ring over an answer stays.
    private func dropFalseDone(of pane: PaneModel, in tab: TabModel, of project: ProjectStore) {
        guard !pane.answeredSinceSeen, pane.wakesForReports, project.unseenEvent(of: tab) == .done else { return }
        project.forgetUnseen(of: tab, from: pane)
    }

    /// Lets the agent in `pane` go, in `tab` of `project`: no workspace it created holds it any more; `childFailed`
    /// when one that held it in this wait ended in failure, `childLimit` the usage limit those that ran into one
    /// are at.
    private func release(
        _ pane: PaneModel,
        in tab: TabModel,
        of project: ProjectStore,
        childFailed: Bool,
        childLimit: UsageLimit?
    ) {
        // The account's limit stops the agent too, whether it waits for them or still works: the end of its turn
        // takes it, or the limit is over by then.
        if let childLimit { pane.childLimitInTurn = childLimit.later(than: pane.childLimitInTurn) }
        // Its last workspaces' reports are about to wake it: it waits until the wake turns it working, or until
        // it ends without one. A failure among them ends the woken turn in error.
        if pane.awaitedReportWake != nil {
            if childFailed { pane.childFailedInTurn = true }
            return
        }
        let before = pane.displayStatus
        pane.reportWakeLapsed = false
        pane.holdingWorkspaces = 0
        pane.heldInWait = []
        guard before.isWaiting else { return }
        if childFailed { pane.childFailedInTurn = true }
        guard pane.displayStatus == .done else { return }
        let outcome = endTurn(of: pane)
        pane.lastActivity = Date()
        noteUnseen(of: pane, in: tab, of: project, from: before)
        // An agent's child that stopped waiting may be merged into its parent already.
        project.scheduleMergeChecks(after: [project.workspace(of: tab)])
        endDeferredDelete(of: pane, in: project, turnFailed: outcome == .error)
    }

    /// Ends the turn of the agent in `pane`, done just now: in error instead when a workspace that held it in
    /// this turn failed, else at the usage limit when one ran into it and the limit is not over; the next prompt
    /// clears either as any other.
    ///
    /// Every end of a turn asks: the last workspace's release, the agent's Stop after it took up its
    /// background work, the end of that work while it did not.
    ///
    /// - Returns: How the turn ended; ``TurnOutcome/goesOn`` when the agent is not done.
    func endTurn(of pane: PaneModel) -> TurnOutcome {
        guard pane.displayStatus == .done else { return .goesOn }
        let failed = pane.childFailedInTurn
        let limit = pane.childLimitInTurn
        pane.childFailedInTurn = false
        pane.childLimitInTurn = nil
        if failed {
            pane.status = .error
            return .error
        }
        // A limit whose time passed in the turn is over: the agent goes on as done.
        guard let limit, limit.resetsAt.map({ $0 > now() }) ?? true else { return .done }
        pane.status = limit.status
        scheduleLimitReset(of: pane)
        return .limit
    }

    /// Runs the Delete the agent in `pane` deferred to the end of its turn, which just ended, or drops it
    /// when ``endTurn(of:)`` made that end an error: the agent's task is not finished, and the workspace it
    /// merged stays for the user.
    ///
    /// The drop happens at once, with the error it follows: no one sees the agent in error with its
    /// deletion still waiting.
    func endDeferredDelete(of pane: PaneModel, in project: ProjectStore, turnFailed: Bool) {
        guard let review = project.review, review.deferredDeletes[pane.agentID] != nil else { return }
        if turnFailed {
            review.dropDeferredDelete(of: pane.agentID)
        } else {
            let agentID = pane.agentID
            Task { await review.runDeferredDelete(afterTurnOf: agentID) }
        }
    }

    /// Moves the workspaces the agent in `pane` created, and the backlog tasks it works on, onto its new session.
    ///
    /// `/clear`, `/resume` or a fork of a session that runs elsewhere started it in the pane instead of
    /// `old`: after a relaunch the pane has a new id, and only the session it resumes finds the agent its
    /// children hold. A workspace
    /// still being created follows once it is made (``ProjectStore/followRequesterSession(of:)``).
    ///
    /// A child already moved to this pane's id follows it whatever its session; one on `old` follows
    /// unless another agent is on `old` too, or its marker's pane is still open.
    func followSession(of pane: PaneModel, from old: String) {
        guard let session = pane.sessionID, session != old else { return }
        // It creates no workspaces and has no backlog: only its history follows.
        if pane === scratch.pane {
            scratch.followSession(of: pane)
            return
        }
        // It creates no workspaces and has no backlog either, and its item names the pane, not the session.
        if inboxPanes.item(of: pane) != nil { return }
        let agents = projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter {
            $0.kind.isAgent && $0.retirement == nil
        }
        let sharesOld = agents.contains { $0 !== pane && $0.sessionID == old }
        for project in projects {
            project.recordWorkspaceEvent(.sessionMoved(pane: pane.id, from: sharesOld ? nil : old, to: session))
            for workspace in project.workspaces where workspace.createdBy == .agent {
                let named = workspace.requester
                let follows =
                    named.pane == pane.agentID
                    || (named.session == old && !sharesOld && !agents.contains { $0.agentID == named.pane })
                guard follows, named != AgentRequester(pane: pane.agentID, session: session) else { continue }
                project.setRequester(of: workspace, pane: pane.agentID, session: session)
            }
        }
    }
}

extension ProjectStore {
    /// Moves `workspace`, an agent's child just made, onto the session its agent is on now: its marker names
    /// the one the agent asked on, and `/clear` or a fork may have started another while it was created.
    func followRequesterSession(of workspace: WorkspaceModel) {
        let named = workspace.requester
        let agents = app?.projects.flatMap(\.tabs).flatMap(\.orderedPanes) ?? tabs.flatMap(\.orderedPanes)
        guard workspace.createdBy == .agent, let paneID = named.pane,
            let agent = agents.first(where: { $0.agentID == paneID && $0.kind.isAgent && $0.retirement == nil }),
            let session = agent.sessionID, session != named.session
        else { return }
        setRequester(of: workspace, pane: paneID, session: session)
    }

    /// Names the agent in pane `pane` on session `session` as the one that asked for `workspace`, in the
    /// model and in its marker; a marker that cannot be written costs only the wait after a relaunch, and
    /// is logged.
    func setRequester(of workspace: WorkspaceModel, pane: String, session: String) {
        // A git refresh that read the old marker would name the old session again.
        workspaceGeneration += 1
        workspace.requester = AgentRequester(pane: pane, session: session)
        Task {
            do {
                try await services.worktrees.setRequester(paneID: pane, sessionID: session, of: workspace.path)
            } catch {
                Self.log.error("Writing a marker's requester failed: \(String(describing: error), privacy: .private)")
            }
            // A list read during the write holds the old marker.
            workspaceGeneration += 1
        }
    }
}
