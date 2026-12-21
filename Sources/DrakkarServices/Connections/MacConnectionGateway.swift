import DrakkarLocalFiles
import DrakkarModel

extension MachineConnectionGateway {
    /// This Mac's gateway: the last allowed config, the values of Keychain, and SSH hosts through
    /// ``SSHConnectionRunner``, whose key never leaves Drakkar.
    ///
    /// The Keychain of `config` refuses dialogs in a process that runs in the background.
    package static func mac(
        config: ConnectionsConfig,
        client: MCPClient,
        ssh: SSHConnectionRunner,
        journal: ConnectionCallJournal? = nil,
        callLimit: Duration = paneCallLimit,
        idleLimit: Duration = idleLimit
    ) -> MachineConnectionGateway {
        MachineConnectionGateway(
            program: "Drakkar",
            connections: MacGatewayConnections(config: config),
            servers: client.signingIn(with: config.signIns),
            ssh: MacGatewaySSH(config: config, runner: ssh),
            journal: journal,
            log: DrakkarLog(.automations),
            callLimit: callLimit,
            idleLimit: idleLimit
        )
    }
}

private struct MacGatewayConnections: GatewayConnections {
    let config: ConnectionsConfig

    func reaches(_ connection: String, as target: ConnectionTarget) async -> Bool {
        let snapshot = await config.snapshot()
        return snapshot.entry(named: connection) != nil && snapshot.reaches(connection, as: .agent(target))
    }

    func connection(named name: String) async throws(ConnectionCallRefusal) -> Connection {
        do throws(ConnectionRefusal) {
            return try await config.allowedConnection(named: name)
        } catch {
            throw ConnectionCallRefusal(ErrorText.of(error))
        }
    }

    func resolved(named name: String) async throws(ConnectionCallRefusal) -> ResolvedConnection {
        do throws(ConnectionRefusal) {
            return try await config.resolved(named: name)
        } catch {
            throw ConnectionCallRefusal(ErrorText.of(error))
        }
    }
}

private struct MacGatewaySSH: GatewaySSH {
    let config: ConnectionsConfig
    let runner: SSHConnectionRunner

    func exec(
        _ connection: String,
        command: String,
        timeout: Duration
    ) async -> Result<ProcessResult, SSHExecFailure> {
        do throws(SSHExecError) {
            return .success(try await runner.exec(connection: connection, command: command, timeout: timeout))
        } catch {
            return .failure(error.failure)
        }
    }

    func transfer(
        _ connection: String,
        _ transfer: SSHFileTool.Transfer
    ) async -> Result<SSHFileTool.Copied, SSHExecFailure> {
        do throws(SSHExecError) {
            return .success(try await runner.transfer(connection: connection, transfer))
        } catch {
            return .failure(error.failure)
        }
    }

    func place(of connection: String) async -> ConnectionFailure.SSHPlace? {
        guard case .ssh(let server)? = try? await config.allowedConnection(named: connection).kind else { return nil }
        return SSHConnectionRunner.place(of: server)
    }
}
