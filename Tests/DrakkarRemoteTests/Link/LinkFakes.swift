import DrakkarMachineLink
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation

@testable import DrakkarRemote

/// A host in memory that answers the handshake and, by method, the calls a test gives it answers for; it keeps
/// every call's params.
actor ScriptedHost {
    /// The answers of each method, in order; the last one stays.
    private var answers: [String: [JSONValue]] = [:]
    private(set) var calls: [(method: String, params: JSONValue?)] = []
    let runId = UUID()
    /// The connections accepted, which ``push(_:)`` tells.
    private var connections: [FrameConnection] = []
    /// The home folder the handshake tells; `nil` tells none, so the store never notes the server reached.
    private var home: String?
    /// The methods whose calls are answered only once their latch opens.
    private var held: [String: Latch] = [:]

    func tell(home: String?) {
        self.home = home
    }

    func answer<Result: Encodable>(_ method: String, with results: Result...) throws {
        answers[method] = try results.map { try JSONValue(encoding: $0) }
    }

    /// Holds the answer of each call of `method` until `latch` opens.
    func hold(_ method: String, until latch: Latch) {
        held[method] = latch
    }

    /// Takes back the answers of `method`: its calls fail from now on.
    func forget(_ method: String) {
        answers[method] = nil
    }

    /// The params of each call of `method`, in order.
    func params(of method: String) -> [JSONValue?] {
        calls.filter { $0.method == method }.map(\.params)
    }

    func accept(_ transport: any HostTransport) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: .inMemory)
        await connection.start()
        connections.append(connection)
        Task {
            for await message in connection.rpcMessages {
                self.answer(message, on: connection)
            }
        }
    }

    /// Tells `event` to every connection, as a host tells its subscribers.
    func push(_ event: HostEvent) throws {
        let message = try RPCCoding.encode(
            RPCNotification(method: RPCNotificationMethod<HostEvent>.event.name, params: event)
        )
        for connection in connections { try connection.sendRPC(message) }
    }

    private struct Request: Decodable {
        var params: JSONValue?
    }

    private func answer(_ message: [UInt8], on connection: FrameConnection) {
        guard case .request(let id, let method) = try? RPCEnvelope(json: message) else { return }
        calls.append((method, try? JSONDecoder().decode(Request.self, from: Data(message)).params))
        let reply: [UInt8]?
        if method == RPCMethod.initialize.name {
            let result = InitializeResult(
                hostId: HostID(rawValue: "server-1"),
                build: "100",
                protocolVersion: ProtocolVersion.current,
                capabilities: [],
                os: "linux",
                arch: "x86_64",
                hostTime: Timestamp(rawValue: 0),
                runId: runId,
                home: home
            )
            reply = try? RPCCoding.encode(RPCSuccess(id: id, result: result))
        } else if var queue = answers[method], let next = queue.first {
            if queue.count > 1 { queue.removeFirst() }
            answers[method] = queue
            reply = try? RPCCoding.encode(RPCSuccess(id: id, result: next))
        } else {
            reply = try? RPCCoding.encode(RPCFailure(id: id, error: RPCErrorObject(.notFound)))
        }
        guard let reply else { return }
        guard let latch = held[method] else { return send(reply, on: connection) }
        Task {
            await latch.wait()
            self.send(reply, on: connection)
        }
    }

    private func send(_ reply: [UInt8], on connection: FrameConnection) {
        try? connection.sendRPC(reply)
    }
}

/// A server's ssh in a test: its sign-ins go as planned, with the questions they ask; its commands answer the check
/// and as the test says; its channels reach a `ScriptedHost`.
actor FakeSession: ServerSession {
    /// What one sign-in does: the questions it asks, then how it ends.
    struct SignIn: Sendable {
        var asks: [AskpassPrompt] = []
        var failure: SSHFailure?
    }

    let prompts: AskpassHandler
    var check: ServerCheck
    let host: ScriptedHost?
    /// The sign-ins to come, in order; past them a sign-in succeeds at once.
    private var signIns: [SignIn]
    /// The answers the user gave ssh's questions.
    private(set) var answers: [AskpassAnswer] = []
    private(set) var runs: [(command: RemoteCommand, input: [UInt8])] = []
    private(set) var closed = 0
    /// How a command that is not the check ends.
    var commandStatus: Int32 = 0
    /// What ssh asks on each connect of the link, as a server with a password would.
    let connectAsks: [AskpassPrompt]
    /// How ssh reaches the server.
    let sshRoute: SSHRoute

    init(
        prompts: @escaping AskpassHandler,
        check: ServerCheck,
        signIns: [SignIn] = [],
        connectAsks: [AskpassPrompt] = [],
        host: ScriptedHost? = nil,
        route: SSHRoute = .direct
    ) {
        self.prompts = prompts
        self.check = check
        self.signIns = signIns
        self.connectAsks = connectAsks
        self.host = host
        sshRoute = route
    }

    func route() async throws(SSHFailure) -> SSHRoute { sshRoute }

    func setCommandStatus(_ status: Int32) {
        commandStatus = status
    }

    func ensureSignedIn() async throws(SSHFailure) {
        guard !signIns.isEmpty else { return }
        let signIn = signIns.removeFirst()
        for prompt in signIn.asks {
            let answer = await prompts(prompt)
            answers.append(answer)
            if answer == .cancel { throw .cancelled }
        }
        if let failure = signIn.failure { throw failure }
    }

    func run(_ command: RemoteCommand, input: [UInt8], limit: Duration?) async throws(SSHFailure) -> RemoteRun {
        runs.append((command, input))
        if command.line.contains(ServerCheck.marker) {
            return RemoteRun(status: 0, output: FakeShell.printed(check), errors: "")
        }
        return RemoteRun(
            status: commandStatus,
            output: "",
            errors: commandStatus == 0 ? "" : "sudo: 1 incorrect password"
        )
    }

    func open(interactive: Bool) async throws(SSHFailure) -> any HostTransport {
        for prompt in connectAsks {
            guard interactive else { throw .signInNeeded }
            let answer = await prompts(prompt)
            answers.append(answer)
            if answer == .cancel { throw .cancelled }
        }
        guard let host else { throw .commandNotFound }
        let (client, hostEnd) = InMemoryTransport.pair()
        await host.accept(hostEnd)
        return client
    }

    func ended(_ transport: any HostTransport) async -> SSHFailure? { nil }

    func isHealthy() async -> Bool { true }

    func close() async {
        closed += 1
    }
}

/// An installer that looks at a `FakeSession`'s check and counts its installs.
actor CheckingInstaller: HostInstalling, ServerChecking {
    let session: FakeSession
    private(set) var installs = 0
    var failure: HostInstallFailure?

    init(session: FakeSession) {
        self.session = session
    }

    func check() async throws(HostInstallFailure) -> ServerCheck {
        await session.check
    }

    /// Tells nothing of the host folder: an install goes on.
    func installedHost() async throws(HostInstallFailure) -> InstalledHost { .unreadable }

    func install() async throws(HostInstallFailure) {
        installs += 1
        if let failure { throw failure }
    }
}
