import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal

/// Owns the terminal views of every pane, so a terminal outlives the views that show it.
///
/// A pane's terminal survives tab switches, "Keep running in the background" and moving its
/// project to another window. It is released when its pane leaves the store, which stops the
/// process, or replaced when the pane starts a new process (Restart, Open shell here). A Scratch
/// tab's pane is in no project: it counts for as long as it is that tab's current one, an Inbox session's and a
/// host's log's for as long as they live.
@MainActor
package final class TerminalPool: PaneTerminals, LocalForegrounds {
    private let app: TerminalApp
    private let store: any PaneTerminalsApp
    private let link: TerminalLink
    private var terminals: [UUID: Entry] = [:]
    /// Text waiting for the prompt of a new shell or agent, by pane.
    private var pendingInput: [UUID: (text: String, submit: Bool)] = [:]
    package private(set) lazy var foregrounds = PaneForegrounds(local: self)
    private lazy var serverPastes = ServerPastes(store: store, files: link.files)
    private let covered: CoveredTerminals
    private var pruning: ObservationLoop?
    private var covering: ObservationLoop?
    private var starting: ObservationLoop?
    private static let gridUnseen = TerminalGridSize(columns: 80, rows: 24)
    private static let log = DrakkarLog(.terminal)
    /// The shell reports its folder (OSC 7) just before it draws the prompt; its line editor takes
    /// the keyboard a moment later, and text that comes sooner is echoed once more above the prompt.
    private static let promptSettle = Duration.milliseconds(300)
    /// A shell without integration never reports its folder: the text goes after this long anyway.
    private static let promptTimeout = Duration.seconds(3)

    private struct Entry {
        let generation: Int
        let view: TerminalView
        let isOnServer: Bool
    }

    /// Creates the pool; it releases terminals as panes disappear from `store`, and reads the files of this Mac that
    /// links name and pastes carry to servers through `files`.
    package init(app: TerminalApp, store: any PaneTerminalsApp, files: any MacFiles) {
        self.app = app
        self.store = store
        link = TerminalLink(files: files)
        covered = CoveredTerminals(covers: store.terminalCovers)
        pruning = ObservationLoop { [weak self] in self?.prune() }
        covering = ObservationLoop { [weak self] in self?.cover() }
        starting = ObservationLoop { [weak self] in self?.startUnseen() }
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

    /// The terminal of a Scratch tab's `pane`, created for its process; `nil` until there is something to run.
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
        terminals[pane.id] = Entry(generation: pane.generation, view: view, isOnServer: pane.serverSession != nil)
        covered.adopt(view, of: pane.id)
        return view
    }

    /// Types `text` at the prompt of a new shell pane once the prompt is up.
    ///
    /// With `submit` it presses Return; without it the user reads the command and runs it.
    package func typeAtPrompt(_ text: String, in pane: PaneModel, project: ProjectStore, submit: Bool = false) {
        guard terminal(for: pane, in: project) != nil else { return }
        pendingInput[pane.id] = (text, submit)
        let id = pane.id
        Task { [weak self] in
            try? await Task.sleep(for: Self.promptTimeout)
            self?.typePendingInput(of: id)
        }
    }

    /// Types `text` at the prompt of the agent in `pane`, which has just reported in, without Return.
    package func typeAtAgentPrompt(_ text: String, in pane: PaneModel) {
        pendingInput[pane.id] = (text, submit: false)
        promptIsUp(in: pane.id)
    }

    private func promptIsUp(in paneID: UUID) {
        guard pendingInput[paneID] != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: Self.promptSettle)
            self?.typePendingInput(of: paneID)
        }
    }

    private func typePendingInput(of paneID: UUID) {
        guard let input = pendingInput.removeValue(forKey: paneID), let view = terminals[paneID]?.view else { return }
        view.sendText(input.text, submit: input.submit)
    }

    /// The terminal of a pane if it exists, without creating one.
    package func existingTerminal(for paneID: UUID) -> TerminalView? {
        terminals[paneID]?.view
    }

    package func processSession(ofPane id: UUID) -> Int32? {
        existingTerminal(for: id)?.processSession
    }

    package func localForeground(ofPane id: UUID) -> PaneForeground {
        guard let view = existingTerminal(for: id), view.needsConfirmQuit else { return .prompt }
        return .program(pid: view.foregroundProcessID)
    }

    private func prune() {
        let alive = store.livePaneIDs
        foregrounds.keep(alive)
        for (id, entry) in terminals where !alive.contains(id) {
            entry.view.removeFromSuperview()
            terminals[id] = nil
            pendingInput[id] = nil
            covered.forget(id)
        }
    }

    /// Scratch and the Inbox have a view only for what they show: an agent begun behind it would wait for the user.
    private func startUnseen() {
        for pane in store.scratchTerminal.panes where pane.launch.startsUnseen && pane.exit == nil {
            scratchTerminal(for: pane)?.start(grid: Self.gridUnseen)
        }
        for pane in store.inboxTerminals.allPanes where pane.launch.startsUnseen && pane.exit == nil {
            inboxTerminal(for: pane)?.start(grid: Self.gridUnseen)
        }
    }

    private func cover() {
        let covers = covered.shown
        for (id, entry) in terminals { covered.show(covers, on: entry.view, of: id, isOnServer: entry.isOnServer) }
    }

    func cover(of pane: PaneModel) -> TerminalCover? { covered.cover(of: pane.id) }

    func takeBack(_ pane: PaneModel) {
        if let view = existingTerminal(for: pane.id) { covered.takeBack(view, of: pane.id) }
    }

    package func holdGrid(_ grid: TerminalGridSize?, ofPane id: UUID) {
        covered.hold(grid, of: id, in: existingTerminal(for: id))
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
        case .commandFinished:
            store.scratchTerminal.commandFinished(in: pane)
        case .closeRequested:
            store.scratchTerminal.paneRequestedClose(pane)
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
            if !covered.isHeld(pane.id) {
                pane.terminalGrid = TerminalGrid(columns: size.columns, rows: size.rows)
            }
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
        case .textEntered:
            store.agentTyping.textEntered(in: pane)
        case .answerKeyPressed(let key):
            store.agentTyping.pressed(key, in: pane)
        default:
            // Payloads such as paths are user data; only the kind is public.
            let kind = String(describing: event).prefix { $0 != "(" }
            Self.log.debug("Terminal event: \(kind)")
        }
    }
}
