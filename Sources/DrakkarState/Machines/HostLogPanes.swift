import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

private nonisolated let hostLogLog = DrakkarLog(.machines)

/// Panes of a server in no tab and no project, one per server: Logs of Settings › Machines, or a shell.
///
/// For a server no open project has a place on: the log's session follows the host's log in the server's home; a
/// second set of them is the shells of Open terminal on <server> of a move, in the server's home.
///
/// As for Scratch, project statuses, flows and Drakkar's tools never see these panes; closing the window or the
/// tab ends their sessions, and so does quitting (``ServerAgents/endServerShells()``).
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

    @ObservationIgnored weak var app: (any HostLogPanesApp)?

    init(program: Program = .log) {
        self.program = program
    }

    /// The title of the tab and the window of the pane on `server`: `Drakkar log · dev-4`, `shell · dev-4`.
    package func title(on server: String) -> String {
        switch program {
        case .log: Self.title(of: server)
        case .shell: "shell · \(server)"
        }
    }

    /// The folder the pane starts in, as its window names it.
    package let shownFolder = "~"

    /// The program of Logs on the server `reach` tells of: its host's `log --follow`, the log's last lines, then each
    /// line added, as its time on this Mac's clock, its level and its message.
    ///
    /// - Parameters:
    ///   - reach: The server, its home and its host's build.
    ///   - zone: The zone of this Mac's clock; its offset now stands in on a server without the zone's rules.
    /// - Returns: The program and its arguments; `nil` while the host's build is not known.
    package static func followLog(on reach: ServerReach, zone: TimeZone = .current) -> [String]? {
        guard let build = reach.build else { return nil }
        let host = reach.home.appending(path: ".drakkar-host/bin/\(build)/drakkar-host").path(percentEncoded: false)
        return [
            host, "log", "--follow", "--time-zone", zone.identifier, "--utc-offset", String(zone.secondsFromGMT()),
        ]
    }

    /// `Drakkar log · dev-4`: the title of the log's tab and window.
    package static func title(of server: String) -> String {
        "Drakkar log · \(server)"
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
        if program == .log, reach.build == nil { return nil }
        let pane = PaneModel(kind: .shell, directory: reach.home)
        pane.prepareForStart()
        pane.isStarting = false
        pane.status = .idle
        panes[server] = pane
        start(pane, on: server)
        return pane
    }

    /// Retry of a pane whose session did not start: its session there is asked for again.
    package func retry(_ server: String) {
        guard let pane = panes[server], pane.launch.failure != nil else { return }
        pane.launch.failure = nil
        pane.launch.serverFailure = nil
        start(pane, on: server)
    }

    /// Opens the pane's session on `server` and attaches `pane` to it; a session the server does not open leaves the
    /// pane with why, for Retry.
    private func start(_ pane: PaneModel, on server: String) {
        guard let app, let client = app.machines.link(of: server)?.client, let reach = app.machines.reached[server],
            let terminals = app.services.serverTerminals, program == .shell || reach.build != nil
        else {
            failed(pane, .refused(HostError.offline.sentence))
            return
        }
        let command = program == .log ? Self.followLog(on: reach) : nil
        let size = TerminalSize(grid: pane.terminalGrid)
        let params = TerminalOpenParams(
            cwd: reach.home.path(percentEncoded: false),
            command: command,
            environment: [:],
            size: size
        )
        Task { [weak self, weak pane] in
            let session: TerminalSessionID
            do {
                guard case .session(let opened) = try await client.call(.terminalOpen, params) else { return }
                session = opened
            } catch {
                hostLogLog.error("The server did not open the session of a log or shell", error: error)
                // Re-check after await: the window may have closed meanwhile.
                guard let self, let pane, self.panes[server] === pane else { return }
                let words = ErrorText.of(error)
                self.failed(pane, .refused(words))
                return
            }
            // Re-check after await: the window may have closed meanwhile.
            guard let self, let pane, self.panes[server] === pane else {
                PanePrograms.close(session, on: client)
                return
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                PanePrograms.close(session, on: client)
                // A terminal not attached here says only that it did not start, as a pane's own does.
                if self.panes[server] === pane { self.failed(pane, nil) }
                return
            }
            guard self.panes[server] === pane else {
                await terminals.release(pane: pane.id)
                PanePrograms.close(session, on: client)
                return
            }
            pane.serverSession = ServerSession(id: session, client: client)
            pane.command = command
            pane.generation += 1
        }
    }

    /// The pane's session did not start: the window says why, with Retry.
    private func failed(_ pane: PaneModel, _ failure: ServerStartFailure?) {
        pane.launch.failure = Date()
        pane.launch.serverFailure = failure
        pane.generation += 1
    }

    /// The server named `old` is named `new` now: its pane stays its own.
    func renamed(_ old: String, to new: String) {
        if let pane = panes.removeValue(forKey: old) { panes[new] = pane }
    }

    /// Closes the pane of `server`: its session there ends.
    package func close(_ server: String) {
        guard let pane = panes.removeValue(forKey: server) else { return }
        app?.serverAgentsApp.endServerSessions(of: [pane])
    }
}

@MainActor
protocol HostLogPanesApp: AnyObject {
    var machines: MachineStore { get }
    var services: StoreServices { get }
    var serverAgentsApp: any ProjectServerAgentsApp { get }
}

extension AppStore: HostLogPanesApp {}
