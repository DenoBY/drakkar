import DrakkarModel
import Foundation
import Synchronization

@testable import DrakkarHost

final class FakeCodexServer: CodexServerDialing {
    struct Call: Sendable, Hashable {
        var method: String
        var parameters: JSONValue
    }

    private struct State {
        var links: [Link] = []
        var calls: [Call] = []
        var results: [JSONValue] = []
        var open: [Int: JSONValue] = [:]
        var refusals: [String: [String]] = [:]
        var statuses: [String: JSONValue] = [:]
        var turn: JSONValue = .null
        var unfinished: [JSONValue] = []
        var isDeaf = false
        var queued: [String]?
        var running: String?
    }

    private let state = Mutex(State())

    var connections: Int { state.withLock { $0.links.count } }
    var openConnections: Int { state.withLock { $0.links.count { !$0.isClosed } } }
    var calls: [Call] { state.withLock { $0.calls } }
    var results: [JSONValue] { state.withLock { $0.results } }

    func calls(of method: String) -> [JSONValue] { calls.filter { $0.method == method }.map(\.parameters) }

    // MARK: - What the test makes of it

    func refuse(_ method: String, because reasons: String...) { state.withLock { $0.refusals[method] = reasons } }

    func run(turn: String, of thread: String, holding queued: [String]) {
        state.withLock {
            $0.queued = queued
            $0.running = turn
            $0.turn = ["id": .string(turn), "status": "inProgress", "items": []]
            change(Self.active, of: thread, &$0)
        }
    }

    func rest(_ thread: String) {
        state.withLock {
            $0.running = nil
            change(Self.idle, of: thread, &$0)
        }
    }

    var queued: [String] { state.withLock { $0.queued ?? [] } }
    var running: String? { state.withLock(\.running) }

    func goDeaf() { state.withLock { $0.isDeaf = true } }

    func hold(edits: [JSONValue], as item: String) {
        state.withLock {
            $0.unfinished = [["type": "fileChange", "id": .string(item), "changes": .array(edits)]]
        }
    }

    func end(turn id: String, status: String = "completed", with items: JSONValue) {
        state.withLock {
            $0.turn = ["id": .string(id), "status": .string(status), "items": items]
            $0.statuses = [:]
        }
    }

    func set(_ status: JSONValue, of thread: String) {
        state.withLock { change(status, of: thread, &$0) }
    }

    func ask(_ method: String, _ id: Int, in thread: String, _ fields: [String: JSONValue]) {
        let request: JSONValue = [
            "id": .number(Double(id)), "method": .string(method),
            "params": .object(fields.merging(["threadId": .string(thread)]) { $1 }),
        ]
        state.withLock { state in
            state.open[id] = request
            change(Self.waiting, of: thread, &state)
            for link in state.links where link.follows(thread) { link.tell(request) }
        }
    }

    func resolve(_ id: Int) { state.withLock { resolve(id, &$0) } }

    func drop() {
        for link in state.withLock(\.links) { link.close() }
    }

    // MARK: - The server

    private static let models: JSONValue = [
        "data": [
            [
                "model": "gpt-6-sol", "defaultReasoningEffort": "medium",
                "supportedReasoningEfforts": [["reasoningEffort": "medium"], ["reasoningEffort": "ultra"]],
            ],
            [
                "model": "gpt-5.5", "defaultReasoningEffort": "medium",
                "supportedReasoningEfforts": [["reasoningEffort": "medium"]],
            ],
        ]
    ]
    static let idle: JSONValue = ["type": "idle"]
    private static let waiting: JSONValue = ["type": "active", "activeFlags": ["waitingOnApproval"]]
    static let active: JSONValue = ["type": "active", "activeFlags": []]

    func connect(to path: String) async throws -> any CodexByteLink {
        let link = Link { [weak self] message, link in self?.take(message, from: link) }
        state.withLock { $0.links.append(link) }
        return link
    }

    private func take(_ message: JSONValue, from link: Link) {
        state.withLock { state in
            guard let method = message["method"]?.stringValue else {
                state.results.append(message["result"] ?? .null)
                if !state.isDeaf, let id = message["id"]?.intValue {
                    let thread = state.open[id]?["params"]?["threadId"]
                    resolve(id, &state)
                    // The turn ends, and the other requests of its thread with it.
                    guard message["result"]?["decision"] == "cancel" else { return }
                    for other in state.open.filter({ $0.value["params"]?["threadId"] == thread }).keys {
                        resolve(other, &state)
                    }
                    if let thread = thread?.stringValue { change(Self.idle, of: thread, &state) }
                }
                return
            }
            guard let id = message["id"] else { return }
            let parameters = message["params"] ?? .null
            state.calls.append(Call(method: method, parameters: parameters))
            if let reason = state.refusals[method]?.first {
                state.refusals[method]?.removeFirst()
                return link.tell(["id": id, "error": ["code": -32600, "message": .string(reason)]])
            }
            let thread = parameters["threadId"]?.stringValue ?? ""
            if let refusal = go(on: method, parameters, thread, &state) {
                return link.tell(["id": id, "error": ["code": -32600, "message": .string(refusal)]])
            }
            link.tell(["id": id, "result": result(of: method, thread, state)])
            guard method == "thread/resume" else { return }
            link.follow(thread)
            for (_, request) in state.open.sorted(by: { $0.key < $1.key })
            where request["params"]?["threadId"] == parameters["threadId"] {
                link.tell(request)
            }
        }
    }

    private func go(on method: String, _ parameters: JSONValue, _ thread: String, _ state: inout State) -> String? {
        guard let queued = state.queued else { return nil }
        switch method {
        case "turn/interrupt":
            guard let running = state.running else { return "no active turn to interrupt" }
            guard parameters["turnId"]?.stringValue == running else {
                return "expected active turn id \(parameters["turnId"]?.stringValue ?? "") but found \(running)"
            }
            state.running = nil
            change(Self.idle, of: thread, &state)
        case "thread/queue/start":
            guard state.running == nil else { return "thread already has an active or pending turn" }
            guard let first = queued.first else { return "queue is empty" }
            state.queued = Array(queued.dropFirst())
            state.running = "turn of \(first)"
            change(Self.active, of: thread, &state)
        default: break
        }
        return nil
    }

    private func result(of method: String, _ thread: String, _ state: State) -> JSONValue {
        let told: JSONValue = [
            "id": .string(thread), "status": state.statuses[thread] ?? ["type": "idle"], "model": "gpt-6-luna",
            "reasoningEffort": "ultra", "cwd": "/p",
        ]
        return switch method {
        case "thread/resume":
            [
                "thread": told, "cwd": "/p",
                "initialTurnsPage": ["data": [["id": "t1", "items": .array(state.unfinished)]]],
            ]
        case "model/list": Self.models
        case "thread/read": ["thread": told]
        case "thread/loaded/list": ["data": .array(state.statuses.keys.map(JSONValue.string))]
        case "thread/turns/list": ["data": state.turn == .null ? [] : [state.turn]]
        case "thread/queue/list": ["data": .array((state.queued ?? []).map { ["id": .string($0)] })]
        case "config/read": ["config": ["model_reasoning_effort": "high"]]
        default: [:]
        }
    }

    private func resolve(_ id: Int, _ state: inout State) {
        guard let thread = state.open.removeValue(forKey: id)?["params"]?["threadId"]?.stringValue else { return }
        let isWaiting = state.open.values.contains { $0["params"]?["threadId"]?.stringValue == thread }
        for link in state.links where link.follows(thread) {
            link.tell([
                "method": "serverRequest/resolved",
                "params": ["threadId": .string(thread), "requestId": .number(Double(id))],
            ])
        }
        change(isWaiting ? Self.waiting : Self.active, of: thread, &state)
    }

    /// Every client hears of every conversation, whether it follows it or not.
    private func change(_ status: JSONValue, of thread: String, _ state: inout State) {
        guard state.statuses[thread] != status else { return }
        state.statuses[thread] = status
        for link in state.links {
            link.tell(["method": "thread/status/changed", "params": ["threadId": .string(thread), "status": status]])
        }
    }

    private final class Link: CodexByteLink {
        private struct State {
            var isUpgraded = false
            var isClosed = false
            var threads: Set<String> = []
        }

        private let state = Mutex(State())
        private let served = AsyncStream<[UInt8]>.makeStream()
        private let take: @Sendable (JSONValue, Link) -> Void

        init(_ take: @escaping @Sendable (JSONValue, Link) -> Void) {
            self.take = take
        }

        var isClosed: Bool { state.withLock(\.isClosed) }

        func follow(_ thread: String) { state.withLock { _ = $0.threads.insert(thread) } }
        func follows(_ thread: String) -> Bool { state.withLock { $0.threads.contains(thread) } }

        func tell(_ message: JSONValue) {
            guard let json = try? JSONEncoder().encode(message) else { return }
            served.continuation.yield(ServerFrames.frame(0x1, Array(json)))
        }

        func write(_ bytes: [UInt8]) async throws {
            let isFirst = state.withLock { state in
                defer { state.isUpgraded = true }
                return !state.isUpgraded
            }
            if isFirst {
                served.continuation.yield(ServerFrames.accepted)
            } else {
                let payload = try ServerFrames.unmasked(bytes).payload
                take(try JSONDecoder().decode(JSONValue.self, from: Data(payload)), self)
            }
        }

        func read() async throws -> [UInt8]? {
            for await bytes in served.stream { return bytes }
            return nil
        }

        func close() {
            state.withLock { $0.isClosed = true }
            served.continuation.finish()
        }
    }
}
