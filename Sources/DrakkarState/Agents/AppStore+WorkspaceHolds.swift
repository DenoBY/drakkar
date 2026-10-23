import DrakkarCore
import Foundation
import Observation

/// Which agents wait for the child workspaces they created with `create_workspaces`.
///
/// A child holds the agent its marker names while it is being created, its setup runs or waits for "Run
/// this setup?", or a claude in its tabs is busy, waiting for its own children included. The agent is
/// the pane with the marker's pane id, else the one on its session: after a relaunch the pane has a new
/// id and the resumed session the old one, or the one `/clear` or a fork moved the markers to
/// (``AppStore/followSession(of:from:)``). Children the user made, and those made before markers named
/// the agent, hold nobody; so do the agents' copies of subagents.
@MainActor
struct WorkspaceHolds {
    /// One child workspace of an agent.
    private struct Child {
        /// True while it is created, its setup runs or waits for "Run this setup?".
        let isPreparing: Bool
        /// The claude panes of its tabs.
        let agents: [PaneModel]
    }

    /// The children of each agent, by its pane's id.
    private var children: [UUID: [Child]] = [:]
    /// How many children hold each agent, by its pane's id, as counted so far.
    private var counted: [UUID: Int] = [:]
    /// Agents being counted: a child that names its own ancestor does not hold it twice over.
    private var counting: Set<UUID> = []

    /// Counts the children that hold each agent of `projects`, the projects open in Drakkar, by its pane's
    /// id; an agent no child holds is left out.
    static func counts(in projects: [ProjectStore]) -> [UUID: Int] {
        var holds = WorkspaceHolds(projects: projects)
        var counts: [UUID: Int] = [:]
        for id in holds.children.keys {
            let count = holds.count(of: id)
            if count > 0 { counts[id] = count }
        }
        return counts
    }

    /// Reads the children of the agents in `projects`.
    private init(projects: [ProjectStore]) {
        let agents = projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter {
            $0.kind == .claude && $0.retirement == nil
        }
        let byPane = Dictionary(agents.map { ($0.agentID, $0) }, uniquingKeysWith: { first, _ in first })
        let bySession = Dictionary(
            agents.compactMap { pane in pane.sessionID.map { ($0, pane) } },
            uniquingKeysWith: { first, _ in first }
        )
        func holder(of requester: AgentRequester) -> PaneModel? {
            requester.pane.flatMap { byPane[$0] } ?? requester.session.flatMap { bySession[$0] }
        }
        for project in projects {
            for pending in project.creatingWorkspaces where pending.createdBy == .agent {
                guard let holder = holder(of: pending.requester) else { continue }
                children[holder.id, default: []].append(Child(isPreparing: true, agents: []))
            }
            for workspace in project.workspaces where workspace.createdBy == .agent {
                // Its "creating…" entry above holds already.
                guard !project.isBeingCreated(workspace), let holder = holder(of: workspace.requester) else { continue }
                let isPreparing =
                    project.runningSetups[PathKey.normalized(workspace.path)] != nil
                    || project.waitsForApproval(workspace.path)
                let agents = project.tabs(for: workspace).flatMap(\.orderedPanes).filter { $0.kind == .claude }
                children[holder.id, default: []].append(Child(isPreparing: isPreparing, agents: agents))
            }
        }
    }

    private mutating func count(of id: UUID) -> Int {
        if let known = counted[id] { return known }
        guard counting.insert(id).inserted else { return 0 }
        defer { counting.remove(id) }
        var count = 0
        for child in children[id] ?? [] where child.isPreparing || child.agents.contains(where: { isBusy($0) }) {
            count += 1
        }
        counted[id] = count
        return count
    }

    /// True when `pane` is busy, its own children holding it counted.
    private mutating func isBusy(_ pane: PaneModel) -> Bool {
        let own = pane.ownDisplayStatus
        return own.isBusy || (own == .done && count(of: pane.id) > 0)
    }
}

extension AppStore {
    /// Keeps each agent's count of the workspaces it created that still work, again whenever what the
    /// count reads changes: an agent's status, a tab, a creation, a setup or the workspaces of a project.
    func watchWorkspaceHolds() {
        // Counted inside the tracking: the statuses the count reads must be tracked too.
        let counts = withObservationTracking {
            WorkspaceHolds.counts(in: projects)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchWorkspaceHolds() }
        }
        take(counts)
    }

    /// Gives each pane its count; an agent no child holds any more is done, with a ring on its tab when the
    /// user did not see it but no notice: each child told of its own end.
    private func take(_ counts: [UUID: Int]) {
        for project in projects {
            for tab in project.tabs {
                for pane in tab.orderedPanes where pane.holdingWorkspaces != counts[pane.id] ?? 0 {
                    let before = pane.displayStatus
                    pane.holdingWorkspaces = counts[pane.id] ?? 0
                    guard before.isWaiting, pane.displayStatus == .done else { continue }
                    pane.lastActivity = Date()
                    noteUnseen(of: pane, in: tab, of: project, from: before)
                    // An agent's child that stopped waiting may be merged into its parent already.
                    project.scheduleMergeChecks(after: [project.workspace(of: tab)])
                    if let review = project.review, review.deferredDeletes[pane.agentID] != nil {
                        Task { await review.runDeferredDelete(afterTurnOf: pane.agentID) }
                    }
                }
            }
        }
    }

    /// Moves the workspaces the agent in `pane` created onto its new session.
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
        let agents = projects.flatMap(\.tabs).flatMap(\.orderedPanes).filter {
            $0.kind == .claude && $0.retirement == nil
        }
        let sharesOld = agents.contains { $0 !== pane && $0.sessionID == old }
        for project in projects {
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
            let agent = agents.first(where: { $0.agentID == paneID && $0.kind == .claude && $0.retirement == nil }),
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
