import DrakkarModel
import DrakkarProtocol
import Foundation

/// Params and result of the test methods.
struct Echo: Codable, Hashable, Sendable {
    var text: String
}

extension RPCMethod where Params == Echo, Result == Echo {
    static var echo: Self { Self("test.echo", changesState: false) }
    /// Changes something: counted per `requestKey`, answered from memory on a repeat.
    static var change: Self { Self("test.change", changesState: true) }
    /// Never answered.
    static var slow: Self { Self("test.slow", changesState: false) }
    /// Fails with `busy`.
    static var fail: Self { Self("test.fail", changesState: false) }
    /// Not known to the host.
    static var unknown: Self { Self("test.unknown", changesState: false) }
    /// A `host.*` method, allowed whatever the build.
    static var hostEcho: Self { Self("host.echo", changesState: false) }
}

/// The answer of a method that opens a stream.
struct Download: Codable, Hashable, Sendable, OpensStream {
    var streamId: UInt32
}

extension RPCMethod where Params == Echo, Result == Download {
    /// Returns the stream its text names, 5 when it names none, which the test then fills with
    /// `TestHost.stream(_:kibibytes:)`.
    static var download: Self { Self("test.download", changesState: false) }
    /// Answers only on `TestHost.answerLateDownloads(stream:)`.
    static var lateDownload: Self { Self("test.lateDownload", changesState: false) }
}

/// A host for the client's tests: the handshake, an event journal and the test methods, over
/// `FrameConnection` like the real one.
actor TestHost {
    let hostId: HostID
    var build: String
    /// A new run forgets the results of changes, as a restarted host does.
    private(set) var runId: UUID
    private var lateDownloads: [RequestID] = []
    /// `events.subscribe` fails with this instead of subscribing.
    var subscribeError: HostError?
    /// The payload of every topic's snapshot.
    var snapshotPayload: JSONValue = .null
    private(set) var journal: EventJournal
    private(set) var connection: FrameConnection?
    private(set) var subscribed: Set<EventTopic> = []
    private(set) var methods: [String] = []
    private(set) var requestKeys: [UUID] = []
    private(set) var executions = 0
    private(set) var cancelled: [RequestID] = []
    /// Answers to changes are lost, as if the connection dropped right after the change ran.
    var losesChangeAnswers = false
    /// The handshake fails with `unauthorized`.
    var refusesClients = false
    /// The host's clock its handshake tells.
    var hostTime = Timestamp(rawValue: 0)
    private var results: [UUID: Echo] = [:]
    private var streams: [String: [[UInt8]]] = [:]
    private var answers: [String: JSONValue] = [:]
    private var lastStream: UInt32 = 100

    init(hostId: HostID = HostID(rawValue: "host-1"), build: String = "100", journalCapacity: Int = 100) {
        self.hostId = hostId
        self.build = build
        let runId = UUID()
        self.runId = runId
        journal = EventJournal(hostId: hostId, runId: runId, capacity: journalCapacity)
    }

    func setLosesChangeAnswers(_ loses: Bool) {
        losesChangeAnswers = loses
    }

    func setRefusesClients(_ refuses: Bool) {
        refusesClients = refuses
    }

    func setSubscribeError(_ error: HostError?) {
        subscribeError = error
    }

    func setSnapshotPayload(_ payload: JSONValue) {
        snapshotPayload = payload
    }

    func answer(_ method: String, with answer: JSONValue) {
        answers[method] = answer
    }

    func stream(_ bytes: [[UInt8]], for method: String) {
        streams[method] = bytes
    }

    func setHostTime(_ time: Timestamp) {
        hostTime = time
    }

    /// Starts a new run: the results of earlier changes and the journal are forgotten, and `seq` counts anew.
    func restart() {
        runId = UUID()
        results = [:]
        journal = EventJournal(hostId: hostId, runId: runId, capacity: journal.capacity)
    }

    /// Answers the `lateDownload` calls so far with `stream`.
    func answerLateDownloads(stream: UInt32) {
        for id in lateDownloads {
            reply(id, Download(streamId: stream))
        }
        lateDownloads = []
    }

    /// Serves a new connection; the journal and the change results stay from earlier ones.
    func accept(_ transport: any HostTransport, configuration: FrameConnection.Configuration = .init()) async {
        let connection = FrameConnection(transport: transport, role: .host, configuration: configuration)
        self.connection = connection
        subscribed = []
        await connection.start()
        Task {
            for await message in connection.rpcMessages {
                self.handle(message, on: connection)
            }
        }
    }

    /// Drops the current connection.
    func drop() async {
        await connection?.close()
        connection = nil
    }

    /// Adds an event to the journal and sends it if the client subscribed to its topic.
    @discardableResult
    func publish(
        _ topic: EventTopic,
        key: String = "k",
        payload: JSONValue = .null,
        at: Timestamp = Timestamp(rawValue: 0)
    ) throws -> HostEvent {
        let body = HostEventBody.unknown(topic, kind: "changed", payload: payload)
        let event = try journal.append(key: key, body: body, at: at)
        if subscribed.contains(topic) {
            send(RPCNotification(method: RPCNotificationMethod.event.name, params: event))
        }
        return event
    }

    /// Sends bytes over a stream it opens, under the connection's credits; it waits while the
    /// stream has more than a window unsent.
    func stream(_ id: UInt32, kibibytes: Int, end: Bool = true) async throws {
        guard let connection else { return }
        for index in 0..<kibibytes {
            let flags: DataFlags = end && index == kibibytes - 1 ? .end : []
            try await connection.write(
                DataChunk(
                    stream: id,
                    offset: UInt64(index * 1024),
                    flags: flags,
                    bytes: Array(repeating: 7, count: 1024)
                )
            )
        }
    }

    private func handle(_ message: [UInt8], on connection: FrameConnection) {
        guard connection === self.connection else { return }
        switch try? RPCEnvelope(json: message) {
        case .request(let id, let method):
            methods.append(method)
            answer(id, method, message)
        case .notification(let method) where method == RPCNotificationMethod.cancel.name:
            if let cancel = try? RPCCoding.decode(RPCNotification<CancelParams>.self, from: message) {
                cancelled.append(cancel.params.id)
            }
        default:
            break
        }
    }

    private func answer(_ id: RequestID, _ method: String, _ message: [UInt8]) {
        switch method {
        case RPCMethod.echo.name, RPCMethod.hostEcho.name:
            if let request = try? RPCCoding.decode(RPCRequest<Echo>.self, from: message) { reply(id, request.params) }
        case RPCMethod.change.name:
            change(id, message)
        case RPCMethod.fail.name:
            send(RPCFailure(id: id, error: RPCErrorObject(.busy(.agentRunning))))
        case RPCMethod.download.name:
            let text = (try? RPCCoding.decode(RPCRequest<Echo>.self, from: message))?.params.text ?? ""
            reply(id, Download(streamId: UInt32(text) ?? 5))
        case RPCMethod.lateDownload.name:
            lateDownloads.append(id)
        case RPCMethod.slow.name:
            break
        case _ where streams[method] != nil:
            openStream(id, method)
        case _ where answers[method] != nil:
            reply(id, answers[method])
        default:
            answerProtocol(id, method, message)
        }
    }

    private func openStream(_ id: RequestID, _ method: String) {
        guard let bytes = streams[method]?.first else { return }
        if let rest = streams[method]?.dropFirst(), !rest.isEmpty { streams[method] = Array(rest) }
        lastStream += 1
        let stream = lastStream
        reply(id, StreamedAnswer(streamId: stream))
        let connection = connection
        Task {
            for chunk in StreamedAnswer.chunks(of: bytes, on: stream) { try? await connection?.write(chunk) }
        }
    }

    private func answerProtocol(_ id: RequestID, _ method: String, _ message: [UInt8]) {
        switch method {
        case RPCMethod.initialize.name where refusesClients:
            send(RPCFailure(id: id, error: RPCErrorObject(.unauthorized)))
        case RPCMethod.initialize.name:
            reply(
                id,
                InitializeResult(
                    hostId: hostId,
                    build: build,
                    protocolVersion: ProtocolVersion.current,
                    capabilities: [],
                    os: "linux",
                    arch: "aarch64",
                    hostTime: hostTime,
                    runId: runId
                )
            )
        case RPCMethod.eventsSubscribe.name where subscribeError != nil:
            send(RPCFailure(id: id, error: RPCErrorObject(subscribeError ?? .internal)))
        case RPCMethod.eventsSubscribe.name:
            guard let params = try? RPCCoding.decode(RPCRequest<EventsSubscribeParams>.self, from: message).params
            else { return }
            subscribed.formUnion(params.topics)
            switch journal.replay(since: params.since, topics: params.topics) {
            case .tail(let events):
                reply(
                    id,
                    EventsSubscribeResult(
                        hostId: hostId,
                        head: journal.head,
                        snapshots: nil,
                        events: events,
                        runId: runId
                    )
                )
            case .snapshotNeeded:
                let snapshots = params.topics.sorted { $0.rawValue < $1.rawValue }.map {
                    TopicSnapshot(topic: $0, payload: snapshotPayload)
                }
                reply(
                    id,
                    EventsSubscribeResult(
                        hostId: hostId,
                        head: journal.head,
                        snapshots: snapshots,
                        events: [],
                        runId: runId
                    )
                )
            }
        case RPCMethod.eventsUnsubscribe.name:
            if let params = try? RPCCoding.decode(RPCRequest<EventsUnsubscribeParams>.self, from: message).params {
                subscribed.subtract(params.topics)
            }
            reply(id, Empty())
        default:
            send(RPCFailure(id: id, error: RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)))
        }
    }

    private func change(_ id: RequestID, _ message: [UInt8]) {
        guard let request = try? RPCCoding.decode(RPCRequest<Echo>.self, from: message), let key = request.requestKey
        else {
            send(
                RPCFailure(id: id, error: RPCErrorObject(code: RPCErrorObject.invalidParams, message: "no requestKey"))
            )
            return
        }
        requestKeys.append(key)
        let result: Echo
        if let kept = results[key] {
            result = kept
        } else {
            executions += 1
            result = Echo(text: "\(request.params.text) #\(executions)")
            results[key] = result
        }
        if !losesChangeAnswers { reply(id, result) }
    }

    private func reply(_ id: RequestID, _ result: some Codable & Sendable) {
        send(RPCSuccess(id: id, result: result))
    }

    private func send(_ message: some Encodable) {
        guard let json = try? RPCCoding.encode(message) else { return }
        try? connection?.sendRPC(json)
    }
}
