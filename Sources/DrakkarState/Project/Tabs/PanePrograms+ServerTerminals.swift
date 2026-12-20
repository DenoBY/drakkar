import DrakkarModel
import DrakkarProtocol
import Foundation

private nonisolated let serverTerminalLog = DrakkarLog(.terminal)

/// The terminals of a server's place: the shell runs in a session of the server's host, and the pane's surface
/// runs the helper that attaches to it.
extension PanePrograms {
    /// Opens the login shell of the place's server in a session there and gives `pane` the command that shows it.
    ///
    /// - Parameters:
    ///   - pane: The pane, whose folder is on the server.
    ///   - environment: What the pane's workspace adds to the shell's variables.
    ///   - program: What the session runs in place of the login shell, `nil` for the shell.
    func openServerShell(in pane: PaneModel, environment: [String: String], program: [String]? = nil) {
        app?.endServerSessions(of: [pane])
        pane.command = nil
        guard let (_, client) = services.server, let terminals = services.serverTerminals else { return }
        let generation = pane.generation
        let size = TerminalSize(grid: pane.terminalGrid)
        let params = TerminalOpenParams(
            cwd: pane.directory.path(percentEncoded: false),
            command: program,
            environment: environment,
            size: size
        )
        Task { [weak self, weak pane] in
            let session: TerminalSessionID
            do {
                guard case .session(let opened) = try await client.call(.terminalOpen, params) else { return }
                session = opened
            } catch {
                serverTerminalLog.error("The server did not open a shell", error: error)
                return
            }
            // Re-check after await: the pane may have closed, or started another process, meanwhile.
            guard let self, let pane, pane.generation == generation, self.model.tab(of: pane) != nil else {
                Self.close(session, on: client)
                return
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                Self.close(session, on: client)
                return
            }
            guard pane.generation == generation, self.model.tab(of: pane) != nil else {
                await terminals.release(pane: pane.id)
                Self.close(session, on: client)
                return
            }
            pane.serverSession = ServerSession(id: session, client: client)
            pane.command = command
            pane.generation += 1
        }
    }

    nonisolated static func close(_ session: TerminalSessionID, on client: HostClient) {
        Task {
            do {
                _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: session))
            } catch {
                serverTerminalLog.error("The server did not end a session", error: error)
            }
        }
    }
}

extension ProjectTabs {
    /// Opens a tab in the place's main checkout whose session on the server runs `program`, such as the host's log for
    /// Logs of Settings › Machines; once the program ends, Enter starts the login shell there as in any shell tab.
    ///
    /// - Parameters:
    ///   - program: What the session runs.
    ///   - title: The tab's name, `nil` for the one its terminal gives it.
    /// - Returns: The tab; `nil` for a place on this Mac.
    @discardableResult
    package func openServerProgram(_ program: [String], title: String? = nil) -> TabModel? {
        guard model.isServerPlace else { return nil }
        let tab = TabModel(workspacePath: model.main.path)
        tab.rename(title)
        let pane = PaneModel(kind: .shell, directory: model.main.path)
        tab.add(pane, beside: nil, axis: .sideBySide)
        model.tabs.append(tab)
        pane.prepareForStart()
        pane.isStarting = false
        pane.status = .idle
        programs.openServerShell(in: pane, environment: [:], program: program)
        activate(tab)
        return tab
    }
}

/// A session on a server a pane's surface shows, and the client of that server's host.
package nonisolated struct ServerSession: Sendable {
    package var id: TerminalSessionID
    package var client: HostClient

    /// How long a close waits for the host to tell what runs in a session.
    package static let foregroundWait: Duration = .seconds(2)

    /// What runs in front of the session's shell on the server, as its host tells: the helper that shows it on this
    /// Mac is no program of the user's.
    ///
    /// - Parameter limit: How long to wait for the host.
    /// - Returns: The foreground; `nil` when the host did not answer within `limit`.
    package func foreground(within limit: Duration = foregroundWait) async -> PaneForeground? {
        let client = client
        let params = TerminalForegroundParams(sessionId: id)
        let told = await TimeLimit.run(within: limit) { () async -> PaneForeground? in
            guard let told = try? await client.call(.terminalForeground, params) else { return nil }
            switch told {
            case .prompt: return .prompt
            case .program(let program): return .serverProgram(ProcessArguments.commandLine(program.arguments))
            }
        }
        return told ?? nil
    }
}

extension PaneModel {
    /// Shows the pane's session on a server through `client` in place of `old`, the server's client before it.
    ///
    /// The surface stays and attaches through the new client. A pane whose session is not through `old` stays as it is.
    func moveSession(from old: HostClient, to client: HostClient, terminals: (any ServerTerminals)?) {
        guard serverSession?.client === old else { return }
        serverSession?.client = client
        let id = id
        Task { await terminals?.move(pane: id, to: client) }
    }
}

extension AppStore {
    /// Ends the sessions on servers `panes` showed: they closed or run another process.
    func endServerSessions(of panes: [PaneModel]) {
        let terminals = services.serverTerminals
        for pane in panes {
            guard let session = pane.serverSession else { continue }
            pane.serverSession = nil
            let id = pane.id
            Task {
                await terminals?.release(pane: id)
                PanePrograms.close(session.id, on: session.client)
            }
        }
    }
}
