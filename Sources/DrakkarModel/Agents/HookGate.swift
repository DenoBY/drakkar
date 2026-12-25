/// The statuses a hook server answers with by itself, the same on the Mac and on a server.
package enum HookStatus: Int, Sendable, Hashable {
    case ok = 200
    case accepted = 202
    case badRequest = 400
    case forbidden = 403
    case notFound = 404
    case methodNotAllowed = 405
    case payloadTooLarge = 413
    case headersTooLarge = 431
    case serviceUnavailable = 503

    /// The status code, such as 403.
    package var code: Int { rawValue }

    /// The reason phrase of the status line, such as `Forbidden`.
    package var reason: String {
        switch self {
        case .ok: "OK"
        case .accepted: "Accepted"
        case .badRequest: "Bad Request"
        case .forbidden: "Forbidden"
        case .notFound: "Not Found"
        case .methodNotAllowed: "Method Not Allowed"
        case .payloadTooLarge: "Payload Too Large"
        case .headersTooLarge: "Request Header Fields Too Large"
        case .serviceUnavailable: "Service Unavailable"
        }
    }

    /// The `Allow` header's value: a 405 names the one method the server takes, as HTTP requires.
    package var allow: String? {
        self == .methodNotAllowed ? "POST" : nil
    }
}

/// A request a ``HookGate`` let through, read from its head.
package struct HookAdmission: Sendable, Hashable {
    package var route: HookRoute
    /// The agent from `X-Drakkar-Agent-Kind`, one the machine runs; the default agent when the header is missing.
    package var agent: AgentKind
    /// The pane from `X-Drakkar-Agent`; `nil` when the header is missing or empty.
    package var agentID: String?

    package init(route: HookRoute, agent: AgentKind, agentID: String?) {
        self.route = route
        self.agent = agent
        self.agentID = agentID
    }

    /// The pool whose slot the request holds while it is answered.
    package var pool: HookPool { route.pool }
}

/// Why a ``HookGate`` refused a request.
package struct HookRefusal: Error, Sendable, Hashable {
    package enum Reason: Sendable, Hashable {
        case missingToken
        case wrongToken
        /// The token header is `${DRAKKAR_TOKEN}` itself: the agent no longer fills in the variables of its headers.
        case unexpandedToken
        case unknownRoute
        case methodNotAllowed
        case unknownAgent
    }

    package var reason: Reason
    /// The route the target names, `nil` for a path no hook server answers.
    package var route: HookRoute?
    /// The agent the request names, as ``HookAdmission/agent`` reads it; `nil` for one the machine does not run.
    package var agent: AgentKind?

    package init(reason: Reason, route: HookRoute?, agent: AgentKind?) {
        self.reason = reason
        self.route = route
        self.agent = agent
    }

    /// The status the refusal is answered with.
    package var status: HookStatus {
        switch reason {
        case .missingToken, .wrongToken, .unexpandedToken: .forbidden
        case .unknownAgent: .badRequest
        case .unknownRoute: .notFound
        case .methodNotAllowed: .methodNotAllowed
        }
    }

    /// The line a hook server logs for the refusal; `nil` for a request without a token, such as any local process
    /// probing the port, and a path or method of no note, such as an MCP client's `GET`.
    package var logMessage: String? {
        switch reason {
        case .wrongToken:
            "Hook request without a valid token refused"
        case .unexpandedToken:
            "\(route == .mcp ? "MCP" : "Hook") request with an unexpanded token: "
                + "\(agent?.productName ?? "an unknown agent") did not fill in the headers"
        case .unknownAgent:
            "Hook request of an agent this machine does not run refused"
        case .missingToken, .unknownRoute, .methodNotAllowed:
            nil
        }
    }
}

/// Decides on a request to a hook server by its head alone, before any of its body is read: the token first, so a
/// process without it learns nothing of the routes, then the path, the method and the agent.
package struct HookGate: Sendable {
    private let token: String
    private let routes: Set<HookRoute>
    private let agents: Set<AgentKind>

    /// The token header as Drakkar writes it, for the agent to fill in from its environment.
    package static let unexpandedToken = "${\(DrakkarEnvironment.token)}"

    /// Creates a gate.
    ///
    /// - Parameters:
    ///   - token: The secret every request carries in ``HookHeader/token``.
    ///   - routes: The routes the server answers, ``HookRoute/withShim`` or ``HookRoute/withoutShim``.
    ///   - agents: The agents whose requests the server answers: those the machine has an adapter of.
    package init(token: String, routes: Set<HookRoute>, agents: Set<AgentKind>) {
        self.token = token
        self.routes = routes
        self.agents = agents
    }

    /// Admits or refuses a request.
    ///
    /// - Parameters:
    ///   - method: The request's method.
    ///   - target: The request's target, the query included.
    ///   - header: The value of a header by name, whatever the case of the name in the request.
    /// - Returns: What the head names, or why the request is refused.
    package func check(
        method: String,
        target: String,
        header: (String) -> String?
    ) -> Result<HookAdmission, HookRefusal> {
        let route = HookRoute(target: target)
        let agent = agent(named: header(HookHeader.agentKind))
        func refusal(_ reason: HookRefusal.Reason) -> Result<HookAdmission, HookRefusal> {
            .failure(HookRefusal(reason: reason, route: route, agent: agent))
        }
        guard let sent = header(HookHeader.token) else { return refusal(.missingToken) }
        guard Self.tokensMatch(sent, token) else {
            return refusal(sent == Self.unexpandedToken ? .unexpandedToken : .wrongToken)
        }
        guard let route, routes.contains(route) else { return refusal(.unknownRoute) }
        guard method == "POST" else { return refusal(.methodNotAllowed) }
        guard let agent else { return refusal(.unknownAgent) }
        let agentID = header(HookHeader.agent).flatMap { $0.isEmpty ? nil : $0 }
        return .success(HookAdmission(route: route, agent: agent, agentID: agentID))
    }

    /// Claude Code's hook files leave the header out, so a request without it is the default agent's.
    private func agent(named name: String?) -> AgentKind? {
        guard let name else { return .defaultAgent }
        return AgentKind(rawValue: name).flatMap { agents.contains($0) ? $0 : nil }
    }

    /// A fresh random token: 32 bytes in lowercase hex.
    package static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        let digits = Array("0123456789abcdef")
        return String(
            (0..<32).flatMap { _ in
                let byte = UInt8.random(in: .min ... .max, using: &generator)
                return [digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]
            }
        )
    }

    /// Returns whether `text` has the shape of a token ``makeToken()`` makes.
    package static func isToken(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    /// Compares without stopping at the first difference, so the time taken does not tell how much of the token a
    /// guess got right.
    package static func tokensMatch(_ sent: String, _ token: String) -> Bool {
        let left = Array(sent.utf8)
        let right = Array(token.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
