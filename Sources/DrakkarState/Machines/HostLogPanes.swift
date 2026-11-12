import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation
import os

private nonisolated let hostLogLog = Logger(subsystem: "dev.drakkar", category: "machines")

/// Logs of Settings › Machines for a server no open project has a place on: a pane per server, in no tab and no
/// project, whose session there follows the host's log from the server's Scratch folder.
///
/// As for Scratch, project statuses, flows and Drakkar's tools never see these panes; closing the window or the
/// tab ends their sessions, and so does quitting (``AppStore/endServerShells()``).
@MainActor
@Observable
package final class HostLogPanes {
    /// The live panes, by the server's name.
    private var panes: [String: PaneModel] = [:]

    @ObservationIgnored weak var app: AppStore?

    init() {}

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

    /// The pane of the log of `server`, `nil` when none is open.
    package func pane(of server: String) -> PaneModel? {
        panes[server]
    }

    /// The server of `pane`, `nil` for a pane of no log.
    package func server(of pane: PaneModel) -> String? {
        panes.first { $0.value === pane }?.key
    }

    /// Every live pane.
    package var allPanes: [PaneModel] {
        Array(panes.values)
    }

    /// Opens the log of the host of `server` in a session there, or hands back the one open.
    ///
    /// - Returns: The pane; `nil` while the server does not answer.
    package func open(on server: String) -> PaneModel? {
        if let pane = panes[server] { return pane }
        guard let app, let client = app.machines.link(of: server)?.client, let reach = app.machines.reached[server],
            let terminals = app.services.serverTerminals
        else { return nil }
        let folder = reach.home.appending(path: ".drakkar-host/scratch", directoryHint: .isDirectory)
        let pane = PaneModel(kind: .shell, directory: folder)
        pane.prepareForStart()
        pane.isStarting = false
        pane.status = .idle
        panes[server] = pane
        let size = TerminalSize(grid: pane.terminalGrid)
        let params = TerminalOpenParams(
            cwd: reach.home.path(percentEncoded: false),
            command: Self.followHostLog,
            environment: [:],
            size: size
        )
        Task { [weak self, weak pane] in
            let session: TerminalSessionID
            do {
                guard case .session(let opened) = try await client.call(.terminalOpen, params) else { return }
                session = opened
            } catch {
                hostLogLog.error("The server did not open its host's log: \(String(describing: error))")
                return
            }
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let pane, self.panes[server] === pane else {
                ProjectStore.close(session, on: client)
                return
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                ProjectStore.close(session, on: client)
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
        return pane
    }

    /// Closes the log of `server`: its session there ends.
    package func close(_ server: String) {
        guard let pane = panes.removeValue(forKey: server) else { return }
        app?.endServerSessions(of: [pane])
    }
}
