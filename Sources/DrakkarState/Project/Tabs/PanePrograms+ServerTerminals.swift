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
        app?.serverAgentsApp.endServerSessions(of: [pane])
        pane.command = nil
        guard let (_, client) = services.server, let terminals = services.serverTerminals else { return }
        let generation = pane.generation
        Task { [weak self] in
            do {
                try await pane.openServerSession(
                    running: program,
                    environment: environment,
                    on: client,
                    through: terminals
                ) {
                    guard let self else { return false }
                    return pane.generation == generation && self.model.tab(of: pane) != nil
                }
            } catch {
                serverTerminalLog.error("The server did not open a shell", error: error)
            }
        }
    }

    nonisolated static func close(
        _ session: TerminalSessionID,
        on client: HostClient,
        log: DrakkarLog = serverTerminalLog
    ) {
        Task { [weak client] in
            guard let connections = await client?.connections() else { return }
            var isRepeat = false
            for await _ in connections {
                guard let client else { return }
                do throws(HostError) {
                    _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: session))
                    return
                } catch {
                    if isRepeat, error == .notFound { return }
                    log.error("The server did not end a session", error: error)
                    guard [.offline, .outcomeUnknown].contains(error) else { return }
                    isRepeat = true
                }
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

struct ServerSessionNotShown: Error, UserFacingError {
    let sentence = "This Mac could not show the server's terminal."
}

extension PaneModel {
    /// Opens a session in the pane's folder on the server `client` reaches and gives the pane the command that shows
    /// it.
    ///
    /// - Parameters:
    ///   - program: What the session runs in place of the login shell, `nil` for the shell.
    ///   - environment: What the shell's variables get besides the server's own.
    ///   - client: The client of the server's host.
    ///   - terminals: Shows the server's sessions on this Mac.
    ///   - isWanted: Whether the pane still waits for the session: one that closed or runs something else meanwhile
    ///     does not, and the session ends again.
    /// - Throws: The server's refusal, or ``ServerSessionNotShown``.
    func openServerSession(
        running program: [String]? = nil,
        environment: [String: String] = [:],
        on client: HostClient,
        through terminals: any ServerTerminals,
        isWanted: () -> Bool
    ) async throws {
        let size = TerminalSize(grid: terminalGrid)
        let params = TerminalOpenParams(
            cwd: directory.path(percentEncoded: false),
            command: program,
            environment: environment,
            size: size
        )
        guard case .session(let session) = try await client.call(.terminalOpen, params) else {
            throw ServerSessionNotShown()
        }
        guard isWanted() else {
            PanePrograms.close(session, on: client)
            return
        }
        let attached = await terminals.attach(pane: id, to: session, on: client, size: size)
        guard isWanted() else {
            if attached != nil { await terminals.release(pane: id) }
            PanePrograms.close(session, on: client)
            return
        }
        guard let attached else {
            PanePrograms.close(session, on: client)
            throw ServerSessionNotShown()
        }
        serverSession = ServerSession(id: session, client: client)
        command = attached
        generation += 1
    }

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
