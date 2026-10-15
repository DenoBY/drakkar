import AppKit
import DrakkarCore
import DrakkarState

/// Ask claude to set up: types the request into claude on YOUR BRANCH without sending it.
///
/// A running claude gets the text at once; a new one gets it once its first hook says it is up.
@MainActor
final class SetupAssistant {
    /// The request typed into claude; the user reads it and presses Return.
    static let prompt =
        "Set up Drakkar workspaces for this project. Write \(WorkspaceConfig.relativePath) with \"setup\" "
        + "(make a fresh worktree ready to run: dependencies, .env from its example), \"teardown\" and \"copy\" "
        + "(untracked files to copy from the main checkout, gitignore patterns). "
        + "Reuse the services the main checkout already runs (docker containers, database server, Redis, queues); "
        + "do not start a second copy of the stack unless the project cannot share it. "
        + "Give each workspace its own database and test database on the shared server, named from "
        + "$DRAKKAR_WORKSPACE_KEY (e.g. <app>_$DRAKKAR_WORKSPACE_KEY and <app>_test_$DRAKKAR_WORKSPACE_KEY); "
        + "set them in the workspace's .env, create them and run migrations in setup. "
        + "Teardown drops only databases whose names contain $DRAKKAR_WORKSPACE_KEY, never the main one, "
        + "and stops only what setup started. "
        + "If a dev server must run in several workspaces at once, use port <default> + $DRAKKAR_WORKSPACE_INDEX. "
        + "Keep every command idempotent (safe to run twice)."
    /// A claude that never reports in gets no text.
    private static let startTimeout = Duration.seconds(30)
    /// Its prompt takes the keyboard a moment after the first hook.
    private static let promptSettle = Duration.milliseconds(500)

    private let pool: TerminalPool
    private var waiting: ObservationLoop?
    private var timeout: Task<Void, Never>?

    init(pool: TerminalPool) {
        self.pool = pool
    }

    /// Brings claude of `project` forward and types the request into it.
    func ask(in project: ProjectStore, window: NSWindow?) {
        waiting = nil
        timeout?.cancel()
        let (pane, isNew) = project.showSetupAssistant()
        guard isNew else {
            type(into: pane, project: project, window: window)
            return
        }
        waiting = ObservationLoop { [weak self, weak pane, weak project, weak window] in
            guard let self, let pane, let project, !pane.isStarting else { return }
            self.waiting = nil
            self.timeout?.cancel()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: Self.promptSettle)
                self?.type(into: pane, project: project, window: window)
            }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.startTimeout)
            guard !Task.isCancelled else { return }
            self?.waiting = nil
        }
    }

    private func type(into pane: PaneModel, project: ProjectStore, window: NSWindow?) {
        // Re-check after the wait: claude may have exited or its tab closed.
        guard pane.exit == nil, project.tab(of: pane) != nil,
            let terminal = pool.terminal(for: pane, in: project)
        else { return }
        terminal.sendText(Self.prompt)
        if terminal.window === window { window?.makeFirstResponder(terminal) }
    }
}
