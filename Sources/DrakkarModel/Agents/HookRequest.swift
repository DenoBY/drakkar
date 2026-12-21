#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct HookRequest: Sendable {
    package var route: HookRoute
    /// The agent that sends it, from `X-Drakkar-Agent-Kind`: the default agent when the header is missing.
    package var agent: AgentKind
    /// The agent's pane, from `X-Drakkar-Agent`.
    package var agentID: String?
    package var body: [UInt8]
    /// The line a ``HookRoute/flow`` request asks the check of, from its URL; `nil` for another route, or a request
    /// that names no line.
    package var flow: FlowCheckCall?
    package var connection: HookConnectionPorts?

    package init(
        route: HookRoute,
        agent: AgentKind = .defaultAgent,
        agentID: String?,
        body: [UInt8],
        flow: FlowCheckCall? = nil,
        connection: HookConnectionPorts? = nil
    ) {
        self.route = route
        self.agent = agent
        self.agentID = agentID
        self.body = body
        self.flow = flow
        self.connection = connection
    }

    package init(
        admission: HookAdmission,
        targetWithQuery target: String,
        body: [UInt8],
        connection: HookConnectionPorts?
    ) {
        self.init(
            route: admission.route,
            agent: admission.agent,
            agentID: admission.agentID,
            body: body,
            flow: admission.route == .flow ? FlowCheckCall(uri: target) : nil,
            connection: connection
        )
    }
}

package struct HookConnectionPorts: Sendable, Hashable {
    package var caller: UInt16
    package var server: UInt16

    package init?(caller: UInt16?, server: UInt16?) {
        guard let caller, let server else { return nil }
        self.caller = caller
        self.server = server
    }
}

package struct HookAnswer: Sendable, Hashable {
    package var status: Int
    package var body: [UInt8]
    /// What the body is, such as the agent's JSON output refusing an edit.
    package var contentType: String
    /// Called once with whether the answer was written to the agent, for an answer that counts only then, such as
    /// reports of workspaces; not part of what the answer is.
    package var settle: (@Sendable (_ written: Bool) -> Void)?

    package static func == (lhs: HookAnswer, rhs: HookAnswer) -> Bool {
        lhs.status == rhs.status && lhs.body == rhs.body && lhs.contentType == rhs.contentType
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(status)
        hasher.combine(body)
        hasher.combine(contentType)
    }

    package init(status: Int, body: [UInt8], contentType: String = "text/plain; charset=utf-8") {
        self.status = status
        self.body = body
        self.contentType = contentType
    }

    /// The agent's JSON output to a hook, such as a refusal of a file edit.
    package static func json(_ body: [UInt8]) -> HookAnswer {
        HookAnswer(status: 200, body: body, contentType: "application/json")
    }

    package static let empty = HookAnswer(status: 200, body: [])
    /// Work that goes on past its deadline, such as a copy into an agent's copy.
    package static let accepted = HookAnswer(status: 202, body: [])
    package static let badRequest = HookAnswer(status: 400, body: [])
    package static let forbidden = HookAnswer(status: 403, body: [])
    package static let notFound = HookAnswer(status: 404, body: [])
}

extension HookAnswer {
    package init(_ status: HookStatus) {
        self.init(status: status.code, body: [])
    }

    package init(output: Data?) {
        self = output.map { .json([UInt8]($0)) } ?? .empty
    }

    package init(_ reports: WorkspaceReportsAnswer?) {
        self.init(status: HookStatus.ok.code, body: Array((reports?.text ?? "").utf8))
        settle = reports?.settle
    }

    package init(_ message: MCPHTTPResponder.Answer) {
        switch message {
        case .accepted: self = .accepted
        case .ok(let body): self = .json([UInt8](body))
        case .badRequest(let body):
            self = .json([UInt8](body))
            status = HookStatus.badRequest.code
        }
    }
}
