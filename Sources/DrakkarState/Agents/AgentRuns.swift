import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// What this Mac's agents need from the app: where their panes are, the clock and a save once the panes changed.
@MainActor
protocol AgentRunsDelegate: AnyObject {
    var panesOutsideTabs: [PaneModel] { get }
    var now: () -> Date { get }
    func place(ofAgent agentID: String) -> AppStore.AgentPlace?
    func owner(of pane: PaneModel) -> (ProjectStore, TabModel)?
    func scheduleSave()
}

/// The agents of this Mac's panes, Scratch's and the Inbox's: their starts, what their hosts tell of them, their turns
/// and usage, and the subagents they run.
@Observable
package final class AgentRuns {
    /// True while a host's notice from before the window followed it is taken: it rings no dot.
    @ObservationIgnored var takesEarlierNotice = false
    /// Where each host's earlier notices end: the first following of the host in this run sets it, later clients of
    /// the host keep it.
    @ObservationIgnored var agentNoticesSince: [HostID: AgentNoticesSince] = [:]
    /// Processes of agents whose panes Drakkar closed, with the session each ran, while the registry still lists
    /// them: a pid that comes back on another session is another process.
    @ObservationIgnored var stoppedAgents: [Int32: String] = [:]
    /// How a resume waits for the processes of ``stoppedAgents`` on its session to be gone.
    @ObservationIgnored var stoppedAgentWait = StoppedAgentWait()
    /// What the hooks told about subagents and sessions this run, so Drakkar never removes the copy
    /// of a subagent that may still work in it.
    @ObservationIgnored var subagentActivity: SubagentActivity
    /// Counts the changes of ``subagentActivity``: the copies' rows read it with this, so a subagent's
    /// start, stop or ended session shows.
    var subagentRuns = 0
    /// How often the processes that keep agents' copies and external worktrees busy are checked for
    /// having exited (``ProjectStore/refreshBusy(workRead:)``).
    @ObservationIgnored var busyProcessCheckInterval = Duration.seconds(5)
    /// The subscription limits as the agents of each kind last told them: they are the account's, and an agent without
    /// updates of its own, such as the Scratch one, goes by them.
    var limits = AccountLimits()
    /// The terminals of this Mac's panes, which tell who may have a pane's secrets.
    @ObservationIgnored package weak var paneTerminals: (any PaneTerminals)?
    /// Tells this Mac's host where the agent of each pane works.
    let agentPlacements: AgentPlacements
    let services: StoreServices
    let machines: MachineStore
    let appSettings: AppSettings
    let flows: FlowsStore
    let connections: ConnectionsStore
    let scratch: ScratchStore
    let inbox: InboxStore
    let inboxPanes: InboxPanes
    /// The launchers new agents start with.
    let hookListening: HookListening
    let hostNotices: HostNoticeRelay
    /// The agents of servers' places, whose sessions and placements are the servers'.
    let serverAgents: ServerAgents
    /// The open projects, and whether the user sees a tab.
    let appWindows: AppWindows
    /// The app, which knows the panes' places.
    @ObservationIgnored weak var delegate: (any AgentRunsDelegate)?

    init(
        services: StoreServices,
        machines: MachineStore,
        appSettings: AppSettings,
        flows: FlowsStore,
        connections: ConnectionsStore,
        scratch: ScratchStore,
        inbox: InboxStore,
        inboxPanes: InboxPanes,
        hookListening: HookListening,
        hostNotices: HostNoticeRelay,
        serverAgents: ServerAgents,
        agentPlacements: AgentPlacements,
        appWindows: AppWindows
    ) {
        self.services = services
        self.machines = machines
        self.appSettings = appSettings
        self.flows = flows
        self.connections = connections
        self.scratch = scratch
        self.inbox = inbox
        self.inboxPanes = inboxPanes
        self.hookListening = hookListening
        self.hostNotices = hostNotices
        self.serverAgents = serverAgents
        self.agentPlacements = agentPlacements
        self.appWindows = appWindows
        subagentActivity = SubagentActivity(copyNames: services.agents.subagentCopyNames)
    }

    var settings: Settings { appSettings.settings }
    var panesOutsideTabs: [PaneModel] { delegate?.panesOutsideTabs ?? [] }

    func now() -> Date {
        delegate?.now() ?? Date()
    }

    func scheduleSave() {
        delegate?.scheduleSave()
    }
}

extension AgentRuns {
    /// Follows what the host `host` tells of its agents, into the panes that run them.
    func followAgents(of host: HostID, client: HostClient) -> Task<Void, Never> {
        let since = agentNoticesSince[host] ?? AgentNoticesSince()
        agentNoticesSince[host] = since
        let notices = client.agentNotices(of: host, since: since)
        let own = client.connectionID.uuidString
        return Task { [weak self] in
            var following = AgentFollowing(own: own)
            for await delivery in notices { self?.take(delivery, following: &following) }
        }
    }

    /// Takes one delivery of a host's `agents` topic into the panes that run its agents.
    func take(_ delivery: AgentNoticeDelivery, following: inout AgentFollowing) {
        switch delivery {
        case .notice(let notice):
            if let agentID = notice.agentID, following.workingAcross.remove(agentID) != nil {
                workGoesOn(ofAgent: agentID)
            }
            take(notice, own: following.own)
        case .earlier(let notice):
            let leftAtWork = takeEarlier(notice, own: following.own)
            if let agentID = notice.agentID {
                if leftAtWork {
                    following.workingAcross.insert(agentID)
                } else {
                    following.workingAcross.remove(agentID)
                }
            }
        case .snapshot(let records): adoptAgentRecords(records)
        case .trouble(let trouble, let error?):
            Self.hookLog.error("An agent's hooks are in trouble", logged: error, context: trouble)
        case .trouble(let trouble, nil):
            Self.hookLog.error("An agent's hooks are in trouble", detail: trouble)
        }
    }

    private static let hookLog = DrakkarLog(.hooks)

    /// Takes what a host told of one of its agents; a fact the window's own connection `own` told, its pane has
    /// already.
    private func take(_ notice: AgentNotice, own: String) {
        switch notice {
        case .event(let event): handle(event)
        case .usage(let agentID, let agent, let usage): noteUsage(usage, by: agent, ofAgent: agentID)
        case .turn(let agentID, .exited, nil) where runningAgent(agentID)?.pane.command != nil:
            // The pane sees its terminal end itself, and knows the code.
            break
        case .turn(let agentID, let fact, let origin) where origin != own: take(fact, ofAgent: agentID)
        case .turn: break
        case .caution(let agentID, let caution): runningAgent(agentID)?.pane.launch.caution = caution
        case .flowRefusals(let agentID, let refusals): noteFlowRefusals(refusals, ofAgent: agentID)
        case .titled(let agentID, let session, let title):
            guard let pane = runningAgent(agentID)?.pane, pane.sessionID == session else { return }
            pane.names.take(title)
        case .gone: break
        }
    }

    private func noteFlowRefusals(_ refusals: [FlowRefusal], ofAgent agentID: String) {
        guard let agent = runningAgent(agentID), let project = agent.place?.project else { return }
        flows.take(refusals, of: agent.pane.kind, inProject: project.project.root)
    }

    /// Takes a notice the host told before the window followed it, such as what a server's agent did while the app
    /// was closed: it brings the agent's turn up to date as old news, ringing no dot, and a restored agent stays quiet
    /// through it, as one of this Mac stays until it works again.
    ///
    /// - Returns: True when the notice left a quiet agent at work: its work goes on across the restore.
    private func takeEarlier(_ notice: AgentNotice, own: String) -> Bool {
        let pane = notice.agentID.flatMap { runningAgent($0)?.pane }
        let wasQuiet = pane?.isQuietAfterRestore == true
        takesEarlierNotice = true
        take(notice, own: own)
        takesEarlierNotice = false
        guard let pane, wasQuiet else { return false }
        pane.isQuietAfterRestore = true
        return UnseenEvents.isWork(pane.displayStatus)
    }

    /// Ends the quiet of a restored agent whose work went on across the restore, once its host tells of it as it
    /// happens: the end of that work is news.
    private func workGoesOn(ofAgent agentID: String) {
        guard let pane = runningAgent(agentID)?.pane, UnseenEvents.isWork(pane.displayStatus) else { return }
        pane.isQuietAfterRestore = false
    }

    /// Takes the status, hold and usage the host last knew of each agent in a pane, for the notices its journal no
    /// longer holds: an agent whose status changed meanwhile would otherwise stay as it was.
    ///
    /// A record of a session the pane no longer runs, or of a pane whose process ended, changes no status.
    func adoptAgentRecords(_ records: [AgentRecord]) {
        for record in records {
            guard let agentID = record.agentID, let agent = runningAgent(agentID) else { continue }
            let pane = agent.pane
            if pane.exit == nil, pane.launch.awaitedSession != nil, pane.sessionID == nil {
                pane.sessionID = record.sessionID
                followSessionChange(of: pane, from: nil)
            }
            // A record of the pane's last session, or of an agent that exited since, is not this one's.
            guard pane.exit == nil, pane.sessionID == record.sessionID else { continue }
            if let usage = record.usage { noteUsage(usage, by: pane.kind, ofAgent: agentID) }
            let before = pane.displayStatus
            let holdBefore = pane.turn.hold
            let hold = record.hold ?? holdBefore
            pane.changeTurn {
                $0.takeRecord(hold: record.status == nil ? holdBefore : hold, background: record.background)
            }
            guard let status = record.status, pane.status != status || holdBefore != hold else { continue }
            pane.status = status
            statusChanged(of: agent, from: before)
        }
    }

    /// Remembers the processes of agents whose panes closed: until they are gone, their registry
    /// entries do not count as the session running elsewhere.
    func agentsStopped(_ panes: [PaneModel]) {
        serverAgents.endServerSessions(of: panes)
        for pane in panes where pane.kind.isAgent && pane.exit == nil {
            if let pid = pane.processID, let session = pane.sessionID { stoppedAgents[pid] = session }
        }
        endSubagentSessions(of: panes.filter { $0.exit == nil })
    }

    /// Applies an agent's event to the pane whose agent sent it.
    package func handle(_ event: AgentEvent) {
        guard let agentID = event.paneID, let agent = runningAgent(agentID) else { return }
        let pane = agent.pane
        guard pane.owns(event) else {
            followOtherSession(event, of: pane)
            return
        }
        let before = pane.displayStatus
        let wasInShell = pane.isInShell
        let sessionBefore = pane.sessionID
        // A hook that comes after the process ended, such as a permission request it never waited
        // for, must not cover "exited".
        if pane.exit == nil, pane.admit(event) {
            let reset = limitReset(of: event.agent, in: pane, at: event.receivedAt ?? now())
            if event.isUserPrompt, pane.startsWithPrompt, let place = agent.place,
                place.project.workspace(of: place.tab).record.createdBy == .agent
            {
                pane.changeTurn { $0.isLaunchedByAgent = true }
            }
            pane.apply(event, limitResetsAt: reset, home: home(of: agent))
        }
        if event.subagentID == nil { followTurn(event, of: pane) }
        if before.isBusy { endTurn(of: pane) }
        followSessionChange(of: pane, from: sessionBefore)
        if let place = agent.place {
            followInProject(event, of: place)
        } else if let tab = scratch.tab(of: pane) {
            pane.readSessionTitle(after: event) { scratch.servers.sessions(of: tab.machine) }
        }
        followSubagentCopies(event)
        followShell(of: pane, wasInShell: wasInShell)
        statusChanged(of: agent, from: before)
    }

    private func followSessionChange(of pane: PaneModel, from before: String?) {
        guard pane.sessionID != before else { return }
        let awaited = pane.launch.awaitedSession
        pane.launch.awaitedSession = nil
        switch awaited {
        case .goingOn(let old): followSession(of: pane, from: old)
        case .new: tellFirstSession(of: pane)
        case nil: if let before { followSession(of: pane, from: before) }
        }
    }

    /// Saves a pane whose agent typed in its shell came or went, and tells this Mac's host of one that went.
    private func followShell(of pane: PaneModel, wasInShell: Bool) {
        guard wasInShell != pane.isInShell else { return }
        if wasInShell { tellTurn(.shellLeft, of: pane) }
        scheduleSave()
    }

    /// Follows a session the pane does not take, such as a background copy its agent forked, only as far as
    /// the copies its subagents work in: they must not look abandoned while it runs.
    private func followOtherSession(_ event: AgentEvent, of pane: PaneModel) {
        switch event.kind {
        case .sessionStarted: pane.otherSessions.insert(event.sessionID)
        case .sessionEnded: pane.otherSessions.remove(event.sessionID)
        default: followSubagentCopies(event)
        }
    }

    /// What an agent's `event` means for the project it runs in.
    private func followInProject(_ event: AgentEvent, of place: AppStore.AgentPlace) {
        let project = place.project
        project.panePrograms.readSessionTitle(of: place.pane, after: event)
        // An agent's child that stopped working may be merged into its parent already.
        if case .turnEnded = event.kind {
            project.removals.scheduleMergeChecks(after: [project.workspace(of: place.tab)])
        }
        // A turn a host told of before the window followed it is old news, as its ring is.
        if event.subagentID == nil, event.endsTurn, !takesEarlierNotice,
            appWindows.isVisible(place.tab, in: project) == false
        {
            place.pane.answeredSinceSeen = true
        }
    }

    /// Keeps what the reports of the workspaces the agent in `pane` created know of its turn, after its own
    /// `event`.
    private func followTurn(_ event: AgentEvent, of pane: PaneModel) {
        if event.isUserPrompt {
            pane.textSent()
            tellText(of: pane)
        }
        // As this Mac's host's turn of the agent does, which ends its wait for reports at a prompt.
        pane.changeTurn { $0.followHold(event, now: Date()) }
    }

    /// Rings the dots of an event the user does not see, after a hook, the registry or the agent's exit changed the
    /// pane's; the agent's host tells what needs a notice (``HostNoticeRelay``).
    func statusChanged(of pane: PaneModel, in tab: TabModel, of project: ProjectStore, from before: AgentStatus) {
        inbox.noteAgentStatusChanged()
        reportStatus(of: pane, from: before) { news in
            noteUnseen(of: pane, in: tab, of: project, from: before, news: news)
        }
    }

    /// Rings the dots of `tab` when its agent finished, needs the user or failed while the user did not
    /// see the tab: the condition of the agent notices (``AppWindows/isVisible(_:in:)``).
    ///
    /// The answer to the user's prompt rings though the agent still waits for its background work (``UserAnswer``).
    /// The ring goes again once that agent works again: what it did before is old news then, but not an answer to the
    /// user while only work they did not start goes on (``AgentTurn/answerMayBeUnseen``). A needs you goes as soon
    /// as the agent no longer needs the user, the user's answer or not. A finish counts after work, as its notice does;
    /// what a restored session reports before its first work, and what a host told before the window followed it, is
    /// old news.
    func noteUnseen(
        of pane: PaneModel,
        in tab: TabModel,
        of project: ProjectStore,
        from before: AgentStatus,
        news: AgentTurnNews = AgentTurnNews()
    ) {
        guard !takesEarlierNotice else { return }
        let after = pane.displayStatus
        if let unseen = project.unseenEvent(of: tab),
            UnseenEvents.isOver(unseen, at: after, answerMayBeUnseen: pane.turn.answerMayBeUnseen)
        {
            project.forgetUnseen(of: tab, from: pane)
        }
        guard let event = UnseenEvents.event(for: after, from: before, news: news), !pane.isQuietAfterRestore,
            appWindows.isVisible(tab, in: project) == false
        else { return }
        project.noteUnseen(event, of: tab, from: pane)
    }

    func scratchStatusChanged(of pane: PaneModel, from before: AgentStatus) {
        reportStatus(of: pane, from: before) { news in
            if !takesEarlierNotice { scratch.tab(of: pane)?.noteUnseen(from: before, news: news) }
        }
    }

    private func reportStatus(of pane: PaneModel, from before: AgentStatus, noteUnseen: (AgentTurnNews) -> Void) {
        defer { hostNotices.paneChanged(pane) }
        let after = pane.displayStatus
        let news = pane.changeTurn { $0.takeNews() }
        let isNews = before != after || news.answersUser
        let mayEndStandingAnswer = after == .working
        if isNews || mayEndStandingAnswer { noteUnseen(news) }
        if isNews { scheduleSave() }
    }

    /// Follows the status of the agent of an Inbox session; the row and the rail read its state themselves.
    func inboxSessionStatusChanged(of pane: PaneModel, from before: AgentStatus) {
        reportStatus(of: pane, from: before) { _ in }
    }

    /// Tells this Mac's host of the panes it does not know where yet, and of the panes that closed.
    func placeAgents() {
        let inProjects = appWindows.projects.flatMap { project in
            project.tabs.flatMap { tab in
                let workspace = project.agentWorkspace(of: tab)
                return tab.orderedPanes.map { AgentPlacement(agentID: $0.agentID, workspace: workspace) }
            }
        }
        let outside = panesOutsideTabs.map(agentPlacement(of:))
        agentPlacements.update(inProjects + outside)
        serverAgents.placeServerAgents()
    }

    /// Tells this Mac's host a fact about the turn of the agent in `pane` that only the window knows, such as that its
    /// tab closed with its folder; the pane's own turn has it already, or needs it no more.
    func tellTurn(_ fact: AgentTurnFact, of pane: PaneModel) {
        serverAgents.placements(of: pane).tell(fact, of: pane.agentID)
    }

    /// The agent the user typed in the shell of `pane` is gone, even if it never said goodbye: the pane is a plain shell
    /// again.
    func agentLeftShell(of pane: PaneModel) {
        endSubagentSessions(of: [pane])
        pane.leaveShell()
        tellTurn(.shellLeft, of: pane)
        scheduleSave()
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
            workspace: delegate?.owner(of: pane).map { project, tab in project.agentWorkspace(of: tab) },
            inboxItem: inboxPanes.item(of: pane)
        )
    }
}

extension PaneModel {
    /// Updates status, session, title and what the agent asks from one of its events; `limitResetsAt` is when the
    /// usage limit that ends a turn starts over, `nil` when unknown; `home` is the home folder of the agent's
    /// machine, where paths it asks about start with `~`.
    func apply(_ event: AgentEvent, limitResetsAt: Date? = nil, home: URL?) {
        var ask: AgentAsk?
        if case .needsUser(_, let draft) = event.kind {
            ask = draft?.ask(root: PathKey.normalized(directory), home: home.map(PathKey.normalized) ?? "/")
        }
        let sessionBefore = sessionID
        changeTurn { $0.apply(event, ask: ask, limitResetsAt: limitResetsAt, now: Date()) }
        if event.subagentID != nil { return }
        switch event.kind {
        case .sessionStarted(let reason, _):
            if reason == .resume || reason == .compact { hasTranscript = true }
            // `/clear` and `/resume` go on in another conversation; a compaction or a fork in the same one.
            let otherConversation = [.startup, .clear, .resume].contains(reason)
            if otherConversation, sessionBefore != nil, sessionID != sessionBefore { names.forget() }
        case .promptSubmitted: hasTranscript = true
        default: break
        }
        names.take(event)
    }
}

/// What the window keeps while it follows one host's agents.
struct AgentFollowing {
    /// The connection of the window's client of the host.
    let own: String
    /// The restored agents that earlier notices left at work.
    var workingAcross: Set<String> = []
}

extension AgentNotice {
    /// The pane of the agent the notice is about, `nil` for an agent outside one.
    fileprivate var agentID: String? {
        switch self {
        case .event(let event): event.paneID
        case .usage(let agentID, _, _): agentID
        case .turn(let agentID, _, _), .caution(let agentID, _), .flowRefusals(let agentID, _),
            .titled(let agentID, _, _), .gone(let agentID):
            agentID
        }
    }
}
