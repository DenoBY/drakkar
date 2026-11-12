import AppKit
import DrakkarState
import DrakkarTerminal
import os

/// Owns the terminal views of every pane, so a terminal outlives the views that show it.
///
/// A pane's terminal survives tab switches, "Keep running in the background" and moving its
/// project to another window. It is released when its pane leaves the store, which stops the
/// process, or replaced when the pane starts a new process (Restart, Open shell here). The Scratch
/// agent's pane is in no project: it counts for as long as it is that agent's current one, an Inbox session's and a
/// host's log's for as long as they live.
@MainActor
package final class TerminalPool {
    /// Answers a program ringing the terminal bell.
    package var ringBell: () -> Void = { NSSound.beep() }
    private let app: TerminalApp
    private let store: AppStore
    private var terminals: [UUID: Entry] = [:]
    /// Text waiting for the prompt of a new shell, by pane.
    private var pendingInput: [UUID: String] = [:]
    /// What runs in front of each server session's shell as its host last told, by pane.
    private var serverForegrounds: [UUID: PaneForeground] = [:]
    private var pruning: ObservationLoop?
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")
    /// The shell reports its folder (OSC 7) just before it draws the prompt; its line editor takes
    /// the keyboard a moment later, and text that comes sooner is echoed once more above the prompt.
    private static let promptSettle = Duration.milliseconds(300)
    /// A shell without integration never reports its folder: the text goes after this long anyway.
    private static let promptTimeout = Duration.seconds(3)

    private struct Entry {
        let generation: Int
        let view: TerminalView
    }

    /// Creates the pool; it releases terminals as panes disappear from `store`.
    package init(app: TerminalApp, store: AppStore) {
        self.app = app
        self.store = store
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

    /// Returns what runs in the terminal of the focused pane as known now: a server's session as its host last told.
    package func foregroundOfFocusedPane(in project: ProjectStore) -> PaneForeground {
        guard let pane = project.activeTab?.focusedPane else { return .prompt }
        return foreground(of: pane)
    }

    /// Returns what runs in the terminal of the focused pane, for ⌘W to ask before it stops a program: a server's
    /// session as its host tells now.
    package func askForegroundOfFocusedPane(in project: ProjectStore) async -> PaneForeground {
        guard let pane = project.activeTab?.focusedPane else { return .prompt }
        return await askForegrounds(of: [pane])[pane.id] ?? .prompt
    }

    /// Returns what runs in the terminals of the panes of `tabs` as known now, for words that tell whether a close
    /// asks: a server's session as its host last told.
    package func foregrounds(in tabs: [TabModel]) -> [UUID: PaneForeground] {
        var foregrounds: [UUID: PaneForeground] = [:]
        for pane in tabs.flatMap(\.orderedPanes) {
            foregrounds[pane.id] = foreground(of: pane)
        }
        return foregrounds
    }

    /// Returns what runs in the terminals of the panes of `tabs`, for × and Close tab to ask before they stop
    /// programs: the sessions on servers as their hosts tell now.
    package func askForegrounds(in tabs: [TabModel]) async -> [UUID: PaneForeground] {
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

    private func foreground(of pane: PaneModel) -> PaneForeground {
        // The surface of a server's session runs the helper that shows it, which is no program of the user's.
        if pane.serverSession != nil { return serverForegrounds[pane.id] ?? .prompt }
        guard let view = existingTerminal(for: pane.id), view.needsConfirmQuit else { return .prompt }
        return .program(pid: view.foregroundProcessID)
    }

    private func prune() {
        var alive = Set(store.projects.flatMap(\.tabs).flatMap(\.orderedPanes).map(\.id))
        if let scratch = store.scratch.pane { alive.insert(scratch.id) }
        alive.formUnion(store.inboxPanes.allPanes.map(\.id))
        alive.formUnion(store.hostLogs.allPanes.map(\.id))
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
            project.paneStarted(pane)
        case .startFailed:
            project.paneDidNotStart(pane)
        case .commandFinished:
            project.commandFinished(in: pane)
        case .childExited(let code, _):
            project.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        case .closeRequested:
            project.paneRequestedClose(pane)
        case .focusChanged(true):
            project.paneFocused(pane)
        case .desktopNotification(let title, let body):
            store.terminalNotified(pane: pane, in: project, title: title, body: body)
        default:
            handleScreenEvent(event, pane: pane)
        }
    }

    private func handleScratch(_ event: TerminalEvent, pane: PaneModel) {
        switch event {
        case .started:
            store.scratch.paneStarted(pane)
        case .startFailed:
            store.scratch.paneDidNotStart(pane)
        case .childExited(let code, _):
            store.scratch.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        default:
            handleScreenEvent(event, pane: pane)
        }
    }

    private func handleInbox(_ event: TerminalEvent, pane: PaneModel) {
        switch event {
        case .started:
            store.inboxPanes.paneStarted(pane)
        case .startFailed:
            store.inboxPanes.paneDidNotStart(pane)
        case .childExited(let code, _):
            store.inboxPanes.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        case .focusChanged(let isFocused):
            store.inboxPanes.paneFocusChanged(pane, isFocused: isFocused)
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
            if let url = URL(string: link), ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        case .bell:
            ringBell()
        default:
            // Payloads such as paths are user data; only the kind is public.
            let kind = String(describing: event).prefix { $0 != "(" }
            Self.log.debug("Terminal event: \(kind, privacy: .public)")
        }
    }
}
