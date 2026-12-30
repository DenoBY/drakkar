import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// A pane of `Continue in terminal` whose session goes on on a server.
struct InboxServerPane {
    let pane: PaneModel
    let item: UUID
    let host: HostID
    /// The client of the server's host.
    var client: HostClient
}

/// The sessions of `Continue in terminal`: a pane per Inbox item, in no tab and no project.
///
/// As for Scratch, project statuses, flows, workspace reports and Drakkar's tools never see these panes, and a relaunch
/// ends them. A session goes on with what its run had, and with the secrets of its servers in a file that goes with it.
@Observable
package final class InboxPanes: InboxSessions {
    /// The live panes, by item.
    private var panes: [UUID: PaneModel] = [:]
    /// The items that show their terminal in place of the card.
    private var showingTerminal: Set<UUID> = []
    /// The items whose session is being prepared.
    private var opening: Set<UUID> = []
    /// The pane whose terminal has the keyboard.
    package private(set) var focusedPane: UUID?

    @ObservationIgnored weak var app: (any InboxPanesApp)?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let adapters: AgentAdapterSet
    /// Where each pane's agent starts, by pane.
    @ObservationIgnored private var places: [UUID: AgentLaunchPlace] = [:]
    /// The server of each pane whose session goes on there, by pane, with the client of its host.
    ///
    /// One whose terminal ended stays until its server told why.
    @ObservationIgnored private var servers: [UUID: InboxServerPane] = [:]
    @ObservationIgnored private var observesViews = false

    init(services: AutomationServices?, adapters: AgentAdapterSet) {
        self.services = services
        self.adapters = adapters
    }

    private var folder: AutomationSessionFolder? {
        services?.sessionFolder
    }

    /// Removes what the sessions of a Drakkar that crashed left: their servers' config can hold secrets.
    func removeLeftovers() {
        folder?.removeAll()
    }

    // MARK: - Reading

    /// The pane of the item's session, `nil` when none lives.
    package func pane(ofItem id: UUID) -> PaneModel? {
        panes[id]
    }

    /// The folder of the pane's session as people read it on its machine, `~` for that machine's home.
    package func shownFolder(of pane: PaneModel) -> String {
        PathKey.tilde(pane.directory, home: machineHome(of: pane))
    }

    /// The home folder of the machine the pane's session runs on; `nil` when not known.
    func machineHome(of pane: PaneModel) -> URL? {
        app?.machines.home(of: servers[pane.id]?.host)
    }

    /// True when the item shows its terminal in place of the card.
    package func showsTerminal(ofItem id: UUID) -> Bool {
        panes[id] != nil && showingTerminal.contains(id)
    }

    /// True while the item's session is being prepared.
    package func isOpening(_ id: UUID) -> Bool {
        opening.contains(id)
    }

    /// Every live pane.
    package var allPanes: [PaneModel] {
        Array(panes.values)
    }

    /// The item of `pane`, `nil` for a pane of no Inbox session.
    package func item(of pane: PaneModel) -> UUID? {
        panes.first { $0.value === pane }?.key
    }

    /// Where the agent of `pane` starts, `nil` for a pane of no Inbox session.
    func launchPlace(of pane: PaneModel) -> AgentLaunchPlace? {
        places[pane.id]
    }

    /// Reaches the server of `pane` through `client` from now on, the client that took the place of the one it had.
    func move(_ pane: PaneModel, to client: HostClient) {
        servers[pane.id]?.client = client
    }

    /// The panes whose sessions go on on servers, each with its server and the client of its host.
    var serverPanes: [InboxServerPane] {
        Array(servers.values)
    }

    func server(of pane: PaneModel) -> InboxServerPane? {
        servers[pane.id]
    }

    func isInSight(ofItem id: UUID) -> Bool {
        guard let app else { return false }
        return app.windowsOfInbox.isActive && app.inbox.isScreenOpen && app.inbox.selectedID == id
            && !app.inbox.selection.isSeveral && showsTerminal(ofItem: id)
    }

    package func state(ofItem id: UUID) -> InboxSessionState {
        guard let pane = panes[id], pane.exit == nil, !pane.isStarting else {
            return panes[id] == nil ? .noSession : .idle
        }
        switch pane.displayStatus {
        case .needsYou: return .needsYou
        case .working, .waiting: return .busy
        default: return .idle
        }
    }

    /// An agent that works or asks gets Esc itself: it interrupts the one and answers the other.
    package func escapeShowsCard(ofItem id: UUID) -> Bool {
        state(ofItem: id) == .idle
    }

    // MARK: - Opening

    /// `Continue in terminal` or `Back to terminal`: the item's terminal takes the place of its card.
    ///
    /// - Returns: Why no agent started, `nil` when the terminal shows.
    package func open(_ id: UUID, inFront: Bool = true) async -> InboxResumeBlock? {
        if panes[id] != nil {
            if inFront { showingTerminal.insert(id) }
            return nil
        }
        guard let app, !opening.contains(id) else { return nil }
        opening.insert(id)
        defer { opening.remove(id) }
        let continuation = await app.inbox.continueInTerminal(id)
        // Re-check after await: the item's server may have started its agent for another client meanwhile.
        guard panes[id] == nil else {
            if inFront { showingTerminal.insert(id) }
            return nil
        }
        switch continuation {
        case .blocked(let block):
            return block
        case .ready(let session):
            return await start(session, inFront: inFront)
        }
    }

    private func start(_ session: InboxContinuation, inFront: Bool) async -> InboxResumeBlock? {
        let automation = session.automation
        let id = session.itemID
        // The id comes from a file an agent with a shell could change, and the agent's resume takes it as an argument.
        guard UUID(uuidString: session.sessionID) != nil else {
            return InboxResumeBlock(reason: InboxResumeRefusal.unusableID.sentence)
        }
        if let server = session.server { return startOnServer(session, server, inFront: inFront) }
        guard let services, let folder, let app, let adapter = adapters[automation.agent] else {
            return InboxResumeBlock(reason: InboxResumeRefusal.noAdapter(agent: automation.agent.displayName).sentence)
        }
        let written: AgentOwnValue
        do {
            written = try await writeFiles(of: session, services, folder, adapter)
        } catch {
            folder.remove(ofItem: id)
            return InboxResumeBlock(reason: ErrorText.of(error))
        }
        // Re-check after await: the item may have gone with its automation's records.
        guard app.inbox.item(id) != nil else {
            folder.remove(ofItem: id)
            return nil
        }
        // The plain secrets turned on for the automation, as its run had them; read before the pane counts.
        let secrets = await app.connectionsOfInbox.automationEnvironment(of: automation)
        guard app.inbox.item(id) != nil else {
            folder.remove(ofItem: id)
            return nil
        }
        let pane = PaneModel(kind: automation.agent, directory: session.folder)
        pane.sessionID = session.sessionID
        // What a resumed session reports before its first work is old news.
        pane.isQuietAfterRestore = true
        places[pane.id] = AgentLaunchPlace(
            directory: session.folder,
            additionalDirectories: automation.projectPath.map { [URL(filePath: $0, directoryHint: .isDirectory)] }
                ?? [],
            profile: .automationSession(
                tools: AutomationAgentServers.tools(
                    of: automation,
                    folders: app.connectionsOfInbox.snapshot.folderNames
                ),
                files: written,
                model: automation.model
            ),
            secrets: secrets
        )
        show(pane, ofItem: id, inFront: inFront)
        app.agentRunsApp.launchAgent(in: pane, start: .resume(sessionID: session.sessionID))
        return nil
    }

    /// Starts the session on its server: its host writes the session's files there and starts the agent.
    private func startOnServer(_ session: InboxContinuation, _ server: HostID, inFront: Bool) -> InboxResumeBlock? {
        guard let app, let client = app.inbox.client(ofServer: server) else { return InboxStore.offlineBlock }
        startOnServer(session, server, through: client, inFront: inFront)
        return nil
    }

    /// Starts the session on its server through `client`, the client of the server's host.
    func startOnServer(
        _ session: InboxContinuation,
        _ server: HostID,
        through client: HostClient,
        inFront: Bool = true
    ) {
        guard let app else { return }
        let automation = session.automation
        let id = session.itemID
        let pane = PaneModel(kind: automation.agent, directory: session.folder)
        // What a resumed session reports before its first work is old news.
        pane.isQuietAfterRestore = true
        servers[pane.id] = InboxServerPane(pane: pane, item: id, host: server, client: client)
        show(pane, ofItem: id, inFront: inFront)
        app.serverAgentsOfInbox.launchInboxServerAgent(
            in: pane,
            item: id,
            session: session.sessionID,
            on: server,
            client: client
        )
    }

    func adopt(_ pane: PaneModel, ofItem id: UUID, on server: HostID, through client: HostClient) {
        servers[pane.id] = InboxServerPane(pane: pane, item: id, host: server, client: client)
        show(pane, ofItem: id, inFront: false)
        app?.placeAgentsOfInbox()
    }

    var listedItems: Set<UUID> {
        Set(app?.inbox.items.map(\.id) ?? [])
    }

    private func show(_ pane: PaneModel, ofItem id: UUID, inFront: Bool) {
        panes[id] = pane
        if inFront { showingTerminal.insert(id) } else { pane.launch.startsUnseen = true }
        guard !observesViews else { return }
        observesViews = true
        tellViews()
    }

    private func writeFiles(
        of session: InboxContinuation,
        _ services: AutomationServices,
        _ folder: AutomationSessionFolder,
        _ adapter: any AgentAdapter
    ) async throws -> AgentOwnValue {
        // Drakkar's own server answers a session that outlived its run that the run has ended.
        let run = app?.inbox.item(session.itemID)?.runID ?? session.itemID
        let servers = try await AutomationAgentServers.servers(
            of: session.automation,
            run: run,
            folder: services.folder,
            connections: services.connections,
            program: services.background.program
        )
        return try await adapter.writeSessionFiles(
            AgentSessionRequest(
                folder: session.folder,
                dataFolder: session.folder.appending(path: AutomationHashParts.dataFolder, directoryHint: .isDirectory),
                filesFolder: folder.files(ofItem: session.itemID),
                mcpServers: servers,
                tools: AutomationAgentServers.tools(
                    of: session.automation,
                    folders: app?.connectionsOfInbox.snapshot.folderNames ?? []
                ),
                reachesNetwork: session.automation.reachesNetwork,
                project: session.automation.projectPath.map { URL(filePath: $0, directoryHint: .isDirectory) },
                model: session.automation.model,
                configuredProgram: app?.settings.agentPaths[session.automation.agent]
            )
        )
    }

    /// Coming back to an item shows its terminal again while its session lives.
    package func returnToTerminal(ofItem id: UUID) {
        if panes[id] != nil { showingTerminal.insert(id) }
    }

    /// × or Esc: the card takes the terminal's place, and the session goes on.
    package func showCard(ofItem id: UUID) {
        showingTerminal.remove(id)
    }

    // MARK: - Ending

    package func end(ofItem id: UUID) {
        guard let pane = panes[id] else { return }
        app?.agentRunsApp.agentsStopped([pane])
        remove(pane, ofItem: id)
    }

    /// Ends every session as Drakkar quits.
    func endAll() {
        for id in panes.keys { end(ofItem: id) }
    }

    private func remove(_ pane: PaneModel, ofItem id: UUID) {
        takeDown(pane, ofItem: id)
        forget(pane)
    }

    private func takeDown(_ pane: PaneModel, ofItem id: UUID) {
        panes[id] = nil
        showingTerminal.remove(id)
        places[pane.id] = nil
        folder?.remove(ofItem: id)
    }

    private func forget(_ pane: PaneModel) {
        servers[pane.id] = nil
        app?.placeAgentsOfInbox()
    }

    func idleLapsed(_ pane: PaneModel, isEnded: Bool) {
        guard let id = item(of: pane) else { return }
        guard isEnded || (!isInSight(ofItem: id) && !pane.hasUnsentText && state(ofItem: id) == .idle) else {
            app?.serverAgentsOfInbox.tellView(view(of: pane, ofItem: id), of: pane, again: true)
            return
        }
        end(ofItem: id)
    }

    // MARK: - What the hosts know

    private func tellViews() {
        withObservationTracking {
            for (id, pane) in panes {
                app?.serverAgentsOfInbox.tellView(view(of: pane, ofItem: id), of: pane, again: false)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.tellViews() }
        }
    }

    private func view(of pane: PaneModel, ofItem id: UUID) -> AgentViewParams {
        AgentViewParams(
            agentID: pane.agentID,
            isInSight: isInSight(ofItem: id),
            hasUnsentText: pane.hasUnsentText
        )
    }

    /// Starts the session of an item over, after the program its agent needs was found or the terminal refused.
    package func retry(_ id: UUID) {
        end(ofItem: id)
        Task { [weak self] in _ = await self?.open(id) }
    }

    func retryUnready(_ kind: AgentKind) {
        for (id, pane) in panes where pane.kind == kind && pane.launch.unready != nil { retry(id) }
    }

    // MARK: - The terminal

    /// The terminal of `pane` is up.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the view for nothing.
        if pane.launch.failure != nil { pane.launch.failure = nil }
    }

    /// The terminal of `pane` could not be created.
    package func paneDidNotStart(_ pane: PaneModel) {
        pane.launch.failure = Date()
    }

    /// The terminal of `pane` took the keyboard or lost it.
    package func paneFocusChanged(_ pane: PaneModel, isFocused: Bool) {
        if isFocused {
            focusedPane = pane.id
        } else if focusedPane == pane.id {
            focusedPane = nil
        }
    }

    /// The process of `pane` ended: the card comes back, and a session that never reported in says so; one its server
    /// ended itself says nothing, whichever of the two the window hears first.
    package func paneExited(_ pane: PaneModel, code: Int32) {
        guard let id = item(of: pane), pane.command != nil, pane.exit == nil, let app else { return }
        let didNotStart = pane.isStarting
        app.agentRunsApp.endSubagentSessions(of: [pane])
        app.agentRunsApp.agentExited(pane, code: code)
        let title = app.inbox.item(id)?.title
        takeDown(pane, ofItem: id)
        let message =
            didNotStart
            ? NoticeMessage(.error, title: "\(pane.kind.displayName) didn't start", detail: title)
            : NoticeMessage(.done, title: "Session ended", detail: title)
        guard servers[pane.id] != nil else {
            forget(pane)
            app.noticeCenter.post(.message(message), category: nil, in: app.appNoticeWindow)
            return
        }
        Task { [weak self] in
            let isIdleEnd = await app.serverAgentsOfInbox.wasIdleEnd(of: pane)
            self?.forget(pane)
            if !isIdleEnd { app.noticeCenter.post(.message(message), category: nil, in: app.appNoticeWindow) }
        }
    }

    /// Tells the user that the agent of `pane` needs them, finished or failed, unless they look at its terminal.
    func notify(_ kind: AgentStateNotice.Kind, pane: PaneModel, about news: NoticeNews) -> UUID? {
        guard let app, let id = item(of: pane), let item = app.inbox.item(id) else { return nil }
        let tone: NoticeMessage.Tone =
            switch kind {
            case .needsYou: .waiting
            case .failed: .error
            case .limit: .limit
            case .finished, .workspacesCreated: .done
            }
        return app.noticeCenter.post(
            .automation(.inboxItem(item: id, automation: item.automationName, title: item.title, tone: tone)),
            category: kind.category,
            in: app.appNoticeWindow,
            about: news
        )
    }

    /// The sessions' busy places for the quit confirmation.
    var busyPlaces: [BusyPlace] {
        panes.compactMap { id, pane in
            guard pane.displayStatus.closingInterrupts else { return nil }
            return BusyPlace(
                project: "Inbox",
                name: app?.inbox.item(id)?.title ?? "Inbox",
                kind: .inbox,
                agent: pane.kind,
                agents: 1,
                status: pane.displayStatus
            )
        }
    }
}
