import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Follows the server of one Codex tab from the start of the tab to its end, over dropped connections.
struct CodexLiveSource: Sendable {
    /// How long a tab may take to start its server: the login shell before it, and Codex told its hooks' hashes.
    static let startLimit = Duration.seconds(60)
    private static let pollInterval = Duration.milliseconds(50)
    private static let askingInterval = Duration.milliseconds(500)
    static let reconnectDelays: [Duration] = [.milliseconds(100), .milliseconds(500), .seconds(2), .seconds(5)]

    let sockets: CodexSockets
    let pane: String
    let told: CodexTold
    let dialer: any CodexServerDialing
    var log: DrakkarLog?

    func news() -> AsyncStream<AgentLiveNews> {
        AsyncStream { continuation in
            let following = Task {
                await follow(telling: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in following.cancel() }
        }
    }

    private func follow(telling news: AsyncStream<AgentLiveNews>.Continuation) async {
        guard await appears(telling: news) else { return }
        var follower = CodexTabFollower(pane: pane, told: told)
        var lost = 0
        // The tab removes its socket as it ends.
        while !Task.isCancelled, isThere {
            do {
                try await talk(&follower, telling: news) { lost = 0 }
            } catch {
                if lost == 0 { log?.error("The server of a Codex tab dropped the connection", error: error) }
            }
            guard lost < Self.reconnectDelays.count else { return }
            try? await Task.sleep(for: Self.reconnectDelays[lost])
            lost += 1
        }
    }

    private var socket: String { sockets.path(forPane: pane) }
    private var isThere: Bool { FileManager.default.fileExists(atPath: socket) }

    /// Waits for the socket by looking: folder events come late and for every program's temporary files, and the wait is
    /// a start's, seconds long; a person may take hours to answer whether they trust the folder, so it looks less often.
    private func appears(telling news: AsyncStream<AgentLiveNews>.Continuation) async -> Bool {
        let clock = ContinuousClock()
        var limit = clock.now + Self.startLimit
        var wasAsking = false
        while !isThere {
            let asks = isAsking
            if asks != wasAsking {
                news.yield(.notice(.turn(agentID: pane, .startAsks(asks ? CodexScripts.trustTitle : nil), origin: nil)))
                wasAsking = asks
            }
            if asks { limit = clock.now + Self.startLimit }
            guard clock.now < limit, (try? await Task.sleep(for: asks ? Self.askingInterval : Self.pollInterval)) != nil
            else { return false }
        }
        if wasAsking { news.yield(.notice(.turn(agentID: pane, .startAsks(nil), origin: nil))) }
        return true
    }

    /// A tab killed outright leaves its record: only one whose process lives asks.
    private var isAsking: Bool {
        lines(of: .trustAskingProcess).first.flatMap { Int32($0) }.map(MachineProcesses.isAlive) ?? false
    }

    /// Follows one connection until the server closes it.
    ///
    /// Its own requests to clients, such as an approval, are never answered: the window's user does.
    private func talk(
        _ follower: inout CodexTabFollower,
        telling news: AsyncStream<AgentLiveNews>.Continuation,
        connected: () -> Void
    ) async throws {
        let wire = try await CodexWebSocketWire.open(dialer.connect(to: socket))
        defer { wire.close() }
        var asked: [Int: CodexRequest] = [:]
        var lastID = 0
        func take(_ steps: [CodexTabFollower.Step]) async throws {
            for step in steps {
                switch step {
                case .tell(let told): news.yield(told)
                case .ask(let request):
                    lastID += 1
                    asked[lastID] = request
                    let message: JSONValue = [
                        "id": .number(Double(lastID)), "method": .string(request.method), "params": request.parameters,
                    ]
                    try await wire.send(JSONEncoder().encode(message).lossyUTF8)
                }
            }
        }
        try await take([.ask(.initialize)])
        for try await incoming in incoming(over: wire) {
            let text: String
            switch incoming {
            case .changed(let change):
                try await take(change == .context ? follower.takeToldContext() : follower.readSessionAgain())
                continue
            case .message(let message):
                text = message
            }
            guard let message = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { continue }
            if let method = message["method"]?.stringValue {
                guard message["id"] == nil else { continue }
                try await take(follower.take(notification: method, message["params"] ?? .null, at: Date()))
            } else if let id = message["id"]?.intValue, let request = asked.removeValue(forKey: id) {
                if request == .initialize {
                    connected()
                    try await wire.send(#"{"method":"initialized"}"#)
                    try await take(follower.connect(to: tab))
                } else {
                    if case .rights = request, message["result"] == nil {
                        log?.error("A resumed Codex session kept its own permissions", detail: text)
                    }
                    try await take(follower.take(message["result"], to: request, at: Date()))
                }
            }
        }
    }

    private enum Incoming {
        case message(String)
        case changed(CodexTold.Change)
    }

    private func incoming(over wire: CodexWebSocketWire) -> AsyncThrowingStream<Incoming, any Error> {
        AsyncThrowingStream { continuation in
            let reading = Task {
                do {
                    while let text = try await wire.next() { continuation.yield(.message(text)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let hearing = Task {
                for await change in told.changes(ofPane: pane) { continuation.yield(.changed(change)) }
            }
            continuation.onTermination = { _ in
                reading.cancel()
                hearing.cancel()
            }
        }
    }

    private var tab: CodexTabFollower.Tab {
        let project = lines(of: .project)
        let folder = project.first ?? ""
        return CodexTabFollower.Tab(
            processID: lines(of: .process).first.flatMap { Int32($0) } ?? 0,
            flowSkills: lines(of: .skills),
            folder: folder,
            projectSkills: folder.isEmpty
                ? nil : CodexProjectSkills(ofProject: folder, isTrusted: project.last == CodexScripts.trusted),
            hooks: lines(of: .hooks).first.flatMap { Int($0) } ?? 0,
            options: lines(of: .options),
            refusals: CodexFlowRefusals.read(text(of: .refused))
        )
    }

    private func lines(of record: CodexSockets.Record) -> [String] {
        text(of: record).split(separator: "\n").map(String.init)
    }

    private func text(of record: CodexSockets.Record) -> String {
        (try? String(contentsOf: URL(filePath: sockets.path(of: record, ofPane: pane)), encoding: .utf8)) ?? ""
    }
}
