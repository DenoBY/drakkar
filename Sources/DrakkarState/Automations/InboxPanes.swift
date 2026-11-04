import DrakkarCore
import DrakkarServices
import Foundation
import Observation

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

    @ObservationIgnored weak var app: AppStore?
    @ObservationIgnored private let services: AutomationServices?
    @ObservationIgnored private let adapters: AgentAdapterSet
    /// Where each pane's agent starts, by pane.
    @ObservationIgnored private var places: [UUID: AgentLaunchPlace] = [:]

    init(services: AutomationServices?, adapters: AgentAdapterSet) {
        self.services = services
        self.adapters = adapters
    }

    private var folder: AutomationSessionFolder? {
        services.map { AutomationSessionFolder(folder: $0.folder) }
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

    // MARK: - Opening

    /// `Continue in terminal` or `Back to terminal`: the item's terminal takes the place of its card.
    ///
    /// - Parameter id: The item.
    /// - Returns: Why no agent started, `nil` when the terminal shows.
    package func open(_ id: UUID) async -> InboxResumeBlock? {
        if panes[id] != nil {
            showingTerminal.insert(id)
            return nil
        }
        guard let app, !opening.contains(id) else { return nil }
        opening.insert(id)
        defer { opening.remove(id) }
        switch await app.inbox.continueInTerminal(id) {
        case .blocked(let block):
            return block
        case .ready(let session):
            return await start(session)
        }
    }

    private func start(_ session: InboxContinuation) async -> InboxResumeBlock? {
        let automation = session.automation
        let id = session.itemID
        // The id comes from a file an agent with a shell could change, and `--resume` takes it as an argument.
        guard UUID(uuidString: session.sessionID) != nil else {
            return InboxResumeBlock(reason: "This session can't be continued.")
        }
        guard let services, let folder, let app, let adapter = adapters[automation.agent] else {
            return InboxResumeBlock(reason: "\(automation.agent.name) can't go on in a terminal.")
        }
        let written: AgentSessionFiles
        do {
            written = try await writeFiles(of: session, services, folder, adapter)
        } catch {
            folder.remove(ofItem: id)
            return InboxResumeBlock(reason: "\(error)")
        }
        // Re-check after await: the item may have gone with its automation's records.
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
                tools: AutomationAgentServers.tools(of: automation),
                files: written,
                model: automation.model
            )
        )
        panes[id] = pane
        showingTerminal.insert(id)
        app.launchAgent(in: pane, start: .resume(sessionID: session.sessionID))
        return nil
    }

    private func writeFiles(
        of session: InboxContinuation,
        _ services: AutomationServices,
        _ folder: AutomationSessionFolder,
        _ adapter: any AgentAdapter
    ) async throws -> AgentSessionFiles {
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
                filesFolder: folder.files(ofItem: session.itemID),
                mcpServers: servers,
                model: session.automation.model
            )
        )
    }

    /// Coming back to an item shows its terminal again while its session lives.
    package func returnToTerminal(ofItem id: UUID) {
        if panes[id] != nil { showingTerminal.insert(id) }
    }

    /// `‹ Card`: the card takes the terminal's place, and the session goes on.
    package func showCard(ofItem id: UUID) {
        showingTerminal.remove(id)
    }

    // MARK: - Ending

    package func end(ofItem id: UUID) {
        guard let pane = panes[id] else { return }
        app?.agentsStopped([pane])
        remove(pane, ofItem: id)
    }

    /// Ends every session as Drakkar quits.
    func endAll() {
        for id in panes.keys { end(ofItem: id) }
    }

    private func remove(_ pane: PaneModel, ofItem id: UUID) {
        panes[id] = nil
        showingTerminal.remove(id)
        places[pane.id] = nil
        folder?.remove(ofItem: id)
    }

    /// Starts the session of an item over, after the program its agent needs was found or the terminal refused.
    package func retry(_ id: UUID) {
        end(ofItem: id)
        Task { [weak self] in _ = await self?.open(id) }
    }

    /// Starts over the sessions whose program of `kind` was not found.
    func retryMissing(_ kind: AgentKind) {
        for (id, pane) in panes where pane.kind == kind && pane.agentMissing != nil { retry(id) }
    }

    // MARK: - The terminal

    /// The terminal of `pane` is up.
    package func paneStarted(_ pane: PaneModel) {
        // Every new terminal reports here, from inside layout; a write would wake the view for nothing.
        if pane.startFailure != nil { pane.startFailure = nil }
    }

    /// The terminal of `pane` could not be created.
    package func paneDidNotStart(_ pane: PaneModel) {
        pane.startFailure = Date()
    }

    /// The terminal of `pane` took the keyboard or lost it.
    package func paneFocusChanged(_ pane: PaneModel, isFocused: Bool) {
        if isFocused {
            focusedPane = pane.id
        } else if focusedPane == pane.id {
            focusedPane = nil
        }
    }

    /// The process of `pane` ended: the card comes back, and a session that never reported in says so.
    package func paneExited(_ pane: PaneModel, code: Int32) {
        guard let id = item(of: pane), pane.command != nil, pane.exit == nil, let app else { return }
        let didNotStart = pane.isStarting
        app.endSubagentSessions(of: [pane])
        pane.noteExit(code: code)
        let title = app.inbox.item(id)?.title
        remove(pane, ofItem: id)
        let message =
            didNotStart
            ? NoticeMessage(.error, title: "\(pane.kind.name) didn't start", detail: title)
            : NoticeMessage(.done, title: "Session ended", detail: title)
        app.noticeCenter.post(.message(message), category: nil, in: app.appNoticeWindow)
    }

    /// Tells the user that the agent of `pane` needs them, finished or failed, unless they look at its terminal.
    func notify(_ kind: AgentStateNotice.Kind, pane: PaneModel) {
        guard !pane.isQuietAfterRestore, let app, let id = item(of: pane), let item = app.inbox.item(id) else { return }
        let inSight = app.isActive && app.inbox.isScreenOpen && app.inbox.selectedID == id && showsTerminal(ofItem: id)
        guard !inSight else { return }
        let tone: NoticeMessage.Tone =
            switch kind {
            case .needsYou: .waiting
            case .failed: .error
            case .finished, .workspacesCreated: .done
            }
        app.noticeCenter.post(
            .automation(.inboxItem(item: id, automation: item.automationName, title: item.title, tone: tone)),
            category: kind.category,
            in: app.appNoticeWindow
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
                agents: 1,
                status: pane.displayStatus
            )
        }
    }

    // MARK: - What runs

    /// How many runs and working sessions the status bar counts.
    package var runningCount: Int {
        (app?.automations.running.count ?? 0) + panes.values.filter { isWorking($0) }.count
    }

    private func isWorking(_ pane: PaneModel) -> Bool {
        !pane.isStarting && pane.exit == nil && pane.displayStatus.isWorkingOrWaiting
    }

    /// `1 running`: a run opens in its Runs, a session in its terminal.
    package func showRunning() {
        guard let app else { return }
        if let run = app.automations.running.first {
            app.automations.show(run.automationID, page: .runs(run.id))
        } else if let id = panes.first(where: { isWorking($0.value) })?.key {
            app.inbox.select(id)
            showingTerminal.insert(id)
        }
    }

    /// `Stop all`: every run stops, and every working session is interrupted and stays open.
    ///
    /// - Parameter interrupt: Sends the agent of a pane what interrupts it.
    package func stopAll(interrupt: (PaneModel) -> Void) {
        guard let app else { return }
        let count = runningCount
        let working = panes.values.filter { isWorking($0) }
        if !app.automations.running.isEmpty {
            do throws(AutomationActionError) {
                try app.automations.stopAll()
            } catch {
                app.noticeCenter.post(
                    .message(NoticeMessage(.error, title: "Couldn't stop the runs", detail: error.description)),
                    category: nil,
                    in: app.appNoticeWindow
                )
                return
            }
        }
        working.forEach(interrupt)
        app.noticeCenter.post(
            .message(
                NoticeMessage(
                    .error,
                    title: "Stopped \(count) run\(count == 1 ? "" : "s")",
                    detail: "To stop runs on schedule, set Run automations to Off in Settings."
                )
            ),
            category: nil,
            in: app.appNoticeWindow
        )
    }
}

extension AgentStatus {
    fileprivate var isWorkingOrWaiting: Bool {
        switch self {
        case .working, .waiting: true
        default: false
        }
    }
}
