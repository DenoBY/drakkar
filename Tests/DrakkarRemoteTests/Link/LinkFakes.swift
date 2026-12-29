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

    private struct Lines {
        var first: [UInt8]
        var held: Latch?
        var rest: [UInt8]
    }

    private var streams: [String: [Lines]] = [:]
    private var nextStream: UInt32 = 1

    func tell(home: String?) {
        self.home = home
    }

    func answer<Result: Encodable>(_ method: String, with results: Result...) throws {
        answers[method] = try results.map { try JSONValue(encoding: $0) }
    }

    /// The answers of `method` to the calls for `agent`, before those to any agent's.
    func answer<Result: Encodable>(_ method: String, for agent: AgentKind, with results: Result...) throws {
        answers[Self.key(method, agent.rawValue)] = try results.map { try JSONValue(encoding: $0) }
    }

    /// Answers one more call of `method` for `agent` with a stream of `lines`, then of `rest` once `latch` opens.
    func stream<Line: Encodable>(
        _ method: String,
        for agent: AgentKind,
        _ lines: [Line],
        then latch: Latch? = nil,
        _ rest: [Line] = []
    ) throws {
        let answer = Lines(first: try Self.bytes(lines), held: latch, rest: try Self.bytes(rest))
        streams[Self.key(method, agent.rawValue), default: []].append(answer)
    }

    private static func key(_ method: String, _ agent: String) -> String { "\(method) \(agent)" }

    private static func bytes(_ lines: [some Encodable]) throws -> [UInt8] {
        try lines.flatMap { try RPCCoding.encode($0) + Array("\n".utf8) }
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
        let params = try? JSONDecoder().decode(Request.self, from: Data(message)).params
        calls.append((method, params))
        let own = params?.objectValue?["agent"]?.stringValue.map { Self.key(method, $0) } ?? method
        if var queue = streams[own], !queue.isEmpty {
            let lines = queue.removeFirst()
            streams[own] = queue
            open(lines, answering: id, on: connection)
            return
        }
        let key = answers[own] == nil ? method : own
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
        } else if var queue = answers[key], let next = queue.first {
            if queue.count > 1 { queue.removeFirst() }
            answers[key] = queue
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

    private func open(_ lines: Lines, answering id: RequestID, on connection: FrameConnection) {
        let stream = nextStream
        nextStream += 1
        guard let reply = try? RPCCoding.encode(RPCSuccess(id: id, result: StreamedAnswer(streamId: stream))) else {
            return
        }
        send(reply, on: connection)
        Task {
            try? await connection.write(DataChunk(stream: stream, offset: 0, bytes: lines.first))
            await lines.held?.wait()
            let offset = UInt64(lines.first.count)
            try? await connection.write(DataChunk(stream: stream, offset: offset, flags: .end, bytes: lines.rest))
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
    private var commandOutput = ""
    private var forgetGate = Latch(isOpen: true)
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

    func print(_ output: String) {
        commandOutput = output
    }

    func holdForget(until latch: Latch) {
        forgetGate = latch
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
        if command.line.contains("'--forget'") { await forgetGate.wait() }
        if command.line.contains(ServerCheck.marker) {
            return RemoteRun(status: 0, output: FakeShell.printed(check), errors: "")
        }
        return RemoteRun(
            status: commandStatus,
            output: commandOutput,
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

    func giveUpSilentControl(unless answers: @Sendable () async -> Bool) async -> Bool { false }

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
