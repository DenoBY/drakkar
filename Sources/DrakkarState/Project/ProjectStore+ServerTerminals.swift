import DrakkarModel
import DrakkarProtocol
import Foundation
import os

private nonisolated let serverTerminalLog = Logger(subsystem: "dev.drakkar", category: "terminal")

/// The terminals of a server's place: the shell runs in a session of the server's host, and the pane's surface
/// runs the helper that attaches to it.
extension ProjectStore {
    /// Opens the login shell of the place's server in a session there and gives `pane` the command that shows it.
    ///
    /// - Parameters:
    ///   - pane: The pane, whose folder is on the server.
    ///   - environment: What the pane's workspace adds to the shell's variables.
    func openServerShell(in pane: PaneModel, environment: [String: String]) {
        app?.endServerSessions(of: [pane])
        pane.command = nil
        guard let (_, client) = services.server, let terminals = services.serverTerminals else { return }
        let generation = pane.generation
        let size = TerminalSize(grid: pane.terminalGrid)
        let params = TerminalOpenParams(
            cwd: pane.directory.path(percentEncoded: false),
            command: nil,
            environment: environment,
            size: size
        )
        Task { [weak self, weak pane] in
            let session: TerminalSessionID
            do {
                guard case .session(let opened) = try await client.call(.terminalOpen, params) else { return }
                session = opened
            } catch {
                serverTerminalLog.error("The server did not open a shell: \(String(describing: error))")
                return
            }
            // Re-check after await: the pane may have closed, or started another process, meanwhile.
            guard let self, let pane, pane.generation == generation, self.tab(of: pane) != nil else {
                Self.close(session, on: client)
                return
            }
            guard let command = await terminals.attach(pane: pane.id, to: session, on: client, size: size) else {
                Self.close(session, on: client)
                return
            }
            guard pane.generation == generation, self.tab(of: pane) != nil else {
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
                serverTerminalLog.error("The server did not end a session: \(String(describing: error))")
            }
        }
    }
}

/// A session on a server a pane's surface shows, and the client of that server's host.
package nonisolated struct ServerSession: Sendable {
    package var id: TerminalSessionID
    package var client: HostClient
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
                ProjectStore.close(session.id, on: session.client)
            }
        }
    }
}
