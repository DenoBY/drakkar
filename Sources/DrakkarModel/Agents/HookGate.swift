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

    package var code: Int { rawValue }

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
    /// The agent from `X-Drakkar-Agent-Kind`; the default agent when the header is missing or names no agent.
    package var agent: AgentKind
    /// The pane from `X-Drakkar-Agent`; `nil` when the header is missing or empty.
    package var agentID: String?

    package init(route: HookRoute, agent: AgentKind, agentID: String?) {
        self.route = route
        self.agent = agent
        self.agentID = agentID
    }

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
    }

    package var reason: Reason
    /// The route the target names, `nil` for a path no hook server answers.
    package var route: HookRoute?
    /// The agent the request names, as ``HookAdmission/agent`` reads it.
    package var agent: AgentKind

    package init(reason: Reason, route: HookRoute?, agent: AgentKind) {
        self.reason = reason
        self.route = route
        self.agent = agent
    }

    package var status: HookStatus {
        switch reason {
        case .missingToken, .wrongToken, .unexpandedToken: .forbidden
        case .unknownRoute: .notFound
        case .methodNotAllowed: .methodNotAllowed
        }
    }

    /// The line a hook server logs for the refusal; `nil` for a path or method of no note, such as an MCP client's
    /// `GET`.
    package var logMessage: String? {
        switch reason {
        case .missingToken, .wrongToken:
            "Hook request without a valid token refused"
        case .unexpandedToken:
            "\(route == .mcp ? "MCP" : "Hook") request with an unexpanded token: \(agent.productName) did not fill "
                + "in the headers"
        case .unknownRoute, .methodNotAllowed:
            nil
        }
    }
}

/// Decides on a request to a hook server by its head alone, before any of its body is read: the token first, so a
/// process without it learns nothing of the routes, then the path, then the method.
package struct HookGate: Sendable {
    private let token: String
    private let routes: Set<HookRoute>

    /// The token header as Drakkar writes it, for the agent to fill in from its environment.
    package static let unexpandedToken = "${\(DrakkarEnvironment.token)}"

    /// Creates a gate.
    ///
    /// - Parameters:
    ///   - token: The secret every request carries in ``HookHeader/token``.
    ///   - routes: The routes the server answers, ``HookRoute/withShim`` or ``HookRoute/withoutShim``.
    package init(token: String, routes: Set<HookRoute>) {
        self.token = token
        self.routes = routes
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
        let named = header(HookHeader.agentKind).flatMap(AgentKind.init(rawValue:))
        let agent = named.flatMap { $0.isAgent ? $0 : nil } ?? .defaultAgent
        func refusal(_ reason: HookRefusal.Reason) -> Result<HookAdmission, HookRefusal> {
            .failure(HookRefusal(reason: reason, route: route, agent: agent))
        }
        guard let sent = header(HookHeader.token) else { return refusal(.missingToken) }
        guard Self.tokensMatch(sent, token) else {
            return refusal(sent == Self.unexpandedToken ? .unexpandedToken : .wrongToken)
        }
        guard let route, routes.contains(route) else { return refusal(.unknownRoute) }
        guard method == "POST" else { return refusal(.methodNotAllowed) }
        let agentID = header(HookHeader.agent).flatMap { $0.isEmpty ? nil : $0 }
        return .success(HookAdmission(route: route, agent: agent, agentID: agentID))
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
