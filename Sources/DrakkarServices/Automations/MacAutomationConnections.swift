import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// This Mac's connections and their secrets in Keychain, as a host's scheduler of automations reaches them.
///
/// A run's agent gets none of them in its config: Drakkar's own server of the run calls what it turned on through a
/// gateway of its own (``gateway(forRun:)``), and the plain secrets turned on are in its environment and its scripts'.
package struct MacAutomationConnections: AutomationConnectionSource {
    private let folder: AppSupportFolder
    private let connections: ConnectionsConfig
    private let program: String

    /// Creates the source.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder, which the subcommands of a run work on.
    ///   - connections: The connections.
    ///   - program: The path of Drakkar's own binary, which a run's server and `ssh` start from.
    package init(folder: AppSupportFolder, connections: ConnectionsConfig, program: String) {
        self.folder = folder
        self.connections = connections
        self.program = program
    }

    package func stands(_ automation: Automation) async -> Bool {
        let snapshot = await connections.snapshot()
        let reach = ConnectionReach.project(automation.projectPath)
        return automation.connectionNames(folders: snapshot.folderNames).contains { name in
            snapshot.entry(named: name) == nil || snapshot.boundElsewhere(name, against: reach) != nil
        }
    }

    package func unboundConnection(of tools: [String], projectPath: String?) async -> String? {
        await connections.snapshot().unreachable(tools: tools, projectPath: projectPath)?.connection
    }

    package func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {
        do throws(ConnectionRefusal) {
            try await AutomationAgentServers.checkReach(of: automation, connections: connections)
        } catch {
            throw AutomationConnectionRefusal(ErrorText.of(error))
        }
    }

    package func tools(of automation: Automation) async -> [AgentHeadlessTool] {
        AutomationAgentServers.tools(of: automation, folders: await connections.snapshot().folderNames)
    }

    package func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal)
        -> [AgentMCPServer]
    {
        do throws(ConnectionRefusal) {
            return try await AutomationAgentServers.servers(
                of: automation,
                run: run,
                folder: folder,
                connections: connections,
                program: program
            )
        } catch {
            throw AutomationConnectionRefusal(ErrorText.of(error))
        }
    }

    package func secrets(of automation: Automation) async throws(AutomationConnectionRefusal)
        -> AutomationScriptSecrets
    {
        let names = automation.turnedOnSecrets
        let pick = ConnectionEnv.pick(names: names)
        if let (variable, clashing) = pick.clashes.min(by: { $0.key < $1.key }) {
            throw AutomationConnectionRefusal(
                "\(clashing.joined(separator: " and ")) both go in $\(variable): turn one of them off in Tools."
            )
        }
        var secrets = AutomationScriptSecrets()
        for (variable, name) in pick.connections {
            do throws(ConnectionRefusal) {
                let connection = try await connections.allowedConnection(named: name)
                // An old `secret_from` of an SSH connection turned on its `ssh` for scripts, nothing in the env.
                guard connection.kind == .secret else { continue }
                let values = try await connections.secrets.select(for: connection)
                guard let value = values.values[connection.shortName] else {
                    throw ConnectionRefusal.secretMissing(connection: name, secret: connection.shortName)
                }
                secrets.variables[variable] = value
                secrets.hidden.append(value)
            } catch {
                throw AutomationConnectionRefusal(ErrorText.of(error))
            }
        }
        return secrets
    }

    package func connectionServers(of automation: Automation) async -> [String] {
        automation.connectionServers(folders: await connections.snapshot().folderNames)
    }

    package func gateway(forRun run: UUID) -> any ConnectionGateway {
        let processes = SystemProcessRunner()
        return MachineConnectionGateway.mac(
            config: connections,
            client: MCPClient(directory: folder.url),
            ssh: SSHConnectionRunner(
                folder: folder,
                connections: connections,
                processes: processes,
                runLabel: run.uuidString.lowercased()
            ),
            journal: ConnectionServices.callJournal(of: folder),
            callLimit: AutomationConnectionLimits.callLimit
        )
    }

    package func turnedOff(for automation: Automation) async -> [String] {
        let snapshot = await connections.snapshot()
        let turnedOn = Set(automation.connectionServers(folders: snapshot.folderNames))
        return snapshot.entries.compactMap { entry -> String? in
            guard let connection = entry.allowed, connection.kind != .secret, !turnedOn.contains(entry.name) else {
                return nil
            }
            return entry.name
        }
    }

    package func sshNames(of automation: Automation) async -> [String] {
        let folders = await connections.snapshot().folderNames
        var names: [String] = []
        for name in automation.connectionNames(folders: folders)
        where !names.contains(name) && automation.scriptsRunCommands(on: name) {
            if let connection = try? await connections.allowedConnection(named: name), case .ssh = connection.kind {
                names.append(name)
            }
        }
        return names
    }

    package func writeSSHCommand(for names: [String], in folder: URL) throws {
        try Self.sshCommand(for: names, program: program, supportFolder: self.folder).write(in: folder)
    }

    /// The `ssh` of a script: `mcp:ssh` of Drakkar's binary at `program`, on the data folder `supportFolder`.
    static func sshCommand(
        for names: [String],
        program: String,
        supportFolder: AppSupportFolder
    ) -> AutomationSSHCommand {
        AutomationSSHCommand(
            names: names,
            program: program,
            subcommand: ConnectionCommand.ssh,
            environment: [DrakkarEnvironment.supportFolder: PathKey.plain(supportFolder.url)]
        )
    }

    package func removeLeftovers(olderThan moment: Date) {
        // A call's private key lives as long as the call: whatever is older was left by a crash.
        let keys = SSHConnectionRunner.keysFolder(in: MacAutomationFiles(folder: folder))
        let manager = FileManager.default
        for name in (try? manager.contentsOfDirectory(atPath: keys.path(percentEncoded: false))) ?? [] {
            let item = keys.appending(path: name)
            let date = try? manager.attributesOfItem(atPath: item.path(percentEncoded: false))[.modificationDate]
            guard let date = date as? Date, date < moment else { continue }
            try? manager.removeItem(at: item)
        }
    }
}
