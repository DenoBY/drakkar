import DrakkarLocalFiles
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
    private let log: DrakkarLog
    /// Runs what a run's gateway starts; `nil` where nothing calls connections, which refuses every call.
    private let processes: (any ProcessRunner)?
    /// Where the gateway of a run keeps how each call went; `nil` keeps it nowhere.
    private let calls: ServerConnectionCalls?

    /// Creates the source.
    ///
    /// - Parameters:
    ///   - store: The connections the server keeps.
    ///   - program: The path of `drakkar-host`, which a run's servers start from.
    ///   - log: Where a store that does not read is told.
    ///   - processes: Runs what the gateway of a run starts.
    ///   - calls: Where the gateway of a run keeps how each call went.
    package init(
        store: ConnectionStore,
        program: String,
        log: DrakkarLog,
        processes: (any ProcessRunner)? = nil,
        calls: ServerConnectionCalls? = nil
    ) {
        self.processes = processes
        self.store = store
        self.program = program
        self.log = log
        self.calls = calls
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
        /// The agents of the projects it goes to, by their roots here; Scratch's get every one.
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

        /// Whether an automation of the project at `projectPath` may take it: one bound to its project; any for one of
        /// no project.
        func reaches(_ projectPath: String?) -> Bool {
            guard let projectPath else { return true }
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

    private static func folders(of kept: [String: Kept]) -> Set<String> {
        Set(kept.values.compactMap(\.folder))
    }

    /// The first connection the automation names that it cannot have: gone, not bound to its project, or SSH without a
    /// key on this server.
    private func refusal(of automation: Automation, in kept: [String: Kept]) -> AutomationConnectionRefusal? {
        for name in automation.connectionNames(folders: Self.folders(of: kept)) {
            guard let connection = kept[name] else {
                return AutomationConnectionRefusal("There is no connection \(name). Add it in Settings > Connections.")
            }
            guard connection.reaches(automation.projectPath) else {
                return AutomationConnectionRefusal("\(name) isn't bound to this automation's project")
            }
            if case .ssh(let target) = connection.kind, target.keyPath == nil { return Self.noKey(name, target) }
        }
        return nil
    }

    package func stands(_ automation: Automation) async -> Bool {
        guard let kept = try? await kept() else {
            // Unread connections stand only what names one: the rest runs.
            return !automation.connectionNames(folders: []).isEmpty
        }
        return refusal(of: automation, in: kept) != nil
    }

    package func unboundConnection(of tools: [String], projectPath: String?) async -> String? {
        nil
    }

    package func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {
        if let refusal = refusal(of: automation, in: try await kept()) { throw refusal }
    }

    package func tools(of automation: Automation) async -> [AgentHeadlessTool] {
        let folders = Self.folders(of: (try? await kept()) ?? [:])
        return AutomationConnectionTools.agentTools(of: automation, folders: folders)
    }

    package func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal)
        -> [AgentMCPServer]
    {
        let kept = try await kept()
        if let refusal = refusal(of: automation, in: kept) { throw refusal }
        // The run's own server calls the connections it turned on: nothing of theirs goes into the agent's config.
        let own = MCPStdioServer(command: program, args: [Self.runCommand, "--run", run.uuidString.lowercased()])
        return [AgentMCPServer(name: AutomationInboxTools.serverName, transport: .stdio(own))]
    }

    package func turnedOff(for automation: Automation) async -> [String] {
        let kept = (try? await kept()) ?? [:]
        let turnedOn = Set(automation.connectionServers(folders: Self.folders(of: kept)))
        return kept.values.filter { connection in
            if case .secret = connection.kind { return false }
            return !turnedOn.contains(connection.name)
        }
        .map(\.name).sorted()
    }

    package func secrets(of automation: Automation) async throws(AutomationConnectionRefusal)
        -> AutomationScriptSecrets
    {
        let pick = ConnectionEnv.pick(names: automation.turnedOnSecrets)
        if let (variable, clashing) = pick.clashes.min(by: { $0.key < $1.key }) {
            throw AutomationConnectionRefusal(
                "\(clashing.joined(separator: " and ")) both go in $\(variable): turn one of them off in Tools."
            )
        }
        let kept = try await kept()
        var secrets = AutomationScriptSecrets()
        for (variable, name) in pick.connections {
            guard let connection = kept[name] else {
                throw AutomationConnectionRefusal("There is no connection \(name). Add it in Settings > Connections.")
            }
            // An old `secret_from` of an SSH connection turned on its `ssh` for scripts, nothing in the env.
            guard case .secret = connection.kind else { continue }
            guard let value = try await values(of: connection)[connection.shortName] else { continue }
            secrets.variables[variable] = value
            secrets.hidden.append(value)
        }
        return secrets
    }

    package func connectionServers(of automation: Automation) async -> [String] {
        automation.connectionServers(folders: Self.folders(of: (try? await kept()) ?? [:]))
    }

    package func gateway(forRun run: UUID) -> any ConnectionGateway {
        ServerConnectionGateway(
            connections: self,
            processes: processes ?? RefusingProcesses(),
            environment: ProcessInfo.processInfo.environment,
            folder: FileManager.default.temporaryDirectory,
            home: SSHKeyPath.home,
            journal: calls,
            log: log,
            callLimit: AutomationConnectionLimits.callLimit
        )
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
        return automation.connectionNames(folders: Self.folders(of: kept)).filter { name in
            guard case .ssh(let target) = kept[name]?.kind else { return false }
            return target.keyPath != nil && automation.scriptsRunCommands(on: name)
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
        await run(name, command: command, timeout: timeout, processes: processes, home: home)
    }

    /// Copies a file to or from the host of the SSH connection `name` as `transfer` asks, the file streamed through
    /// `ssh`; the destination changes only once the whole file is there.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - transfer: The copy, its local path allowed.
    ///   - processes: Runs `ssh`.
    ///   - home: The home folder a key's `~/` names.
    /// - Returns: `ssh`'s status and stderr and the bytes copied, or why it did not run.
    package func transfer(
        _ name: String,
        _ transfer: SSHFileTool.Transfer,
        processes: any ProcessRunner,
        home: String
    ) async -> Result<SSHFileTool.Copied, SSHExecFailure> {
        let local = SSHLocalCopy(transfer: transfer)
        let part = SSHFileTool.newPart()
        do throws(SSHExecFailure) {
            switch transfer.direction {
            case .upload:
                return .success(
                    try await local.upload { file, size throws(SSHExecFailure) in
                        try await run(
                            name,
                            command: transfer.command(size: size, part: part),
                            timeout: transfer.timeout,
                            processes: processes,
                            home: home,
                            input: file
                        ).get()
                    }
                )
            case .download:
                return .success(
                    try await local.download(part: part) { file throws(SSHExecFailure) in
                        try await run(
                            name,
                            command: transfer.command(size: 0, part: part),
                            timeout: transfer.timeout,
                            processes: processes,
                            home: home,
                            output: file
                        ).get()
                    }
                )
            }
        } catch {
            return .failure(error)
        }
    }

    /// Runs `command` on the host of the SSH connection `name`, its stdin or stdout an open file when one is given.
    private func run(
        _ name: String,
        command: String,
        timeout: Duration,
        processes: any ProcessRunner,
        home: String,
        input: Int32? = nil,
        output: Int32? = nil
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
            return .failure(
                SSHExecFailure(
                    "\(name)'s host key isn't trusted yet. Check it in Settings > Connections.",
                    failure: .notTrusted
                )
            )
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
            return .failure(Self.notRun("The host's key could not be written for this call."))
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        var request = target.request(
            key: SSHKeyPath.expanded(keyPath, home: home),
            knownHosts: hosts.path(percentEncoded: false),
            command: command,
            timeout: timeout
        )
        request.inputDescriptor = input
        request.outputDescriptor = output
        do {
            return .success(try await processes.run(request))
        } catch ProcessError.timedOut {
            return .failure(.timedOut(after: timeout, signInSeconds: SSHTarget.answerSeconds))
        } catch is CancellationError {
            return .failure(SSHExecFailure("The call was stopped."))
        } catch {
            let failure = ConnectionFailure.sshNotStarted(error)
            return .failure(SSHExecFailure(failure.detail, failure: failure))
        }
    }

    /// A call that could not get `ssh` ready, as the Mac's gateway tells it.
    private static func notRun(_ reason: String) -> SSHExecFailure {
        SSHExecFailure(reason, failure: ConnectionFailure(.other("Couldn't run ssh"), detail: reason))
    }

    /// Where the SSH connection `name` signs in from here, as its failures name it; `nil` for none.
    func sshPlace(of name: String) async -> ConnectionFailure.SSHPlace? {
        guard case .ssh(let target) = (try? await kept())?[name]?.kind else { return nil }
        return ConnectionFailure.SSHPlace(
            user: target.user,
            host: target.host,
            port: target.port,
            key: target.keyPath ?? "no key",
            machine: target.machine ?? "this server"
        )
    }

    package func removeLeftovers(olderThan moment: Date) {}

    /// A connection as the gateway reaches it, its values filled in.
    enum Reached: Sendable, Hashable {
        case stdio(MCPStdioServer)
        case http(MCPHTTPServer)
        case ssh
        case secret
    }

    /// A connection as ``reached(_:environment:)`` gives it: how it is reached, the values its words must not show,
    /// and whether its config sends a key of its own (``MCPHTTPServer/sendsKey``), which only the config as written
    /// tells.
    struct Reaching: Sendable {
        let kind: Reached
        let values: [String]
        let sendsKey: Bool
    }

    /// The server's own sign-ins to the MCP servers of the connections.
    var signIns: ConnectionSignIns { store.signIns }

    /// Who the kept connection `name` goes to; `nil` when there is none.
    func binding(of name: String) async throws(AutomationConnectionRefusal) -> ConnectionBinding? {
        try await kept()[name]?.binding
    }

    /// The kept connection `name` with its values filled in.
    ///
    /// - Parameters:
    ///   - name: The connection.
    ///   - environment: What a stdio server's environment starts from.
    /// - Returns: How it is reached, its values, and whether it sends a key.
    /// - Throws: ``AutomationConnectionRefusal`` when there is none or a value is missing.
    func reached(
        _ name: String,
        environment: [String: String]
    ) async throws(AutomationConnectionRefusal) -> Reaching {
        guard let connection = try await kept()[name] else {
            throw AutomationConnectionRefusal("There is no connection \(name). Add it in Settings > Connections.")
        }
        switch connection.kind {
        case .stdio:
            let values = try await values(of: connection)
            return Reaching(
                kind: .stdio(try await launch(name, environment: environment)),
                values: Array(values.values),
                sendsKey: false
            )
        case .http(let server):
            let values = try await values(of: connection)
            let filled = MCPHTTPServer(
                url: SecretReference.substituting(in: server.url, values: values),
                headers: server.headers.mapValues { SecretReference.substituting(in: $0, values: values) }
            )
            return Reaching(kind: .http(filled), values: Array(values.values), sendsKey: server.sendsKey)
        case .ssh:
            return Reaching(kind: .ssh, values: [], sendsKey: false)
        case .secret:
            return Reaching(kind: .secret, values: [], sendsKey: false)
        }
    }

    /// The plain secrets the agents of `target` start with, by variable: those bound to its project, every one
    /// ``ConnectionEnv/reachesScratch(_:)`` lets in for Scratch; none of two that clash.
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

/// Runs nothing: the gateway of a source made without processes refuses every server and command.
private struct RefusingProcesses: ProcessRunner {
    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { continuation in
            continuation.finish(
                throwing: ProcessError.launchFailed(executable: request.executable, reason: "nothing runs here")
            )
        }
    }
}
