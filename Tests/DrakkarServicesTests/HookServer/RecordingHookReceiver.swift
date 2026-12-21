import DrakkarModel
import Foundation
import Synchronization

@testable import DrakkarHost
@testable import DrakkarServices

/// A receiver that reads the hooks as this Mac's host does, with the model's translator, and keeps their events,
/// the status lines and the sessions forgotten; what else the host does, a test says.
final class RecordingHookReceiver: QueuedHookReceiver, Sendable {
    let order = HookOrder()
    /// Reads a hook's body into the event it tells, `nil` for one Drakkar does not follow, and what the reply may
    /// hold; `nil` for a body that is not a hook.
    typealias Read = @Sendable (_ body: Data, _ agentID: String?) -> (event: AgentEvent?, reply: AgentHookReply)?

    let events: AsyncStream<AgentEvent>
    private let continuation: AsyncStream<AgentEvent>.Continuation
    private let read: Read
    let window: WindowAnswers
    private let flowChecks: FlowChecks
    private let reports: Reports
    private let limits: HookLimits
    typealias FlowChecks = @Sendable (HookRequest) async -> Data?
    typealias Reports = @Sendable (_ agentID: String) async -> WorkspaceReportsAnswer?
    let statusLines = Mutex<[Data]>([])
    /// The pane each status line named, in the order of ``statusLines``.
    let statusLinePanes = Mutex<[String?]>([])
    let forgotten = Mutex<[String]>([])
    /// The output it answers a file edit of each pane with, as the host's refusal; none for a pane not in it.
    let editAnswers = Mutex<[String: Data]>([:])
    /// The output it answers a session start of each pane with, as the host's context; none for a pane not in it.
    let contextAnswers = Mutex<[String: Data]>([:])
    /// Fills the agents' copies posted to `/copy`; without it nothing is done for them.
    let fill = Mutex<(@Sendable (AgentCopyPost) async -> Bool)?>(nil)

    /// Reads Claude Code's hooks with one translator, as the host does.
    convenience init(
        peers: any LoopbackPeers = UnknownLoopbackPeers(),
        limits: HookLimits = .standard,
        flowChecks: @escaping FlowChecks = { _ in nil },
        reports: @escaping Reports = { _ in nil }
    ) {
        let translator = Mutex(ClaudeHookTranslator())
        self.init(peers: peers, limits: limits, flowChecks: flowChecks, reports: reports) { body, agentID in
            guard var hook = try? ClaudeHookEvent(json: body, agentID: agentID) else { return nil }
            hook.receivedAt = Date()
            return (translator.withLock { $0.translate(hook) }, hook.reply)
        }
    }

    init(
        peers: any LoopbackPeers = UnknownLoopbackPeers(),
        limits: HookLimits = .standard,
        flowChecks: @escaping FlowChecks = { _ in nil },
        reports: @escaping Reports = { _ in nil },
        read: @escaping Read
    ) {
        self.read = read
        self.limits = limits
        self.flowChecks = flowChecks
        self.reports = reports
        window = WindowAnswers(
            environments: ShellEnvironments(callers: HookCallerCheck(peers: peers), log: DrakkarLog.silent)
        )
        (events, continuation) = AsyncStream.makeStream(of: AgentEvent.self)
    }

    func receiveHook(_ request: HookRequest) async -> HookAnswer {
        let agentID = request.agentID
        guard let told = read(Data(request.body), agentID) else { return .badRequest }
        if let event = told.event { continuation.yield(event) }
        let output: Data? = agentID.flatMap { id in
            switch told.reply {
            case .editCheck: editAnswers.withLock { $0[id] }
            case .context: contextAnswers.withLock { $0[id] }
            case .empty: nil
            }
        }
        return output.map { .json([UInt8]($0)) } ?? .empty
    }

    func receiveStatusLine(_ request: HookRequest) async -> HookAnswer {
        statusLines.withLock { $0.append(Data(request.body)) }
        statusLinePanes.withLock { $0.append(request.agentID) }
        return .empty
    }

    func answer(_ request: HookRequest) async -> HookAnswer {
        switch request.route {
        case .hook, .statusLine:
            return .notFound
        case .env:
            return await window.environments.answer(request)
        case .flow:
            guard let call = request.flow else { return .badRequest }
            let output = await HookWaits.flow(within: call.deadline) { await self.flowChecks(request) }
            return output.map { .json([UInt8]($0)) } ?? .empty
        case .copy:
            let status = await HookWaits.copy(request.body, within: limits.copy) { await self.fillAgentCopy($0) }
            return HookAnswer(status: status.code, body: [])
        case .reports:
            let answer = await HookWaits.reports(of: request.agentID, within: limits.reportWait, wait: reports)
            var reply = HookAnswer(status: 200, body: Array((answer?.text ?? "").utf8))
            reply.settle = answer?.settle
            return reply
        case .mcp:
            let answer = await MCPHTTPResponder(serverVersion: "1.2.3")
                .answer(to: Data(request.body), agentID: request.agentID, agent: request.agent, tools: window.tools)
            return switch answer {
            case .accepted: .accepted
            case .ok(let body): .json([UInt8](body))
            case .badRequest: .badRequest
            }
        }
    }

    func provideMCPTools(_ handler: any MCPToolHandler) {
        window.tools.set(handler)
    }

    func provideAgentEnvironment(_ provider: AgentEnvironmentProvider) {
        window.environments.set(provider)
    }

    func forget(session: String) async {
        forgotten.withLock { $0.append(session) }
    }

    private func fillAgentCopy(_ post: AgentCopyPost) async -> Bool {
        guard let fill = fill.withLock({ $0 }) else { return false }
        return await fill(post)
    }
}
