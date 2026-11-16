import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The connections a server's runs reach: the copy of the Mac's the server keeps (``ConnectionStore``), with the
/// secrets' values the Mac sent.
///
/// A run's stdio server starts as `drakkar-host mcp-launch <connection>`, which takes its own values, and an HTTP
/// server gets them in its headers, as on the Mac. An SSH connection reaches its host from here with the key at the
/// path this server has for it (`drakkar-host mcp-ssh <connection>`); without one, a run that takes it is refused.
package struct ServerAutomationConnections: AutomationConnectionSource {
    /// The subcommand that starts a connection's stdio server with its values.
    package static let launchCommand = "mcp-launch"
    /// The subcommand of a run's own server.
    package static let runCommand = "mcp-run"
    /// The subcommand of an SSH connection's server, and with `--exec` of one command of a script.
    package static let sshCommand = "mcp-ssh"

    private let store: ConnectionStore
    private let program: String
    private let log: any HostLog

    /// Creates the source.
    ///
    /// - Parameters:
    ///   - store: The connections the server keeps.
    ///   - program: The path of `drakkar-host`, which a run's servers start from.
    ///   - log: Where a store that does not read is told.
    package init(store: ConnectionStore, program: String, log: any HostLog) {
        self.store = store
        self.program = program
        self.log = log
    }

    /// Why a run is refused when the server's connections do not read.
    private static let unreadable = AutomationConnectionRefusal("Drakkar could not read this server's connections.")

    /// A kept connection as a run uses it.
    private struct Kept {
        enum Kind {
            case stdio(MCPStdioServer)
            case http(MCPHTTPServer)
            case ssh(SSHTarget)
            case secret
        }

        var name: String
        var kind: Kind
        /// The agents it goes to: the roots here of its projects, and Scratch.
        var binding: ConnectionBinding

        /// The folder it is in, `nil` for the top level: `primrose` of `primrose.landing`.
        var folder: String? { name.firstIndex(of: ".").map { String(name[..<$0]) } }

        /// The name within its folder.
        var shortName: String { name.firstIndex(of: ".").map { String(name[name.index(after: $0)...]) } ?? name }

        /// The secrets its settings refer to as `${NAME}`; a plain secret names itself.
        var secretNames: [String] {
            switch kind {
            case .stdio(let server):
                ([server.command] + server.args + server.env.keys.sorted().compactMap { server.env[$0] })
                    .flatMap(SecretReference.names(in:))
            case .http(let server):
                ([server.url] + server.headers.keys.sorted().compactMap { server.headers[$0] })
                    .flatMap(SecretReference.names(in:))
            case .ssh: []
            case .secret: [shortName]
            }
        }

        /// Whether an automation of the project at `projectPath` may take it: one bound to no one, or to its project.
        func reaches(_ projectPath: String?) -> Bool {
            guard !binding.isEmpty else { return true }
            guard let projectPath else { return false }
            return binding.includes(.project(projectPath), by: SyncedConnection.rootKey)
        }

        init?(_ synced: SyncedConnection) {
            name = synced.name
            binding = synced.binding
            let definition = synced.definition
            if definition["kind"]?.stringValue == "ssh" {
                guard let host = definition["host"]?.stringValue, let user = definition["user"]?.stringValue else {
                    return nil
                }
                kind = .ssh(
                    SSHTarget(
                        host: host,
                        port: definition["port"]?.intValue ?? 22,
                        user: user,
                        keyPath: synced.keyPath,
                        machine: synced.machine,
                        knownHosts: synced.knownHosts ?? []
                    )
                )
                return
            }
            switch definition["kind"]?.stringValue {
            case "mcp":
                guard let server = definition["server"] else { return nil }
                if let url = server["url"]?.stringValue {
                    kind = .http(MCPHTTPServer(url: url, headers: Self.strings(server["headers"])))
                } else if let command = server["command"]?.stringValue {
                    let args = server["args"]?.arrayValue?.compactMap(\.stringValue) ?? []
                    kind = .stdio(MCPStdioServer(command: command, args: args, env: Self.strings(server["env"])))
                } else {
                    return nil
                }
            case "secret": kind = .secret
            default: return nil
            }
        }

        private static func strings(_ value: JSONValue?) -> [String: String] {
            (value?.objectValue ?? [:]).compactMapValues(\.stringValue)
        }
    }

    /// The connections kept, by name.
    ///
    /// - Throws: ``AutomationConnectionRefusal`` when the store does not read, which the log tells.
    private func kept() async throws(AutomationConnectionRefusal) -> [String: Kept] {
        do throws(HostError) {
            let list = try await store.list()
            return Dictionary(list.compactMap(Kept.init).map { ($0.name, $0) }) { first, _ in first }
        } catch {
            log.error("The connections of a run do not read", detail: "\(error)")
            throw Self.unreadable
        }
    }

    /// The connections the automation has tools of, each once, Drakkar's own left out.
    private static func serverNames(of automation: Automation, folders: Set<String>) -> [String] {
        var names: [String] = []
        for tool in automation.tools.compactMap({ AgentHeadlessTool(name: $0, folders: folders) }) {
            if case .mcp(let server, _) = tool, server != AutomationInboxTools.serverName, !names.contains(server) {
                names.append(server)
            }
        }
        return names
    }

    private static func folders(of kept: [String: Kept]) -> Set<String> {
        Set(kept.values.compactMap(\.folder))
    }

    /// The first connection the automation names that it cannot have: gone, of a folder bound to another project, or
    /// SSH without a key on this server.
    private func refusal(of automation: Automation, in kept: [String: Kept]) -> AutomationConnectionRefusal? {
        var names = Self.serverNames(of: automation, folders: Self.folders(of: kept))
        if let secret = automation.secretFrom { names.append(secret) }
        for name in names {
            guard let connection = kept[name] else {
                return AutomationConnectionRefusal("There is no connection \(name). Add it in Settings > Connections.")
            }
            guard connection.reaches(automation.projectPath) else {
                return AutomationConnectionRefusal("\(name) is bound to another project")
            }
            if case .ssh(let target) = connection.kind, target.keyPath == nil { return Self.noKey(name, target) }
        }
        return nil
    }

    package func stands(_ automation: Automation) async -> Bool {
        guard let kept = try? await kept() else {
            // Unread connections stand only what names one: the rest runs.
            return automation.secretFrom != nil || !Self.serverNames(of: automation, folders: []).isEmpty
        }
        return refusal(of: automation, in: kept) != nil
    }

    package func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {
        if let refusal = refusal(of: automation, in: try await kept()) { throw refusal }
    }

    package func tools(of automation: Automation) async -> [AgentHeadlessTool] {
        let folders = Self.folders(of: (try? await kept()) ?? [:])
        return AutomationInboxTools.always
            + automation.tools.compactMap { AgentHeadlessTool(name: $0, folders: folders) }
    }

    package func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal)
        -> [AgentMCPServer]
    {
        let kept = try await kept()
        if let refusal = refusal(of: automation, in: kept) { throw refusal }
        let own = MCPStdioServer(command: program, args: [Self.runCommand, "--run", run.uuidString.lowercased()])
        var servers = [AgentMCPServer(name: AutomationInboxTools.serverName, transport: .stdio(own))]
        for name in Self.serverNames(of: automation, folders: Self.folders(of: kept)) {
            guard let connection = kept[name] else { continue }
            switch connection.kind {
            case .stdio:
                let launch = MCPStdioServer(command: program, args: [Self.launchCommand, name])
                servers.append(AgentMCPServer(name: name, transport: .stdio(launch)))
            case .http(let server):
                let values = try await values(of: connection)
                let filled = MCPHTTPServer(
                    url: SecretReference.substituting(in: server.url, values: values),
                    headers: server.headers.mapValues { SecretReference.substituting(in: $0, values: values) }
                )
                servers.append(AgentMCPServer(name: name, transport: .http(filled)))
            case .ssh(let target):
                guard target.keyPath != nil else { throw Self.noKey(name, target) }
                let ssh = MCPStdioServer(command: program, args: [Self.sshCommand, name])
                servers.append(AgentMCPServer(name: name, transport: .stdio(ssh)))
            case .secret:
                throw AutomationConnectionRefusal("\(name) is a plain secret, not a server.")
            }
        }
        return servers
    }

    package func turnedOff(for automation: Automation) async -> [String] {
        let kept = (try? await kept()) ?? [:]
        let turnedOn = Set(Self.serverNames(of: automation, folders: Self.folders(of: kept)))
        return kept.values.filter { connection in
            if case .secret = connection.kind { return false }
            return !turnedOn.contains(connection.name)
        }
        .map(\.name).sorted()
    }

    package func scriptSecrets(of automation: Automation) async throws(AutomationConnectionRefusal)
        -> AutomationScriptSecrets?
    {
        guard let name = automation.secretFrom else { return nil }
        let kept = try await kept()
        guard let connection = kept[name] else {
            throw AutomationConnectionRefusal("There is no connection \(name). Add it in Settings > Connections.")
        }
        if case .ssh(let target) = connection.kind {
            guard target.keyPath != nil else { throw Self.noKey(name, target) }
            // The key stays with `drakkar-host`: the `ssh` in the script's PATH reaches the host through it.
            return AutomationScriptSecrets(variables: [:], hidden: [], sshName: name)
        }
        let values = try await values(of: connection)
        return AutomationScriptSecrets(variables: values, hidden: Array(values.values), sshName: nil)
    }

    /// The values of the secrets a connection refers to, each one it has.
    ///
    /// - Throws: ``AutomationConnectionRefusal`` naming the first secret without a value.
    private func values(of connection: Kept) async throws(AutomationConnectionRefusal) -> [String: String] {
        var values: [String: String] = [:]
        for secret in connection.secretNames {
            let key = SecretKey(connection: connection.name, name: secret)
            let value: String?
            do throws(HostError) {
                value = try await store.value(of: key)
            } catch {
                log.error("A secret of a run does not read", detail: "\(connection.name): \(error)")
                throw Self.unreadable
            }
            guard let value else {
                throw AutomationConnectionRefusal(
                    "\(connection.name): \(secret) has no value yet. Set it in Settings > Connections."
                )
            }
            values[secret] = value
        }
        return values
    }

    /// Why an SSH connection does not reach its host from here: this server has no path of a key for it.
    private static func noKey(_ name: String, _ target: SSHTarget) -> AutomationConnectionRefusal {
        AutomationConnectionRefusal("\(name) is an SSH connection with no key on \(target.machine ?? "this server").")
    }

    package func sshNames(of automation: Automation) async -> [String] {
        let kept = (try? await kept()) ?? [:]
        return Self.serverNames(of: automation, folders: Self.folders(of: kept)).filter { name in
            guard case .ssh(let target) = kept[name]?.kind else { return false }
            return target.keyPath != nil
        }
    }

    package func writeSSHCommand(for names: [String], in folder: URL) throws {
        try SSHTarget.writeScriptCommand(for: names, program: program, in: folder)
    }

    /// Runs `command` on the host of the SSH connection `name`, with the key at this server's path for it.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - command: The command, as one text for the remote shell.
    ///   - timeout: The time it may take.
    ///   - processes: Runs `ssh`.
    ///   - home: The home folder a key's `~/` names.
    /// - Returns: What it printed and its status, or why it did not run.
    package func exec(
        _ name: String,
        command: String,
        timeout: Duration,
        processes: any ProcessRunner,
        home: String
    ) async -> Result<ProcessResult, SSHExecFailure> {
        let kept: [String: Kept]
        do throws(AutomationConnectionRefusal) {
            kept = try await self.kept()
        } catch {
            return .failure(SSHExecFailure(error.description))
        }
        guard case .ssh(let target) = kept[name]?.kind else {
            return .failure(SSHExecFailure("There is no SSH connection \(name)."))
        }
        guard let keyPath = target.keyPath else {
            return .failure(SSHExecFailure(Self.noKey(name, target).description))
        }
        guard !target.knownHosts.isEmpty else {
            return .failure(SSHExecFailure("\(name)'s host key isn't trusted yet. Check it in Settings > Connections."))
        }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-ssh-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        let hosts = folder.appending(path: "known_hosts", directoryHint: .notDirectory)
        do {
            try FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try StoredFile.write(Data(target.knownHosts.joined(separator: "\n").utf8 + [0x0A]), to: hosts, mode: 0o600)
        } catch {
            return .failure(SSHExecFailure("The host's key could not be written for this call."))
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        let request = target.request(
            key: SSHKeyPath.expanded(keyPath, home: home),
            knownHosts: hosts.path(percentEncoded: false),
            command: command,
            timeout: timeout
        )
        do {
            return .success(try await processes.run(request))
        } catch ProcessError.timedOut {
            return .failure(SSHExecFailure("The command took longer than \(timeout.components.seconds) seconds."))
        } catch {
            return .failure(SSHExecFailure("ssh could not run: \(error)"))
        }
    }

    package func removeLeftovers(olderThan moment: Date) {}

    /// A connection as the gateway reaches it, its values filled in.
    enum Reached: Sendable, Hashable {
        case stdio(MCPStdioServer)
        case http(MCPHTTPServer)
        case ssh
        case secret
    }

    /// Who the kept connection `name` goes to; `nil` when there is none.
    func binding(of name: String) async throws(AutomationConnectionRefusal) -> ConnectionBinding? {
        try await kept()[name]?.binding
    }

    /// The kept connection `name` with its values filled in, and the values, which its words must not show.
    ///
    /// - Parameter environment: What a stdio server's environment starts from.
    /// - Throws: ``AutomationConnectionRefusal`` when there is none or a value is missing.
    func reached(
        _ name: String,
        environment: [String: String]
    ) async throws(AutomationConnectionRefusal) -> (kind: Reached, values: [String]) {
        guard let connection = try await kept()[name] else {
            throw AutomationConnectionRefusal("There is no connection \(name). Add it in Settings > Connections.")
        }
        switch connection.kind {
        case .stdio:
            let values = try await values(of: connection)
            return (.stdio(try await launch(name, environment: environment)), Array(values.values))
        case .http(let server):
            let values = try await values(of: connection)
            let filled = MCPHTTPServer(
                url: SecretReference.substituting(in: server.url, values: values),
                headers: server.headers.mapValues { SecretReference.substituting(in: $0, values: values) }
            )
            return (.http(filled), Array(values.values))
        case .ssh:
            return (.ssh, [])
        case .secret:
            return (.secret, [])
        }
    }

    /// The plain secrets the agents of `target` start with, by variable: those bound to it, none of two that clash.
    ///
    /// - Parameter target: The project, by its root here, or Scratch.
    /// - Returns: The values by variable; a value that does not read is left out.
    package func agentEnvironment(for target: ConnectionTarget) async -> [String: String] {
        guard let kept = try? await kept() else { return [:] }
        let secrets = kept.values.compactMap { connection -> ConnectionEnv.Secret? in
            guard case .secret = connection.kind else { return nil }
            return ConnectionEnv.Secret(connection: connection.name, binding: connection.binding)
        }
        let pick = ConnectionEnv.pick(secrets, for: target, by: SyncedConnection.rootKey)
        var environment: [String: String] = [:]
        for (variable, name) in pick.connections {
            guard let connection = kept[name], let values = try? await values(of: connection),
                let value = values[connection.shortName]
            else { continue }
            environment[variable] = value
        }
        return environment
    }

    /// What `drakkar-host mcp-launch <connection>` becomes: the stdio server of a connection with its values filled
    /// in and its environment cleared of what reads as a secret, as on the Mac.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - environment: This process's environment, which the agent gave it.
    /// - Returns: The program, its arguments and its environment.
    /// - Throws: ``AutomationConnectionRefusal`` for a connection that is not a stdio server or lacks a value.
    package func launch(_ name: String, environment: [String: String]) async throws(AutomationConnectionRefusal)
        -> MCPStdioServer
    {
        guard let connection = try await kept()[name], case .stdio(let server) = connection.kind else {
            throw AutomationConnectionRefusal("There is no connection \(name) with a server to start.")
        }
        let values = try await values(of: connection)
        func filled(_ text: String) -> String { SecretReference.substituting(in: text, values: values) }
        var variables = environment.filter { !SecretVariableName.matches($0.key) && !$0.key.hasPrefix("DRAKKAR_") }
        for (key, value) in server.env { variables[key] = filled(value) }
        return MCPStdioServer(command: filled(server.command), args: server.args.map(filled), env: variables)
    }
}
