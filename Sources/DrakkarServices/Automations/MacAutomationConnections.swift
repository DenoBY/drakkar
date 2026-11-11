import DrakkarCore
import DrakkarModel
import Foundation

/// This Mac's connections and their secrets in Keychain, as a host's scheduler of automations reaches them.
package struct MacAutomationConnections: AutomationConnectionSource {
    private let folder: AppSupportFolder
    private let connections: ConnectionsConfig
    private let program: String

    /// Creates the source.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder, which the subcommands of a run work on.
    ///   - connections: The connections.
    ///   - program: The path of Drakkar's own binary, which a run's servers and `ssh` start from.
    package init(folder: AppSupportFolder, connections: ConnectionsConfig, program: String) {
        self.folder = folder
        self.connections = connections
        self.program = program
    }

    package func stands(_ automation: Automation) async -> Bool {
        let snapshot = await connections.snapshot()
        if snapshot.missingConnection(ofTools: automation.tools) != nil { return true }
        let unreachable = snapshot.unreachable(
            tools: automation.tools,
            secretFrom: automation.secretFrom,
            projectPath: automation.projectPath
        )
        if unreachable != nil { return true }
        return automation.secretFrom.map { snapshot.entry(named: $0) == nil } ?? false
    }

    package func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {
        do throws(ConnectionRefusal) {
            try await AutomationAgentServers.checkReach(of: automation, connections: connections)
        } catch {
            throw AutomationConnectionRefusal(error.description)
        }
    }

    package func tools(of automation: Automation) async -> [AgentHeadlessTool] {
        AutomationAgentServers.tools(of: automation, folders: await connections.snapshot().folderNames)
    }

    package func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal)
        -> [AgentMCPServer]
    {
        do throws(ConnectionRefusal) {
            let servers = try await AutomationAgentServers.servers(
                of: automation,
                run: run,
                folder: folder,
                connections: connections,
                program: program
            )
            return AutomationAgentServers.labeling(servers, run: run.uuidString.lowercased(), program: program)
        } catch {
            throw AutomationConnectionRefusal(error.description)
        }
    }

    package func turnedOff(for automation: Automation) async -> [String] {
        let snapshot = await connections.snapshot()
        let turnedOn = Set(
            automation.tools.compactMap { name -> String? in
                guard case .mcp(let server, _)? = AgentHeadlessTool(name: name, folders: snapshot.folderNames) else {
                    return nil
                }
                return server
            }
        )
        return snapshot.entries.compactMap { entry -> String? in
            guard let connection = entry.allowed, connection.kind != .secret, !turnedOn.contains(entry.name) else {
                return nil
            }
            return entry.name
        }
    }

    package func scriptSecrets(of automation: Automation) async throws(AutomationConnectionRefusal)
        -> AutomationScriptSecrets?
    {
        guard let name = automation.secretFrom else { return nil }
        do throws(ConnectionRefusal) {
            let connection = try await connections.allowedConnection(named: name)
            var secrets = try await connections.secrets.select(for: connection)
            let sshName: String? = if case .ssh = connection.kind { name } else { nil }
            // A plain secret in a folder reaches scripts under its folder's env name, not its own.
            if connection.kind == .secret, let value = secrets.values[connection.shortName] {
                secrets = ConnectionSecretSet(values: [ConnectionName.envName(of: connection.name): value])
            }
            // The key of an SSH connection stays with Drakkar: the `ssh` in PATH uses it for the script.
            return AutomationScriptSecrets(
                variables: secrets.values.filter { $0.key != ConnectionSecrets.sshKeyName },
                hidden: Array(secrets.values.values),
                sshName: sshName
            )
        } catch {
            throw AutomationConnectionRefusal(error.description)
        }
    }

    package func sshNames(of automation: Automation) async -> [String] {
        var names: [String] = []
        let folders = await connections.snapshot().folderNames
        for tool in automation.tools.compactMap({ AgentHeadlessTool(name: $0, folders: folders) }) {
            guard case .mcp(let server, _) = tool, server != AutomationInboxTools.serverName,
                !names.contains(server)
            else { continue }
            if let connection = try? await connections.allowedConnection(named: server), case .ssh = connection.kind {
                names.append(server)
            }
        }
        return names
    }

    package func writeSSHCommand(for names: [String], in folder: URL) throws {
        try SSHScriptWrapper.write(in: folder, connections: names, program: program, supportFolder: self.folder)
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
