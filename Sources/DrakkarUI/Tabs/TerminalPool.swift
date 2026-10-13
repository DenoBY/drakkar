import AppKit
import DrakkarCore
import DrakkarState
import DrakkarTerminal
import os

/// Owns the terminal views of every pane, so a terminal outlives the views that show it.
///
/// A pane's terminal survives tab switches, "Keep running in the background" and moving its
/// project to another window. It is released when its pane leaves the store, which stops the
/// process, or replaced when the pane starts a new process (Restart, Open shell here).
@MainActor
package final class TerminalPool {
    private let app: TerminalApp
    private let store: AppStore
    private var terminals: [UUID: Entry] = [:]
    private var pruning: ObservationLoop?
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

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
        guard let command = pane.command else { return nil }
        if let entry = terminals[pane.id], entry.generation == pane.generation { return entry.view }
        terminals[pane.id]?.view.removeFromSuperview()
        let launch = TerminalLaunch(
            command: command.command,
            workingDirectory: command.directory,
            environment: command.environment,
            // The exit strip under a claude pane replaces libghostty's "Process exited" line.
            exitNotice: pane.kind == .claude ? .app : .terminal
        )
        let view = TerminalView(app: app, launch: launch)
        view.onEvent = { [weak self, weak project, weak pane] event in
            guard let self, let project, let pane else { return }
            self.handle(event, pane: pane, project: project)
        }
        terminals[pane.id] = Entry(generation: pane.generation, view: view)
        return view
    }

    /// The terminal of a pane if it exists, without creating one.
    package func existingTerminal(for paneID: UUID) -> TerminalView? {
        terminals[paneID]?.view
    }

    private func prune() {
        let alive = Set(store.projects.flatMap(\.tabs).flatMap(\.orderedPanes).map(\.id))
        for (id, entry) in terminals where !alive.contains(id) {
            entry.view.removeFromSuperview()
            terminals[id] = nil
        }
    }

    private func handle(_ event: TerminalEvent, pane: PaneModel, project: ProjectStore) {
        switch event {
        case .titleChanged(let title):
            pane.terminalTitle = title
        case .gridSizeChanged(let size):
            pane.terminalGrid = TerminalGrid(columns: size.columns, rows: size.rows)
        case .commandFinished:
            project.commandFinished(in: pane)
        case .childExited(let code, _):
            project.paneExited(pane, code: Int32(truncatingIfNeeded: code))
        case .closeRequested:
            project.paneRequestedClose(pane)
        case .focusChanged(true):
            project.paneFocused(pane)
        case .openURL(let link):
            if let url = URL(string: link), ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        case .bell:
            NSSound.beep()
        default:
            // Payloads (paths, notification text) are user data; only the kind is public.
            let kind = String(describing: event).prefix { $0 != "(" }
            Self.log.debug("Terminal event: \(kind, privacy: .public)")
        }
    }
}
