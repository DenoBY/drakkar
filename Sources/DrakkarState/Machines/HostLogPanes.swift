import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation
import os

private nonisolated let hostLogLog = Logger(subsystem: "dev.drakkar", category: "machines")

/// Panes of a server in no tab and no project, one per server: Logs of Settings › Machines, or a shell.
///
/// For a server no open project has a place on: the log's session follows the host's log from the server's Scratch
/// folder; a second set of them is the shells of Open terminal on <server> of a move, in the server's home.
///
/// As for Scratch, project statuses, flows and Drakkar's tools never see these panes; closing the window or the
/// tab ends their sessions, and so does quitting (``AppStore/endServerShells()``).
@MainActor
@Observable
package final class HostLogPanes {
    /// What the panes run.
    package enum Program: Sendable {
        /// The host's log as it grows.
        case log
        /// The login shell, in the server's home.
        case shell
    }

    /// The live panes, by the server's name.
    private var panes: [String: PaneModel] = [:]
    package let program: Program

    @ObservationIgnored weak var app: AppStore?

    init(program: Program = .log) {
        self.program = program
    }

    /// The title of the tab and the window of the pane on `server`: `drakkar-host log · dev-4`, `shell · dev-4`.
    package func title(on server: String) -> String {
        switch program {
        case .log: Self.title(of: server)
        case .shell: "shell · \(server)"
        }
    }

    /// The folder the pane starts in, as its window names it.
    package var shownFolder: String {
        switch program {
        case .log: "~/.drakkar-host/scratch"
        case .shell: "~"
        }
    }

    /// The program of Logs: the host's log as it grows, its last lines first, from the server's Scratch folder, which
    /// it makes as the host does; `-F` follows the file the log's rotation starts anew.
    package static let followHostLog = [
        "/bin/sh", "-c",
        "mkdir -p -m 700 \"$HOME/.drakkar-host/scratch\" && cd \"$HOME/.drakkar-host/scratch\" "
            + "&& exec tail -F -n 200 \"$HOME/.drakkar-host/logs/drakkar-host.log\"",
    ]

    /// `drakkar-host log · dev-4`: the title of the log's tab and window.
    package static func title(of server: String) -> String {
        "drakkar-host log · \(server)"
    }

    /// The pane of `server`, its log or its shell, `nil` when none is open.
    package func pane(of server: String) -> PaneModel? {
        panes[server]
    }

    /// The server of `pane`, `nil` for a pane not of these.
    package func server(of pane: PaneModel) -> String? {
        panes.first { $0.value === pane }?.key
    }

    /// Every live pane.
    package var allPanes: [PaneModel] {
        Array(panes.values)
    }

    /// Opens the program of the panes (the host's log, or the login shell) on `server` in a session there, or hands back
    /// the one open.
    ///
    /// - Returns: The pane; `nil` while the server does not answer.
    package func open(on server: String) -> PaneModel? {
        if let pane = panes[server] { return pane }
        guard let app, app.machines.link(of: server) != nil, let reach = app.machines.reached[server] else {
            return nil
        }
        let folder =
            switch program {
            case .log: reach.home.appending(path: ".drakkar-host/scratch", directoryHint: .isDirectory)
            case .shell: reach.home
            }
        let pane = PaneModel(kind: .shell, directory: folder)
        pane.prepareForStart()
        pane.isStarting = false
        pane.status = .idle
        panes[server] = pane
        start(pane, on: server)
        return pane
    }

    /// Retry of a pane whose session did not start: its session there is asked for again.
    package func retry(_ server: String) {
        guard let pane = panes[server], pane.startFailure != nil else { return }
        pane.startFailure = nil
        pane.serverStartFailure = nil
        start(pane, on: server)
    }

    /// Opens the pane's session on `server` and attaches `pane` to it; a session the server does not open leaves the
    /// pane with why, for Retry.
    private func start(_ pane: PaneModel, on server: String) {
        guard let app, let client = app.machines.link(of: server)?.client, let reach = app.machines.reached[server],
            let terminals = app.services.serverTerminals
        else {
            failed(pane, .refused(HostError.offline.words))
            return
        }
        let size = TerminalSize(grid: pane.terminalGrid)
        let params = TerminalOpenParams(
            cwd: reach.home.path(percentEncoded: false),
            command: program == .log ? Self.followHostLog : nil,
            environment: [:],
            size: size
        )
        Task { [weak self, weak pane] in
            let session: TerminalSessionID
            do {
                guard case .session(let opened) = try await client.call(.terminalOpen, params) else { return }
                session = opened
            } catch {
                hostLogLog.error("The server did not open the session of a log or shell: \(String(describing: error))")
                // Re-check after await: the window may have closed meanwhile.
                guard let self, let pane, self.panes[server] === pane else { return }
                let words = (error as? HostError)?.words ?? String(describing: error)
                self.failed(pane, .refused(words))
                return
            }
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let pane, self.panes[server] === pane else {
                ProjectStore.close(session, on: client)
                return
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                ProjectStore.close(session, on: client)
                // A terminal not attached here says only that it did not start, as a pane's own does.
                if self.panes[server] === pane { self.failed(pane, nil) }
                return
            }
            guard self.panes[server] === pane else {
                await terminals.release(pane: pane.id)
                ProjectStore.close(session, on: client)
                return
            }
            pane.serverSession = ServerSession(id: session, client: client)
            pane.command = command
            pane.generation += 1
        }
    }

    /// The pane's session did not start: the window says why, with Retry.
    private func failed(_ pane: PaneModel, _ failure: ServerStartFailure?) {
        pane.startFailure = Date()
        pane.serverStartFailure = failure
        pane.generation += 1
    }

    /// Closes the pane of `server`: its session there ends.
    package func close(_ server: String) {
        guard let pane = panes.removeValue(forKey: server) else { return }
        app?.endServerSessions(of: [pane])
    }
}
