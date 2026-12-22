import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// Owns the terminal views of every pane, so a terminal outlives the views that show it.
///
/// A pane's terminal survives tab switches, "Keep running in the background" and moving its
/// project to another window. It is released when its pane leaves the store, which stops the
/// process, or replaced when the pane starts a new process (Restart, Open shell here). The Scratch
/// agent's pane is in no project: it counts for as long as it is that agent's current one, an Inbox session's and a
/// host's log's for as long as they live.
@MainActor
package final class TerminalPool: PaneTerminals {
    private let app: TerminalApp
    private let store: any PaneTerminalsApp
    private let link: TerminalLink
    private var terminals: [UUID: Entry] = [:]
    /// Text waiting for the prompt of a new shell, by pane.
    private var pendingInput: [UUID: String] = [:]
    /// What runs in front of each server session's shell as its host last told, by pane.
    private var serverForegrounds: [UUID: PaneForeground] = [:]
    private lazy var serverPastes = ServerPastes(store: store, files: link.files)
    private var pruning: ObservationLoop?
    private static let log = DrakkarLog(.terminal)
    /// The shell reports its folder (OSC 7) just before it draws the prompt; its line editor takes
    /// the keyboard a moment later, and text that comes sooner is echoed once more above the prompt.
    private static let promptSettle = Duration.milliseconds(300)
    /// A shell without integration never reports its folder: the text goes after this long anyway.
    private static let promptTimeout = Duration.seconds(3)

    private struct Entry {
        let generation: Int
        let view: TerminalView
    }

    /// Creates the pool; it releases terminals as panes disappear from `store`, and reads the files of this Mac that
    /// links name and pastes carry to servers through `files`.
    package init(app: TerminalApp, store: any PaneTerminalsApp, files: any MacFiles) {
        self.app = app
        self.store = store
        link = TerminalLink(files: files)
        pruning = ObservationLoop { [weak self] in self?.prune() }
    }

    /// The terminal of `pane`, created for its current process; `nil` until there is something to run.
    package func terminal(for pane: PaneModel, in project: ProjectStore) -> TerminalView? {
        makeTerminal(for: pane) { [weak self, weak project, weak pane] event in
            guard let self, let project, let pane else { return }
            if case .workingDirectoryChanged = event { self.promptIsUp(in: pane.id) }
            self.handle(event, pane: pane, project: project)
        }
    }

    /// The terminal of an Inbox session's `pane`, created for its process; `nil` until there is something to run.
    package func inboxTerminal(for pane: PaneModel) -> TerminalView? {
        makeTerminal(for: pane) { [weak self, weak pane] event in
            guard let self, let pane else { return }
            self.handleInbox(event, pane: pane)
        }
    }

    /// The terminal of the Scratch agent's `pane`, created for its process; `nil` until there is something to run.
    package func scratchTerminal(for pane: PaneModel) -> TerminalView? {
        makeTerminal(for: pane) { [weak self, weak pane] event in
            guard let self, let pane else { return }
            self.handleScratch(event, pane: pane)
        }
    }

    /// The terminal of the host's log in `pane`, open in a window of its own; `nil` until there is something to run.
    package func hostLogTerminal(for pane: PaneModel) -> TerminalView? {
        makeTerminal(for: pane) { [weak self, weak pane] event in
            guard let self, let pane else { return }
            self.handleScreenEvent(event, pane: pane)
        }
    }

    private func makeTerminal(for pane: PaneModel, onEvent: @escaping (TerminalEvent) -> Void) -> TerminalView? {
        guard let command = pane.command else { return nil }
        if let entry = terminals[pane.id], entry.generation == pane.generation { return entry.view }
        terminals[pane.id]?.view.removeFromSuperview()
        let launch = TerminalLaunch(
            command: command.command,
            workingDirectory: command.directory,
            environment: command.environment,
            // The exit strip under an agent pane replaces libghostty's "Process exited" line.
            exitNotice: pane.kind.isAgent ? .app : .terminal
        )
        let view = TerminalView(app: app, launch: launch)
        view.onEvent = onEvent
        // A session on a server can read neither this Mac's clipboard nor its paths.
        if pane.serverSession != nil {
            view.onTransfer = { [weak self, weak view, weak pane] transfer in
                guard let self, let view, let pane else { return }
                self.serverPastes.paste(transfer, into: view, of: pane)
            }
        }
        terminals[pane.id] = Entry(generation: pane.generation, view: view)
        return view
    }

    /// Types `text` at the prompt of a new shell pane once the prompt is up, without Return: the
    /// user reads the command and runs it.
    package func typeAtPrompt(_ text: String, in pane: PaneModel, project: ProjectStore) {
        guard terminal(for: pane, in: project) != nil else { return }
        pendingInput[pane.id] = text
        let id = pane.id
        Task { [weak self] in
            try? await Task.sleep(for: Self.promptTimeout)
            self?.typePendingInput(of: id)
        }
    }

    private func promptIsUp(in paneID: UUID) {
        guard pendingInput[paneID] != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.promptSettle)
            self?.typePendingInput(of: paneID)
        }
    }

    private func typePendingInput(of paneID: UUID) {
        guard let text = pendingInput.removeValue(forKey: paneID), let view = terminals[paneID]?.view else { return }
        view.sendText(text)
    }

    /// The terminal of a pane if it exists, without creating one.
    package func existingTerminal(for paneID: UUID) -> TerminalView? {
        terminals[paneID]?.view
    }

    package func processSession(ofPane id: UUID) -> Int32? {
        existingTerminal(for: id)?.processSession
    }

    /// Returns what runs in the terminal of the focused pane as known now: a server's session as its host last told.
    package func foregroundOfFocusedPane(in project: ProjectStore) -> PaneForeground {
        guard let pane = project.activeTab?.focusedPane else { return .prompt }
        return foreground(of: pane)
    }

    /// Asks what runs in the terminal of the focused pane, a server's session as its host tells now, then has ⌘W close
    /// it, asking first when a program runs; nothing when the focus moved, or a question came up, while the host
    /// answered.
    package func closeFocusedPane(in project: ProjectStore) {
        guard let pane = project.activeTab?.focusedPane, pane.serverSession != nil else {
            project.tabState.requestCloseFocusedPane(foregroundOfFocusedPane(in: project))
            return
        }
        Task { [weak self, weak project, weak pane] in
            guard let self, let pane else { return }
            let foreground = await self.askForegrounds(of: [pane])[pane.id] ?? .prompt
            // Re-check after await: the answer is about this pane only.
            guard let project, project.dialog == nil, project.activeTab?.focusedPane === pane else { return }
            project.tabState.requestCloseFocusedPane(foreground)
        }
    }

    /// Asks what runs in the panes of `tab`, the sessions on servers as their hosts tell now, then has × or Close tab
    /// close it in `store`, asking first when programs run; nothing when it closed, or a question came up, meanwhile.
    package func closeTab(_ tab: TabModel, in store: ProjectStore, then: @escaping () -> Void = {}) {
        guard tab.orderedPanes.contains(where: { $0.serverSession != nil }) else {
            store.tabState.requestClose(tab, foregrounds: foregrounds(in: [tab]))
            then()
            return
        }
        Task { [weak self, weak store, weak tab] in
            guard let self, let tab else { return }
            let foregrounds = await self.askForegrounds(in: [tab])
            // Re-check after await: a second click may have closed it already.
            guard let store, store.dialog == nil, store.tab(id: tab.id) === tab else { return }
            store.tabState.requestClose(tab, foregrounds: foregrounds)
            then()
        }
    }

    /// Asks what runs in the tabs of the strip of `project`, the sessions on servers as their hosts tell now, then
    /// closes the others than `tab`; nothing when the strip changed meanwhile, as a tab opened then is not asked about.
    package func closeOtherTabs(than tab: TabModel, in project: ProjectStore) {
        let tabs = project.strip.tabs.map(\.tab)
        guard tabs.flatMap(\.orderedPanes).contains(where: { $0.serverSession != nil }) else {
            project.tabState.closeOtherTabs(than: tab, foregrounds: foregrounds(in: tabs))
            return
        }
        Task { [weak self, weak project] in
            guard let self else { return }
            let foregrounds = await self.askForegrounds(in: tabs)
            // Re-check after await: the answers are about these tabs only.
            guard let project, project.dialog == nil,
                project.strip.tabs.map(\.tab.id) == tabs.map(\.id)
            else { return }
            project.tabState.closeOtherTabs(than: tab, foregrounds: foregrounds)
        }
    }

    /// Returns what runs in the terminals of the panes of `tabs` as known now: a server's session as its host last
    /// told.
    ///
    /// - Parameters:
    ///   - tabs: The tabs.
    ///   - unasked: What a server's session counts as while its host was not asked yet: nothing runs for words that
    ///     only tell whether a close asks, a program of no name for what keeps a workspace from going.
    /// - Returns: The foregrounds, by pane.
    package func foregrounds(in tabs: [TabModel], unasked: PaneForeground = .prompt) -> [UUID: PaneForeground] {
        var foregrounds: [UUID: PaneForeground] = [:]
        for pane in tabs.flatMap(\.orderedPanes) {
            foregrounds[pane.id] = foreground(of: pane, unasked: unasked)
        }
        return foregrounds
    }

    /// Returns what runs in the terminals of the panes of `tabs`: the sessions on servers as their hosts tell now.
    private func askForegrounds(in tabs: [TabModel]) async -> [UUID: PaneForeground] {
        await askForegrounds(of: tabs.flatMap(\.orderedPanes))
    }

    private func askForegrounds(of panes: [PaneModel]) async -> [UUID: PaneForeground] {
        var foregrounds: [UUID: PaneForeground] = [:]
        var sessions: [UUID: ServerSession] = [:]
        for pane in panes {
            if let session = pane.serverSession {
                sessions[pane.id] = session
            } else {
                foregrounds[pane.id] = foreground(of: pane)
            }
        }
        let told = await withTaskGroup(of: (UUID, PaneForeground?).self) { group in
            for (id, session) in sessions { group.addTask { (id, await session.foreground()) } }
            var told: [UUID: PaneForeground?] = [:]
            for await (id, foreground) in group { told[id] = foreground }
            return told
        }
        for (id, foreground) in told {
            // A host that did not answer leaves nothing known: the close does not ask about what it can't name.
            serverForegrounds[id] = foreground
            foregrounds[id] = foreground ?? .prompt
        }
        return foregrounds
    }

    private func foreground(of pane: PaneModel, unasked: PaneForeground = .prompt) -> PaneForeground {
        // The surface of a server's session runs the helper that shows it, which is no program of the user's.
        if pane.serverSession != nil { return serverForegrounds[pane.id] ?? unasked }
        guard let view = existingTerminal(for: pane.id), view.needsConfirmQuit else { return .prompt }
        return .program(pid: view.foregroundProcessID)
    }

    private func prune() {
        // The tabs of the servers' places too: their stores are not among the projects.
        var alive = Set(
            store.windowsApp.projects.flatMap(\.placeGroup).flatMap(\.tabs).flatMap(\.orderedPanes).map(\.id)
        )
        if let scratch = store.scratchTerminal.pane { alive.insert(scratch.id) }
        alive.formUnion(store.inboxTerminals.allPanes.map(\.id))
        alive.formUnion(store.hostTerminals.hostLogs.allPanes.map(\.id))
        alive.formUnion(store.hostTerminals.hostShells.allPanes.map(\.id))
        serverForegrounds = serverForegrounds.filter { alive.contains($0.key) }
        for (id, entry) in terminals where !alive.contains(id) {
            entry.view.removeFromSuperview()
            terminals[id] = nil
            pendingInput[id] = nil
        }
    }

    private func handle(_ event: TerminalEvent, pane: PaneModel, project: ProjectStore) {
        switch event {
        case .started:
            project.panePrograms.paneStarted(pane)
        case .startFailed:
            project.panePrograms.paneDidNotStart(pane)
        case .commandFinished(let exitCode, let duration):
            project.panePrograms.commandFinished(in: pane, exitCode: exitCode, duration: duration)
        case .childExited(let code, _):
            project.panePrograms.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        case .closeRequested:
            project.tabState.paneRequestedClose(pane)
        case .focusChanged(true):
            project.tabState.paneFocused(pane)
        case .desktopNotification(let title, let body):
            store.terminalNotices.terminalNotified(pane: pane, in: project, title: title, body: body)
        default:
            handleScreenEvent(event, pane: pane)
        }
    }

    private func handleScratch(_ event: TerminalEvent, pane: PaneModel) {
        switch event {
        case .started:
            store.scratchTerminal.paneStarted(pane)
        case .startFailed:
            store.scratchTerminal.paneDidNotStart(pane, at: Date())
        case .childExited(let code, _):
            store.scratchTerminal.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        default:
            handleScreenEvent(event, pane: pane)
        }
    }

    private func handleInbox(_ event: TerminalEvent, pane: PaneModel) {
        switch event {
        case .started:
            store.inboxTerminals.paneStarted(pane)
        case .startFailed:
            store.inboxTerminals.paneDidNotStart(pane)
        case .childExited(let code, _):
            store.inboxTerminals.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        case .focusChanged(let isFocused):
            store.inboxTerminals.paneFocusChanged(pane, isFocused: isFocused)
        default:
            handleScreenEvent(event, pane: pane)
        }
    }

    /// What the program shows or asks for on screen, as opposed to its start and end.
    private func handleScreenEvent(_ event: TerminalEvent, pane: PaneModel) {
        switch event {
        case .titleChanged(let title):
            pane.terminalTitle = title
        case .gridSizeChanged(let size):
            pane.terminalGrid = TerminalGrid(columns: size.columns, rows: size.rows)
        case .openURL(let link):
            let url =
                pane.serverSession == nil
                ? self.link.url(for: link, relativeTo: pane.directory) : TerminalLink.webURL(for: link)
            guard let url else { break }
            if self.link.runsWhenOpened(url) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } else {
                NSWorkspace.shared.open(url)
            }
        case .bell:
            store.terminalNotices.terminalRang(in: pane)
        default:
            // Payloads such as paths are user data; only the kind is public.
            let kind = String(describing: event).prefix { $0 != "(" }
            Self.log.debug("Terminal event: \(kind)")
        }
    }
}
