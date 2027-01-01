import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarRemote

struct Echo: Codable, Hashable, Sendable {
    var text: String
}

extension RPCMethod where Params == Echo, Result == Echo {
    static var echo: Self { Self("test.echo", changesState: false) }
    /// Answers, then the fake host exits.
    static var exit: Self { Self("test.exit", changesState: false) }
    /// Never answered; the fake host stops answering PINGs too.
    static var silence: Self { Self("test.silence", changesState: false) }
}

/// The prompts a test was shown.
final class PromptLog: Sendable {
    private let prompts = Mutex<[AskpassPrompt]>([])

    var all: [AskpassPrompt] { prompts.withLock { $0 } }

    func append(_ prompt: AskpassPrompt) {
        prompts.withLock { $0.append(prompt) }
    }
}

/// The Mac's side against a real sshd in Docker.
///
/// Covers the control connection, askpass, the channel as transport and reconnects; skipped where
/// Docker does not run.
@Suite(
    .serialized,
    .hangGuard,
    .enabled("needs Docker with a running daemon (docker info)") { await DockerSSHServer.dockerAvailable() },
    .dockerSSHServer
)
struct SSHIntegrationTests {
    let server: DockerSSHServer
    let folder: ShortDirectory
    let askpass: AskpassServer
    let prompts = PromptLog()

    init() throws {
        server = try #require(DockerSSHServer.current)
        folder = try ShortDirectory()
        askpass = try AskpassServer.start(in: folder.directory)
    }

    func connection(
        _ host: String,
        port: Int? = nil,
        command: RemoteCommand = DockerSSHServer.command,
        aliveInterval: Int? = nil,
        answer: @escaping @Sendable (AskpassPrompt) -> AskpassAnswer = { _ in .cancel }
    ) throws -> SSHConnection {
        let prompts = prompts
        var options = server.options
        if let aliveInterval { options.serverAliveInterval = aliveInterval }
        return SSHConnection(
            target: try SSHTarget(host: host, port: port),
            command: command,
            options: options,
            directory: folder.directory,
            askpass: askpass,
            prompts: { prompt in
                prompts.append(prompt)
                return answer(prompt)
            }
        )
    }

    static func client(pingInterval: Duration = .seconds(5)) -> HostClient {
        var configuration = HostClient.Configuration()
        configuration.connection.pingInterval = pingInterval
        configuration.connection.missedPingLimit = 3
        return HostClient(
            identity: HostClient.Identity(
                build: "100",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            ),
            configuration: configuration
        )
    }

    func controlSocket(of host: String) throws -> String {
        folder.directory.file(ControlSocketName.of(try SSHTarget(host: host), server.options))
    }

    func controlAnswers(_ socket: String, host: String) async throws -> Bool {
        let arguments = SSHArguments.control("check", try SSHTarget(host: host), server.options, controlPath: socket)
        return try await runToEnd("/usr/bin/ssh", arguments, environment: DockerSSHServer.environment).status == 0
    }

    @Test func handshakeAndCallsOverTheChannel() async throws {
        let link = try connection(DockerSSHServer.keyHost)
        let client = Self.client()
        let result = try await client.connect(over: try await link.open(interactive: true))
        #expect(result.hostId == HostID(rawValue: "fixture-host") && result.os == "linux")
        #expect(try await client.call(.echo, Echo(text: "über ssh")) == Echo(text: "über ssh"))
        let answers = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<40 {
                group.addTask { try await client.call(.echo, Echo(text: "\(index)")).text }
            }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(answers.count == 40)
        #expect(prompts.all.isEmpty)

        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        #expect(try await controlAnswers(socket, host: DockerSSHServer.keyHost))
        #expect(await !link.usesUsersControl)
        await client.disconnect()
        await link.close()
        #expect(try await !controlAnswers(socket, host: DockerSSHServer.keyHost))
    }

    @Test func newHostKeyIsAskedThroughAskpass() async throws {
        try server.forgetNewKeyHost()
        let link = try connection(DockerSSHServer.newKeyHost) { prompt in
            prompt.kind == .hostKey ? .text("yes") : .cancel
        }
        let client = Self.client()
        _ = try await client.connect(over: try await link.open(interactive: true))
        let asked = prompts.all
        #expect(asked.map(\.kind) == [.hostKey])
        #expect(asked.first.map { $0.text.contains("authenticity of host") && $0.text.contains("SHA256:") } == true)
        let knownHosts = try String(contentsOfFile: server.folder + "/known_hosts_new", encoding: .utf8)
        #expect(knownHosts.contains("[127.0.0.1]:\(DockerSSHServer.port)"))
        await client.disconnect()
        await link.close()
    }

    @Test func dismissedHostKeyIsTheUsersChoice() async throws {
        try server.forgetNewKeyHost()
        let link = try connection(DockerSSHServer.newKeyHost) { _ in .cancel }
        await #expect(throws: SSHFailure.cancelled) { try await link.open(interactive: true) }
        #expect(prompts.all.map(\.kind) == [.hostKey])
    }

    @Test func passwordIsAskedOnceAndNotKept() async throws {
        let link = try connection(DockerSSHServer.passwordHost) { prompt in
            prompt.kind == .password ? .text(DockerSSHServer.password) : .cancel
        }
        let client = Self.client()
        _ = try await client.connect(over: try await link.open(interactive: true))
        #expect(prompts.all.map(\.kind) == [.password])
        await client.disconnect()
        _ = try await client.connect(over: try await link.open(interactive: true))
        #expect(prompts.all.count == 1)
        await client.disconnect()
        await link.close()
    }

    @Test func dismissedPasswordIsAskedOnce() async throws {
        // The server allows three tries: a dismissed prompt must not come back for the other two.
        let link = try connection(DockerSSHServer.passwordHost) { _ in .cancel }
        await #expect(throws: SSHFailure.cancelled) { try await link.open(interactive: true) }
        #expect(prompts.all.map(\.kind) == [.password])
    }

    @Test func wrongPasswordFailsWithoutRetrying() async throws {
        let link = try connection(DockerSSHServer.passwordHost) { _ in .text("wrong") }
        await #expect(throws: SSHFailure.authenticationFailed) { try await link.open(interactive: true) }
    }

    @Test func closedPortIsUnreachable() async throws {
        let link = try connection("127.0.0.1", port: DockerSSHServer.closedPort)
        let failure = await #expect(throws: SSHFailure.self) { try await link.open(interactive: true) }
        guard case .unreachable = failure else {
            Issue.record("expected unreachable, got \(String(describing: failure))")
            return
        }
        #expect(failure?.retriesOnItsOwn == true)
    }

    @Test func missingHostCommandIsReported() async throws {
        let link = try connection(DockerSSHServer.keyHost, command: RemoteCommand(["/nonexistent/drakkar-host"]))
        let client = Self.client()
        let transport = try await link.open(interactive: true)
        await #expect(throws: HostError.offline) { try await client.connect(over: transport) }
        #expect(await link.ended(transport) == .commandNotFound)
        await link.close()
    }

    @Test func aSecondConnectionToTheSameTargetLeavesTheFirstsControlConnectionRunning() async throws {
        let first = try connection(DockerSSHServer.keyHost)
        let firstClient = Self.client()
        _ = try await firstClient.connect(over: try await first.open(interactive: true))
        let second = try connection(DockerSSHServer.keyHost)
        let secondClient = Self.client()
        _ = try await secondClient.connect(over: try await second.open(interactive: true))

        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        await secondClient.disconnect()
        await second.close()
        #expect(try await controlAnswers(socket, host: DockerSSHServer.keyHost))
        #expect(try await firstClient.call(.echo, Echo(text: "still")) == Echo(text: "still"))

        await firstClient.disconnect()
        await first.close()
        #expect(try await !controlAnswers(socket, host: DockerSSHServer.keyHost))
    }

    @Test func usersOwnControlConnectionIsReusedAndLeftRunning() async throws {
        let userControl = Process()
        userControl.executableURL = URL(filePath: "/usr/bin/ssh")
        userControl.arguments = [
            "-F", server.folder + "/ssh_config", "-N", "-o", "ControlMaster=yes", DockerSSHServer.userControlHost,
        ]
        userControl.standardInput = FileHandle.nullDevice
        try userControl.run()
        defer { userControl.terminate() }
        #expect(
            await eventually {
                (try? await controlAnswers(server.userControlSocket, host: DockerSSHServer.userControlHost)) == true
            }
        )

        let link = try connection(DockerSSHServer.userControlHost)
        let client = Self.client()
        _ = try await client.connect(over: try await link.open(interactive: true))
        #expect(await link.usesUsersControl)
        #expect(!FileManager.default.fileExists(atPath: try controlSocket(of: DockerSSHServer.userControlHost)))
        await client.disconnect()
        await link.close()
        #expect(try await controlAnswers(server.userControlSocket, host: DockerSSHServer.userControlHost))
    }

    @Test func usersControlConnectionThatTimedOutIsPassedOver() async throws {
        let userControl = Process()
        userControl.executableURL = URL(filePath: "/usr/bin/ssh")
        userControl.arguments = [
            "-F", server.folder + "/ssh_config", "-N", "-o", "ControlMaster=yes", DockerSSHServer.userControlHost,
        ]
        userControl.standardInput = FileHandle.nullDevice
        try userControl.run()
        defer { userControl.terminate() }
        #expect(
            await eventually {
                (try? await controlAnswers(server.userControlSocket, host: DockerSSHServer.userControlHost)) == true
            }
        )
        let link = try connection(DockerSSHServer.userControlHost)
        // The first channel goes through the user's master. Looked at on a client whose end the link is not told of: a
        // heartbeat of the short client below that a run under load leaves unanswered would pass the master over
        // before the look.
        let first = Self.client()
        _ = try await first.connect(over: try await link.open(interactive: true))
        #expect(await link.usesUsersControl)
        await first.disconnect()
        let remote = RemoteHostClient(
            client: Self.client(pingInterval: .milliseconds(200)),
            link: link,
            systemEvents: TestSystemEvents()
        )
        await remote.start()
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        // The channel through the user's master stops answering: Drakkar goes on through its own.
        let silence = Task { try await remote.client.call(.silence, Echo(text: "")) }
        #expect(await eventually { await !link.usesUsersControl })
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        silence.cancel()
        // A heartbeat left unanswered under load may have the client connect once more meanwhile.
        #expect(await eventually { (try? await remote.client.call(.echo, Echo(text: "own"))) == Echo(text: "own") })
        #expect(FileManager.default.fileExists(atPath: try controlSocket(of: DockerSSHServer.userControlHost)))
        await remote.stop()
        #expect(try await controlAnswers(server.userControlSocket, host: DockerSSHServer.userControlHost))
    }

    @Test func hungHostDoesNotAskForThePasswordAgain() async throws {
        let link = try connection(DockerSSHServer.passwordHost) { prompt in
            prompt.kind == .password ? .text(DockerSSHServer.password) : .cancel
        }
        let remote = RemoteHostClient(
            client: Self.client(pingInterval: .milliseconds(200)),
            link: link,
            systemEvents: TestSystemEvents()
        )
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        guard case .online = await statuses.next() else {
            Issue.record("not online")
            return
        }
        let silence = Task { try await remote.client.call(.silence, Echo(text: "")) }
        guard case .reconnecting = await statuses.next(), case .online = await statuses.next() else {
            Issue.record("did not reconnect")
            return
        }
        silence.cancel()
        #expect(prompts.all.map(\.kind) == [.password])
        await remote.stop()
    }

    @Test func reconnectsWhenTheHostCommandExits() async throws {
        let link = try connection(DockerSSHServer.keyHost)
        let remote = RemoteHostClient(client: Self.client(), link: link, systemEvents: TestSystemEvents())
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        guard case .online = await statuses.next() else {
            Issue.record("not online")
            return
        }
        _ = try? await remote.client.call(.exit, Echo(text: "bye"))
        guard case .reconnecting = await statuses.next(), case .online = await statuses.next() else {
            Issue.record("did not reconnect")
            return
        }
        #expect(try await remote.client.call(.echo, Echo(text: "back")) == Echo(text: "back"))
        await remote.stop()
        #expect(
            try await !controlAnswers(try controlSocket(of: DockerSSHServer.keyHost), host: DockerSSHServer.keyHost)
        )
    }

    @Test func silentHostTimesOutAndSSHSignsInAfresh() async throws {
        let link = try connection(DockerSSHServer.keyHost)
        let remote = RemoteHostClient(
            client: Self.client(pingInterval: .milliseconds(200)),
            link: link,
            systemEvents: TestSystemEvents()
        )
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        guard case .online = await statuses.next() else {
            Issue.record("not online")
            return
        }
        let silence = Task { try await remote.client.call(.silence, Echo(text: "")) }
        guard case .reconnecting = await statuses.next(), case .online = await statuses.next() else {
            Issue.record("did not reconnect")
            return
        }
        silence.cancel()
        #expect(try await remote.client.call(.echo, Echo(text: "alive")) == Echo(text: "alive"))
        await remote.stop()
    }

    @Test func controlConnectionOfADeadNetworkIsNotWaitedForAfterAChangeOfNetwork() async throws {
        let longerThanTheTest = 3600
        let link = try connection(DockerSSHServer.keyHost, aliveInterval: longerThanTheTest)
        let events = TestSystemEvents()
        let remote = RemoteHostClient(client: Self.client(), link: link, systemEvents: events)
        await remote.start()
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        let control = try #require(await SSHConnection.controlProcess(at: socket, ssh: server.options.executable))
        try await server.goSilent()
        events.send(.networkChanged)
        let hasGone = await eventually { kill(control, 0) != 0 }
        try await server.answerAgain()
        #expect(hasGone)
        #expect(await eventually { if case .online = await remote.status { true } else { false } })
        await remote.stop()
    }

    @Test func signInsAtOnceStartOneControlConnection() async throws {
        // ssh whose master takes half a second to start, and notes each start: the sign-ins that come meanwhile
        // find no master yet.
        let slowSSH = folder.directory.file("slow-ssh")
        let starts = folder.directory.file("starts")
        let script = """
            #!/bin/sh
            case " $* " in *" ControlMaster=yes "*) echo "$$" >>'\(starts)'; sleep 0.5 ;; esac
            exec /usr/bin/ssh "$@"
            """
        try script.write(toFile: slowSSH, atomically: true, encoding: .utf8)
        chmod(slowSSH, 0o700)
        var options = server.options
        options.executable = slowSSH
        let prompts = prompts
        let link = SSHConnection(
            target: try SSHTarget(host: DockerSSHServer.keyHost),
            command: DockerSSHServer.command,
            options: options,
            directory: folder.directory,
            askpass: askpass,
            prompts: { prompt in
                prompts.append(prompt)
                return .cancel
            }
        )
        // The wizard's check while the machine's connect loop signs in: each through its own call.
        let sockets = try await withThrowingTaskGroup(of: String.self) { group in
            for index in 0..<4 {
                group.addTask { try await link.signIn(interactive: index.isMultiple(of: 2)) }
            }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        #expect(sockets == [socket])
        // One master, and one sign-in: a second would ask for a password again.
        let started = try String(contentsOfFile: starts, encoding: .utf8).split(separator: "\n")
        #expect(started.count == 1, "masters started: \(started)")
        await link.close()
    }

    @Test func closeOvertakesASignInWaitingItsTurn() async throws {
        // The first sign-in waits on its password prompt until the close; the second waits its turn meanwhile.
        let closed = Shared(false)
        let prompts = prompts
        let link = SSHConnection(
            target: try SSHTarget(host: DockerSSHServer.passwordHost),
            command: DockerSSHServer.command,
            options: server.options,
            directory: folder.directory,
            askpass: askpass,
            prompts: { prompt in
                prompts.append(prompt)
                while !closed.withLock({ $0 }) {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                return .cancel
            }
        )
        let first = Task { try await link.signIn(interactive: true) }
        #expect(await eventually { prompts.all.count == 1 })
        let second = Task { try await link.signIn(interactive: true) }
        #expect(await eventually { await link.signInsWaiting == 1 })
        await link.close()
        closed.withLock { $0 = true }
        await #expect(throws: SSHFailure.cancelled) { try await first.value }
        await #expect(throws: SSHFailure.cancelled) { try await second.value }
        #expect(prompts.all.count == 1)
    }

    @Test func droppedControlConnectionIsStartedAgain() async throws {
        let link = try connection(DockerSSHServer.keyHost)
        let remote = RemoteHostClient(client: Self.client(), link: link, systemEvents: TestSystemEvents())
        var statuses = remote.statusChanges.makeAsyncIterator()
        await remote.start()
        #expect(await statuses.next() == .connecting)
        guard case .online = await statuses.next() else {
            Issue.record("not online")
            return
        }
        let socket = try controlSocket(of: DockerSSHServer.keyHost)
        let exit = SSHArguments.control(
            "exit",
            try SSHTarget(host: DockerSSHServer.keyHost),
            server.options,
            controlPath: socket
        )
        #expect(try await runToEnd("/usr/bin/ssh", exit, environment: DockerSSHServer.environment).status == 0)
        guard case .reconnecting = await statuses.next(), case .online = await statuses.next() else {
            Issue.record("did not reconnect")
            return
        }
        #expect(try await controlAnswers(socket, host: DockerSSHServer.keyHost))
        await remote.stop()
    }
}
