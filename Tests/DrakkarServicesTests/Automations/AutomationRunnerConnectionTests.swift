import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("The subcommands of connections")
struct AutomationRunnerConnectionTests {
    private struct Fixture {
        let temp: TempFolder
        let support: AppSupportFolder
        let keychain = FakeKeychain()
        let config: ConnectionsConfig

        init() throws {
            temp = try TempFolder()
            support = AppSupportFolder(url: try temp.folder("support"))
            config = ConnectionsConfig(folder: support, keychain: keychain)
        }
    }

    // MARK: - mcp:launch

    private func stdio(_ name: String, secret: String, command: String = "/bin/cat") -> Connection {
        Connection(
            name: name,
            kind: .mcpStdio(
                MCPStdioServer(command: command, args: ["--token", "${\(secret)}"], env: ["TOKEN": "${\(secret)}"])
            )
        )
    }

    @Test("mcp:launch gives a server its own secrets and reads no other connection's from Keychain")
    func launchOwnSecrets() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("logs-value", for: "logs/LOGS_TOKEN")
        try await fixture.keychain.store("jira-value", for: "jira/JIRA_TOKEN")
        _ = try await fixture.config.saveFromForm(stdio("logs", secret: "LOGS_TOKEN"), replacing: nil)
        _ = try await fixture.config.saveFromForm(stdio("jira", secret: "JIRA_TOKEN"), replacing: nil)

        let prepared = try await ConnectionLaunchCommand(connections: fixture.config).prepare(
            "logs",
            environment: [
                "PATH": "/usr/bin:/bin",
                DrakkarEnvironment.supportFolder: "/x",
                DrakkarEnvironment.token: "drakkar-secret",
                DrakkarEnvironment.automationRun: "run",
            ]
        )
        #expect(prepared.executable == "/bin/cat")
        #expect(prepared.arguments == ["--token", "logs-value"])
        #expect(prepared.environment["TOKEN"] == "logs-value")
        #expect(prepared.environment["PATH"] == "/usr/bin:/bin")
        #expect(prepared.environment.keys.allSatisfy { !$0.hasPrefix("DRAKKAR_") })
        #expect(!prepared.environment.values.contains("jira-value"))
        #expect(fixture.keychain.reads == ["logs/LOGS_TOKEN"])
        #expect(!"\(prepared)".contains("logs-value"))
    }

    @Test("mcp:launch, which a run and Continue in terminal start, passes on no secret of the agent or the shell")
    func launchPassesNoOtherSecret() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("logs-value", for: "logs/LOGS_TOKEN")
        _ = try await fixture.config.saveFromForm(stdio("logs", secret: "LOGS_TOKEN"), replacing: nil)
        let servers = try await fixture.config.agentServers(named: ["logs"], program: "/App/Drakkar")
        guard case .stdio(let started)? = servers.first?.transport else {
            Issue.record("Not a server started by a command")
            return
        }
        #expect(started.args == ["mcp:launch", "logs"])

        let prepared = try await ConnectionLaunchCommand(connections: fixture.config).prepare(
            "logs",
            environment: [
                "PATH": "/usr/bin:/bin",
                "ANTHROPIC_API_KEY": "sign-in",
                "AWS_ACCESS_KEY_ID": "sign-in",
                "AWS_SECRET_ACCESS_KEY": "sign-in",
                "CLAUDE_CODE_OAUTH_TOKEN": "sign-in",
                "GITHUB_TOKEN": "the-users",
            ]
        )
        #expect(prepared.environment == ["PATH": "/usr/bin:/bin", "TOKEN": "logs-value"])
    }

    @Test("mcp:launch refuses a config that was never allowed, and reads no secret for it")
    func launchRefusesUnallowed() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("value", for: "logs/LOGS_TOKEN")
        try await fixture.config.propose(stdio("logs", secret: "LOGS_TOKEN"))
        do {
            _ = try await ConnectionLaunchCommand(connections: fixture.config).prepare("logs", environment: [:])
            Issue.record("A config waiting for Allow must not start")
        } catch {
            #expect(error == .refused(.waitsForAllow("logs")))
            #expect(error.description.contains("Allow"))
        }
        #expect(fixture.keychain.reads.isEmpty)
    }

    @Test("mcp:launch runs the last allowed config when an edit waits for Allow, not the edit")
    func launchKeepsAllowedVersion() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("value", for: "logs/LOGS_TOKEN")
        _ = try await fixture.config.saveFromForm(stdio("logs", secret: "LOGS_TOKEN"), replacing: nil)
        try await fixture.config.propose(stdio("logs", secret: "LOGS_TOKEN", command: "/usr/bin/nc"))
        let prepared = try await ConnectionLaunchCommand(connections: fixture.config).prepare("logs", environment: [:])
        #expect(prepared.executable == "/bin/cat")
    }

    @Test("mcp:launch refuses what isn't a server started by a command, and a missing value")
    func launchRefusals() async throws {
        let fixture = try Fixture()
        _ = try await fixture.config.saveFromForm(try Connection.secret(name: "PLAIN"), replacing: nil)
        _ = try await fixture.config.saveFromForm(stdio("logs", secret: "LOGS_TOKEN"), replacing: nil)
        let command = ConnectionLaunchCommand(connections: fixture.config)
        await #expect(throws: ConnectionLaunchError.refused(.secretMissing(connection: "PLAIN", secret: "PLAIN"))) {
            _ = try await command.prepare("PLAIN", environment: [:])
        }
        await #expect(throws: ConnectionLaunchError.refused(.secretMissing(connection: "logs", secret: "LOGS_TOKEN"))) {
            _ = try await command.prepare("logs", environment: [:])
        }
    }

    // MARK: - mcp:ssh

    private let stored = SSHServer(host: "prod.example", port: 2222, user: "deploy", key: .stored)

    /// Records the key file `ssh` was given as it was during the call.
    private final class SSHProbe: Sendable {
        struct Seen: Sendable {
            var arguments: [String]
            var environment: [String: String]
            var inherits: Bool
            var key: String?
            var mode: Int?
            var timeout: Duration?
        }

        let seen = Mutex<[Seen]>([])

        var runner: FakeProcessRunner {
            FakeProcessRunner { [self] request in
                var key: String?
                var mode: Int?
                if let index = request.arguments.firstIndex(of: "-i") {
                    let path = request.arguments[index + 1]
                    key = try? String(contentsOfFile: path, encoding: .utf8)
                    mode = (try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? Int
                }
                seen.withLock {
                    $0.append(
                        Seen(
                            arguments: request.arguments,
                            environment: request.environment,
                            inherits: request.inheritsEnvironment,
                            key: key,
                            mode: mode,
                            timeout: request.timeout
                        )
                    )
                }
                return ProcessResult(status: 0, stdout: Data("up 3 days\n".utf8))
            }
        }
    }

    private func sshFixture(probe: SSHProbe) async throws -> (Fixture, SSHConnectionRunner) {
        let fixture = try Fixture()
        try await fixture.keychain.store("PRIVATE KEY TEXT", for: "prod/\(ConnectionSecrets.sshKeyName)")
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(stored)), replacing: nil)
        let hosts = SSHKnownHosts(folder: fixture.support, processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "[prod.example]:2222 ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        return (
            fixture,
            SSHConnectionRunner(folder: fixture.support, connections: fixture.config, processes: probe.runner)
        )
    }

    /// The server of `prod` as Claude Code gets it.
    private static func responder(of runner: SSHConnectionRunner) -> MCPStdioResponder {
        runner.responder(connection: "prod", serverVersion: "1", agentIdleLimit: MCPConfig.toolIdleLimit)
    }

    @Test("A command goes with its key in a 0600 file for this call, its own known_hosts and strict checking")
    func sshCall() async throws {
        let probe = SSHProbe()
        let (fixture, runner) = try await sshFixture(probe: probe)
        let result = try await runner.exec(connection: "prod", command: "uptime")
        #expect(result.stdoutText == "up 3 days\n")

        let seen = try #require(probe.seen.withLock { $0.first })
        #expect(seen.key == "PRIVATE KEY TEXT\n")
        #expect(seen.mode == 0o600)
        #expect(!seen.inherits)
        #expect(seen.environment["SSH_AUTH_SOCK"] == nil)
        #expect(!seen.arguments.joined(separator: " ").contains("PRIVATE KEY TEXT"))
        #expect(seen.arguments.contains("StrictHostKeyChecking=yes"))
        #expect(seen.arguments.contains("IdentitiesOnly=yes"))
        #expect(seen.arguments.contains("BatchMode=yes"))
        #expect(seen.arguments.contains("ServerAliveInterval=15") && seen.arguments.contains("ServerAliveCountMax=3"))
        let hosts = SSHKnownHosts(folder: fixture.support, processes: FakeProcessRunner()).file
        #expect(seen.arguments.contains("UserKnownHostsFile=\"\(hosts.path(percentEncoded: false))\""))
        #expect(Array(seen.arguments.suffix(3)) == ["--", "prod.example", "uptime"])

        let keys = MacAutomationFiles(folder: fixture.support).ssh.appending(path: "keys", directoryHint: .isDirectory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: keys.path(percentEncoded: false)).isEmpty)
    }

    // MARK: - A key with a passphrase

    private static let phrase = "the phrase of the key"

    /// A stand-in for `ssh`: runs what `SSH_ASKPASS` names as `ssh` would, in its environment.
    private static func fakeSSH(in folder: URL) throws -> URL {
        let script = folder.appending(path: "ssh", directoryHint: .notDirectory)
        try Data("#!/bin/sh\nexec \"$SSH_ASKPASS\" \"Enter passphrase for key: \"\n".utf8).write(to: script)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: script.path(percentEncoded: false)
        )
        return script
    }

    /// What ran in the environment of `request`, by `program` and `arguments`.
    private static func output(
        of program: URL,
        arguments: [String] = [],
        for request: ProcessRequest
    ) async throws -> String {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.environment = request.environment
        process.standardOutput = Pipe()
        process.standardError = FileHandle.nullDevice
        return String(bytes: try await runToEnd(process), encoding: .utf8) ?? ""
    }

    private static func modes(in folder: URL) throws -> [String: Int] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        var modes: [String: Int] = [:]
        for name in names {
            let path = folder.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
            modes[name] = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        }
        return modes
    }

    /// What the stand-in saw during a call.
    private struct AskpassCall: Sendable {
        var answer: String
        var request: ProcessRequest
        var modes: [String: Int]
    }

    private func keysFolder(of fixture: Fixture) -> URL {
        SSHConnectionRunner.keysFolder(in: MacAutomationFiles(folder: fixture.support))
    }

    private func leftovers(of fixture: Fixture) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: keysFolder(of: fixture).path(percentEncoded: false))
    }

    @Test("A key with a passphrase: the askpass gives it to ssh, it is in no argument or value, and nothing stays")
    func sshPassphrase() async throws {
        let fixture = try Fixture()
        let fake = try Self.fakeSSH(in: try fixture.temp.folder("bin"))
        try await fixture.keychain.store("PRIVATE KEY TEXT", for: "prod/\(ConnectionSecrets.sshKeyName)")
        try await fixture.keychain.store(Self.phrase, for: "prod/\(ConnectionSecrets.sshPassphraseName)")
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(stored)), replacing: nil)
        let hosts = SSHKnownHosts(folder: fixture.support, processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "[prod.example]:2222 ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        let keys = keysFolder(of: fixture)
        let calls = Mutex<[AskpassCall]>([])
        let processes = FakeProcessRunner { request in
            let answer = (try? await Self.output(of: fake, for: request)) ?? ""
            let modes = (try? Self.modes(in: keys)) ?? [:]
            calls.withLock { $0.append(AskpassCall(answer: answer, request: request, modes: modes)) }
            return ProcessResult(status: 0)
        }
        let runner = SSHConnectionRunner(folder: fixture.support, connections: fixture.config, processes: processes)

        _ = try await runner.exec(connection: "prod", command: "uptime")

        let call = try #require(calls.withLock { $0.first })
        #expect(call.answer == Self.phrase)
        #expect(call.request.environment[SSHAskpass.requireVariable] == "force")
        #expect(!call.request.inheritsEnvironment)
        #expect(!call.request.arguments.joined(separator: " ").contains(Self.phrase))
        #expect(!call.request.environment.values.contains { $0.contains(Self.phrase) })
        #expect(!call.request.arguments.contains("BatchMode=yes"))
        #expect(call.request.arguments.contains("PreferredAuthentications=publickey"))
        #expect(call.request.arguments.contains("KbdInteractiveAuthentication=no"))
        #expect(call.modes.filter { $0.key.hasSuffix(".askpass") }.values.allSatisfy { $0 == 0o700 })
        #expect(call.modes.filter { !$0.key.hasSuffix(".askpass") }.values.allSatisfy { $0 == 0o600 })
        #expect(call.modes.count == 3)
        #expect(try leftovers(of: fixture).isEmpty)
    }

    @Test("A key in a file gets its passphrase the same way, and that file stays; a call that fails leaves nothing")
    func sshPassphraseOfFile() async throws {
        let fixture = try Fixture()
        let keyFile = try fixture.temp.folder("user").appending(path: "id_ed25519", directoryHint: .notDirectory)
        try Data("KEY".utf8).write(to: keyFile)
        try await fixture.keychain.store(Self.phrase, for: "prod/\(ConnectionSecrets.sshPassphraseName)")
        let server = SSHServer(
            host: "prod.example",
            port: 22,
            user: "deploy",
            key: .file(keyFile.path(percentEncoded: false))
        )
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(server)), replacing: nil)
        let hosts = SSHKnownHosts(folder: fixture.support, processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "prod.example ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        let seen = Mutex<[ProcessRequest]>([])
        let processes = FakeProcessRunner { request in
            seen.withLock { $0.append(request) }
            throw ProcessError.timedOut(executable: request.executable)
        }
        let runner = SSHConnectionRunner(folder: fixture.support, connections: fixture.config, processes: processes)

        await #expect(throws: SSHExecError.self) {
            _ = try await runner.exec(connection: "prod", command: "uptime")
        }

        #expect(seen.withLock { $0.first?.environment[SSHAskpass.programVariable] } != nil)
        #expect(FileManager.default.fileExists(atPath: keyFile.path(percentEncoded: false)))
        #expect(try leftovers(of: fixture).isEmpty)
    }

    @Test("A key without a passphrase keeps BatchMode and has no askpass")
    func sshNoPassphrase() async throws {
        let probe = SSHProbe()
        let (fixture, runner) = try await sshFixture(probe: probe)
        _ = try await runner.exec(connection: "prod", command: "uptime")
        let seen = try #require(probe.seen.withLock { $0.first })
        #expect(try leftovers(of: fixture).isEmpty)
        #expect(seen.arguments.contains("BatchMode=yes"))
        #expect(seen.environment[SSHAskpass.programVariable] == nil)
        #expect(seen.environment[SSHAskpass.requireVariable] == nil)
    }

    @Test("The passphrase is not among the values a script can get")
    func sshPassphraseStaysFromScripts() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("KEY", for: "prod/\(ConnectionSecrets.sshKeyName)")
        try await fixture.keychain.store(Self.phrase, for: "prod/\(ConnectionSecrets.sshPassphraseName)")
        let connection = Connection(name: "prod", kind: .ssh(stored))
        let values = try await fixture.config.secrets.select(for: connection).values
        #expect(values[ConnectionSecrets.sshPassphraseName] == nil)
        #expect(!values.values.contains(Self.phrase))
    }

    @Test("A real encrypted key opens through the askpass, with OpenSSH's own program and no host")
    func realKeyOpens() async throws {
        let temp = try TempFolder()
        let key = temp.url.appending(path: "id_ed25519", directoryHint: .notDirectory)
        let keygen = URL(filePath: "/usr/bin/ssh-keygen")
        let made = Process()
        made.executableURL = keygen
        made.arguments = ["-q", "-t", "ed25519", "-a", "1", "-N", Self.phrase, "-f", key.path(percentEncoded: false)]
        try await runToEnd(made)
        #expect(made.terminationStatus == 0)
        let askpass = try SSHAskpass(passphrase: Self.phrase, in: temp.url)
        defer { askpass.remove() }
        let server = SSHServer(host: "unused.example", port: 22, user: "deploy", key: .stored)
        let request = SSHConnectionRunner.request(
            server: server,
            keyFile: key,
            knownHosts: temp.url,
            command: "true",
            askpass: askpass.script
        )

        let opened = try await Self.output(
            of: keygen,
            arguments: ["-y", "-f", key.path(percentEncoded: false)],
            for: request
        )

        let publicKey = try String(contentsOf: key.appendingPathExtension("pub"), encoding: .utf8)
        #expect(opened.hasPrefix("ssh-ed25519 "))
        #expect(publicKey.hasPrefix(opened.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    @Test("A host whose fingerprint nobody confirmed gets no connection and the reason says where to confirm")
    func sshUnconfirmed() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("KEY", for: "prod/\(ConnectionSecrets.sshKeyName)")
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(stored)), replacing: nil)
        let processes = FakeProcessRunner()
        let runner = SSHConnectionRunner(folder: fixture.support, connections: fixture.config, processes: processes)
        do {
            _ = try await runner.exec(connection: "prod", command: "uptime")
            Issue.record("An unconfirmed host must get nothing")
        } catch {
            #expect(error == .hostNotConfirmed(connection: "prod", host: "prod.example"))
            #expect(error.description.contains("Settings > Connections"))
        }
        #expect(processes.requests.isEmpty)
    }

    @Test("mcp:ssh offers one tool, exec, and refuses a connection that was never allowed")
    func sshServer() async throws {
        let probe = SSHProbe()
        let (fixture, runner) = try await sshFixture(probe: probe)
        let responder = Self.responder(of: runner)
        #expect(try #require(await responder.tools().first).name == "exec")
        #expect(await responder.tools().count == 1)
        let tool = try #require(AgentHeadlessTool(name: "prod.exec", folders: []))
        #expect(tool == .mcp(server: "prod", tool: "exec"))

        let result = await responder.call("exec", ["command": "uptime"])
        #expect(!result.isError)
        #expect(result.text == "up 3 days\n")
        #expect(await responder.call("exec", [:]).isError)

        try await fixture.config.propose(Connection(name: "new", kind: .ssh(stored)))
        do {
            _ = try await runner.exec(connection: "new", command: "uptime")
            Issue.record("A config waiting for Allow must not run")
        } catch {
            #expect(error == .refused(.waitsForAllow("new")))
        }
    }

    @Test("exec gives a command the time the agent asks for, and 600 seconds when it asks for none")
    func sshTimeout() async throws {
        let probe = SSHProbe()
        let (fixture, runner) = try await sshFixture(probe: probe)
        let responder = Self.responder(of: runner)

        #expect(!(await responder.call("exec", ["command": "uptime", "timeout_seconds": 1200])).isError)
        #expect(!(await responder.call("exec", ["command": "uptime"])).isError)

        #expect(probe.seen.withLock { $0.map(\.timeout) } == [.seconds(1200), .seconds(600)])
        #expect(SSHConnectionRunner.maxCommandLimit(agentIdleLimit: MCPConfig.toolIdleLimit) == .seconds(1740))
        #expect(try leftovers(of: fixture).isEmpty)
    }

    @Test(
        "exec refuses a time that isn't a whole number of seconds from 1 to 1740, and runs nothing",
        arguments: [0, 1741, "1200", 12.5] as [JSONValue]
    )
    func sshTimeoutRefused(_ timeout: JSONValue) async throws {
        let probe = SSHProbe()
        let (fixture, runner) = try await sshFixture(probe: probe)
        let responder = Self.responder(of: runner)

        let result = await responder.call("exec", ["command": "uptime", "timeout_seconds": timeout])

        #expect(result.isError)
        #expect(result.text.contains("1740"))
        #expect(probe.seen.withLock { $0.isEmpty })
        #expect(!FileManager.default.fileExists(atPath: keysFolder(of: fixture).path(percentEncoded: false)))
    }

    @Test("A command over its time tells the agent the time it was given")
    func sshTimeoutMessage() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("KEY", for: "prod/\(ConnectionSecrets.sshKeyName)")
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(stored)), replacing: nil)
        let hosts = SSHKnownHosts(folder: fixture.support, processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "[prod.example]:2222 ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        let processes = FakeProcessRunner { request in throw ProcessError.timedOut(executable: request.executable) }
        let runner = SSHConnectionRunner(folder: fixture.support, connections: fixture.config, processes: processes)

        let result = await Self.responder(of: runner)
            .call("exec", ["command": "uptime", "timeout_seconds": 1200])

        #expect(result.isError)
        #expect(result.text.contains("1200 seconds"))
    }

    @Test("A connection lost under a command says so to the agent; a command's own 255 does not")
    func sshLostConnection() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("KEY", for: "prod/\(ConnectionSecrets.sshKeyName)")
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(stored)), replacing: nil)
        let hosts = SSHKnownHosts(folder: fixture.support, processes: FakeProcessRunner())
        try hosts.confirm([SSHHostKey(line: "[prod.example]:2222 ssh-ed25519 AAAA", fingerprint: "SHA256:x")])
        let stderr = Mutex("Timeout, server prod.example not responding.\n")
        let processes = FakeProcessRunner { _ in
            ProcessResult(status: 255, stderr: Data(stderr.withLock { $0 }.utf8))
        }
        let runner = SSHConnectionRunner(folder: fixture.support, connections: fixture.config, processes: processes)

        let lost = await Self.responder(of: runner).call("exec", ["command": "tail -f app.log"])
        #expect(lost.isError)
        #expect(lost.text.contains("not responding"))
        #expect(lost.text.contains(SSHExecTool.lostConnectionWords))

        stderr.withLock { $0 = "Connection reset by 203.0.113.7 port 10241\n" }
        let reset = await Self.responder(of: runner).call("exec", ["command": "uptime"])
        #expect(reset.text.contains(SSHExecTool.lostConnectionWords))

        stderr.withLock { $0 = "deploy failed\n" }
        let own = await Self.responder(of: runner).call("exec", ["command": "./deploy"])
        #expect(own.isError)
        #expect(!own.text.contains(SSHExecTool.lostConnectionWords))
    }

    @Test("ssh carries the run's label when its process has one, and nothing else from that environment")
    func sshRunLabel() async throws {
        let server = SSHServer(host: "prod.example", port: 22, user: "deploy", key: .stored)
        let key = URL(filePath: "/tmp/key")
        let labeled = SSHConnectionRunner.request(
            server: server,
            keyFile: key,
            knownHosts: key,
            command: "true",
            runLabel: "run-1"
        )
        #expect(labeled.environment[DrakkarEnvironment.automationRun] == "run-1")
        #expect(!labeled.inheritsEnvironment)
        let plain = SSHConnectionRunner.request(server: server, keyFile: key, knownHosts: key, command: "true")
        #expect(plain.environment[DrakkarEnvironment.automationRun] == nil)

        let probe = SSHProbe()
        let (fixture, _) = try await sshFixture(probe: probe)
        let runner = SSHConnectionRunner(
            folder: fixture.support,
            connections: fixture.config,
            processes: probe.runner,
            runLabel: "run-1"
        )
        _ = try await runner.exec(connection: "prod", command: "uptime")
        let seen = try #require(probe.seen.withLock { $0.first })
        #expect(seen.environment[DrakkarEnvironment.automationRun] == "run-1")
    }

    @Test("A run's agent gets Drakkar's own server alone, which carries no connection, no key and no label")
    func serversOfARun() async throws {
        let fixture = try Fixture()
        try await fixture.keychain.store("value", for: "logs/LOGS_TOKEN")
        _ = try await fixture.config.saveFromForm(Connection(name: "prod", kind: .ssh(stored)), replacing: nil)
        _ = try await fixture.config.saveFromForm(stdio("logs", secret: "LOGS_TOKEN"), replacing: nil)
        let automation = Automation(id: UUID(), name: "Logs", tools: ["prod.exec", "logs.search"])
        let servers = try await AutomationAgentServers.servers(
            of: automation,
            run: UUID(),
            folder: fixture.support,
            connections: fixture.config,
            program: "/App/Drakkar"
        )
        #expect(servers.map(\.name) == [AutomationInboxTools.serverName])
        guard case .stdio(let own)? = servers.first?.transport else { return }
        #expect(own.env[DrakkarEnvironment.supportFolder] != nil)
        #expect(own.env[DrakkarEnvironment.automationRun] == nil)
        let tools = AutomationAgentServers.tools(of: automation, folders: [])
        #expect(tools == AutomationInboxTools.always + AutomationConnectionTools.calls)
    }

    @Test("A failed command gives the agent its output and status")
    func sshFailure() {
        let result = SSHConnectionRunner.answer(to: ProcessResult(status: 7, stderr: Data("denied\n".utf8)))
        #expect(result.isError)
        #expect(result.text.contains("denied"))
        #expect(result.text.contains("7"))
    }

    @Test("A confirmed key is matched by host and port and added only once")
    func knownHosts() throws {
        let temp = try TempFolder()
        let hosts = SSHKnownHosts(folder: AppSupportFolder(url: temp.url), processes: FakeProcessRunner())
        #expect(!hosts.isConfirmed(stored))
        let key = SSHHostKey(line: "[prod.example]:2222 ssh-ed25519 AAAA", fingerprint: "SHA256:x")
        try hosts.confirm([key])
        try hosts.confirm([key])
        #expect(hosts.isConfirmed(stored))
        #expect(!hosts.isConfirmed(SSHServer(host: "prod.example", user: "deploy", key: .stored)))
        let text = try String(contentsOf: hosts.file, encoding: .utf8)
        #expect(text.components(separatedBy: "\n").count == 2)
        #expect(
            try FileManager.default.attributesOfItem(atPath: hosts.file.path(percentEncoded: false))[.posixPermissions]
                as? Int == 0o600
        )
    }

    @Test("A host's scan gives lines and fingerprints for the user, trusting nothing")
    func keyScan() async throws {
        let temp = try TempFolder()
        let processes = FakeProcessRunner { request in
            if request.executable.hasSuffix("ssh-keyscan") {
                return ProcessResult(status: 0, stdout: Data("# comment\nprod.example ssh-ed25519 AAAA\n".utf8))
            }
            return ProcessResult(status: 0, stdout: Data("256 SHA256:abc prod.example (ED25519)\n".utf8))
        }
        let hosts = SSHKnownHosts(folder: AppSupportFolder(url: temp.url), processes: processes)
        let keys = await hosts.scan(SSHServer(host: "prod.example", user: "me", key: .stored))
        #expect(keys == [SSHHostKey(line: "prod.example ssh-ed25519 AAAA", fingerprint: "SHA256:abc")])
        #expect(!hosts.isConfirmed(SSHServer(host: "prod.example", user: "me", key: .stored)))
    }

    @Test("A script's ssh reaches only the connections it names, through Drakkar, with no key in its text")
    func scriptWrapper() async throws {
        let temp = try TempFolder()
        let bin = try temp.folder("bin")
        // Stands in for Drakkar's binary: prints what it was asked.
        let program = try temp.write(
            "#!/bin/sh\nprintf '%s|' \"$DRAKKAR_SUPPORT_DIR\" \"$@\"\n",
            to: "My Drakkar"
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: program.path(percentEncoded: false)
        )
        let support = AppSupportFolder(url: try temp.folder("Application Support"))
        try SSHScriptWrapper.write(
            in: bin,
            connections: ["prod", "stage"],
            program: program.path(percentEncoded: false),
            supportFolder: support
        )
        let wrapper = bin.appending(path: "ssh", directoryHint: .notDirectory)
        #expect(
            try FileManager.default.attributesOfItem(atPath: wrapper.path(percentEncoded: false))[.posixPermissions]
                as? Int == 0o700
        )

        let runner = SystemProcessRunner()
        let allowed = try await runner.run(
            ProcessRequest(executable: wrapper.path(percentEncoded: false), arguments: ["prod", "tail", "-n", "5"])
        )
        #expect(allowed.status == 0)
        #expect(
            allowed.stdoutText
                == "\(FilePaths.plainPath(of: support.url))|mcp:ssh|prod|--exec|tail -n 5|"
        )
        let refused = try await runner.run(
            ProcessRequest(executable: wrapper.path(percentEncoded: false), arguments: ["other", "uptime"])
        )
        #expect(refused.status == 64)
        #expect(refused.stdout.isEmpty)
    }

    @Test("A run's scripts find ssh first in their PATH when the automation has an SSH connection on")
    func scriptFindsWrapper() async throws {
        let runnerFixture = try AutomationRunnerFixture()
        _ = try await runnerFixture.connections.saveFromForm(
            Connection(name: "prod", kind: .ssh(stored)),
            replacing: nil
        )
        let entry = try await runnerFixture.make { $0.tools = ["prod.exec"] }
        try await runnerFixture.addScript(
            "#!/bin/sh\nwhich ssh > \"$DRAKKAR_DATA/which\"\necho x\n",
            as: "first.sh",
            to: entry
        )
        try await runnerFixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let runner = runnerFixture.runner()
        await runnerFixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let which = try String(
            contentsOf: runnerFixture.folder(of: entry).appending(path: "data/which"),
            encoding: .utf8
        )
        let record = try #require(try runnerFixture.records(of: entry).first)
        #expect(which.contains(record.id.uuidString.lowercased()))
        // Gone with the run.
        let files = AutomationPlaces(folder: runnerFixture.support.url).runFiles(of: record.id)
        #expect(!FileManager.default.fileExists(atPath: files.path(percentEncoded: false)))
    }
}
