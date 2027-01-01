import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

final class CodexAskingTab: Sendable {
    static let leftQuestion =
        [
            "turn_id": "t1", "tool_name": "request_user_input_async", "tool_use_id": "call_9",
            "tool_input": ["questions": [["title": "Still there?"]]],
        ] as [String: JSONValue]

    let pane = "pane-1"
    let server = FakeCodexServer()
    let queue = TakenRequests()
    let asks: CodexPendingAsks
    private let source = AsyncStream<AgentLiveNews>.makeStream()
    private let folder: TempFolder
    private let request: URL
    let told: ToldAsks
    private let passed = Mutex(0)
    private let sent = Mutex(0)
    private let reading = Mutex<Task<Void, Never>?>(nil)

    init(isAnswerable: Bool = true, wasThere: Bool = false) throws {
        folder = try TempFolder()
        let sockets = CodexSockets(temporary: folder.url, support: folder.url)
        if wasThere {
            // The tab ran before the host, which knows nothing of its window.
            try FileManager.default.createDirectory(at: sockets.folder, withIntermediateDirectories: true)
            try Data().write(to: URL(filePath: sockets.path(forPane: pane)))
        }
        request = URL(filePath: sockets.path(of: .reopen, ofPane: pane))
        try FileManager.default.createDirectory(
            atPath: folder.url.path + "/codex/tabs",
            withIntermediateDirectories: true
        )
        try Data("/fake/codex".utf8).write(to: URL(filePath: sockets.path(of: .program, ofPane: pane)))
        asks = CodexPendingAsks(CodexTabReach(sockets: sockets, dialer: server, processes: queue, log: nil))
        asks.setAnswerable(isAnswerable)
        let followed = asks.following(source.stream, ofPane: pane)
        told = ToldAsks(of: asks)
        reading.withLock {
            $0 = Task { [weak self] in for await _ in followed { self?.passed.withLock { $0 += 1 } } }
        }
        tell(.sessionStarted(reason: .startup, title: nil))
    }

    static func withAnsweredSubagent() async throws -> CodexAskingTab {
        let (tab, subagent) = (try CodexAskingTab(), "01a2b975-aa29-76e1-aac6-400e6895f666")
        tab.server.ask(
            "item/commandExecution/requestApproval",
            1,
            in: subagent,
            ["kind": "command", "itemId": "exec-1", "command": "ls", "cwd": "/p"]
        )
        tab.waits(CodexHookSamples.session, subagent: subagent)
        #expect(await tab.give(.allow, to: try await tab.ask()))
        return tab
    }

    deinit { reading.withLock(\.self)?.cancel() }

    var closed: [PendingAsk.ID] { told.closed }

    /// What was closed before now, told by an ask of another tab that comes after it.
    var closedNow: [PendingAsk.ID] {
        get async throws {
            let count = told.appeared.count
            let other = AsyncStream<AgentLiveNews>.makeStream()
            let following = asks.following(other.stream, ofPane: "pane-2")
            defer { withExtendedLifetime(following) {} }
            try hook("PostToolUse", Self.leftQuestion, pane: "pane-2")
            _ = try await ask(count)
            return closed
        }
    }

    func ask(_ place: Int = 0) async throws -> PendingAsk { try await told.ask(place).ask }

    func give(_ answer: PendingAskAnswer, to ask: PendingAsk) async -> Bool {
        await told.appeared.first { $0.ask.id == ask.id }?.delivery.answer(answer) ?? false
    }

    func shows(_ session: String) {
        tell(.sessionStarted(reason: .clear, title: nil), in: session)
    }

    private func tell(
        _ kind: AgentEvent.Kind,
        of subagent: String? = nil,
        in session: String = CodexHookSamples.session
    ) {
        let event = AgentEvent(
            agent: .codex,
            paneID: pane,
            sessionID: session,
            subagentID: subagent,
            receivedAt: Date(),
            kind: kind
        )
        tell(.notice(.event(event)))
    }

    private func tell(_ told: AgentLiveNews) {
        sent.withLock { $0 += 1 }
        source.continuation.yield(told)
    }

    func waits(_ session: String, subagent: String? = nil) {
        tell(.needsUser(activity: nil, ask: nil), of: subagent)
    }

    func goes(_ status: AgentPresence.Status) {
        tell(
            .running([
                AgentPresence(pid: 1, sessionID: CodexHookSamples.session, status: status, statusUpdatedAt: Date())
            ])
        )
    }

    // MARK: - Its window

    /// The session the tab was asked to open its window with; the tab takes the request away.
    var askedForWindow: String? {
        try? String(contentsOf: request, encoding: .utf8)
    }

    func takeRequest() throws { try FileManager.default.removeItem(at: request) }

    func isAskedForWindow() async -> Bool {
        await eventually { self.askedForWindow == CodexHookSamples.session }
    }

    func isLeftAlone() async -> Bool { await !eventually(looks: 40) { self.askedForWindow != nil } }

    func type() {
        asks.take(AgentViewParams(agentID: pane, hasUnsentText: true))
    }

    func prompt(_ text: String) throws { try hook("UserPromptSubmit", ["prompt": .string(text)]) }

    func hears() async {
        #expect(await eventually { self.passed.withLock(\.self) == self.sent.withLock(\.self) })
    }

    func hook(_ name: String, _ fields: [String: JSONValue], pane: String? = nil) throws {
        let own: [String: JSONValue] = [
            "hook_event_name": .string(name), "session_id": .string(CodexHookSamples.session),
        ]
        let body = try JSONEncoder().encode(own.merging(fields) { $1 })
        var event = try CodexHookEvent(json: body, agentID: pane ?? self.pane)
        event.receivedAt = Date()
        asks.note(event)
    }
}

final class TakenRequests: ProcessRunner {
    private let ran = Mutex<[ProcessRequest]>([])

    var requests: [ProcessRequest] { ran.withLock(\.self) }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        ran.withLock { $0.append(request) }
        return ProcessResult(status: 0)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
