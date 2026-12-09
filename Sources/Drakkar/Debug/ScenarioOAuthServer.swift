#if DEBUG
import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization

/// An MCP server that asks for a sign-in and its authorization server, on one port of 127.0.0.1, as Atlassian's answer:
/// a 401 naming its resource metadata, dynamic registration, PKCE S256, refresh tokens that rotate, revocation.
///
/// A scenario starts it in `prepare`, saves ``connection(named:)`` and signs in through Settings with
/// ``ScenarioBrowser``; ``expireAccessTokens()``, ``revokeSignIns()`` and ``counts`` play and check what the server
/// does between calls.
nonisolated final class ScenarioOAuthServer: Sendable {
    struct Tool: Sendable {
        let name: String
        let summary: String
    }

    /// The tools it lists to a signed-in client.
    static let tools = [
        Tool(name: "search_issues", summary: "Searches issues"),
        Tool(name: "get_issue", summary: "Reads one issue"),
    ]

    /// What it saw and did since it started.
    struct Counts: Sendable, Equatable {
        /// The `client_name` of each registration, in order.
        var registrations: [String] = []
        /// Requests to the token endpoint, codes and renewals alike.
        var tokenRequests = 0
        /// Renewals with a refresh token, refused ones too.
        var refreshes = 0
        /// Renewals refused with `invalid_grant`.
        var refusedRefreshes = 0
        /// The tokens revoked, in order.
        var revoked: [String] = []
        /// MCP requests refused with a 401.
        var unauthorized = 0
        /// The `tools/call` names, in order.
        var toolCalls: [String] = []
    }

    private let fake: Fake
    private let http: ScenarioHTTPServer

    /// The MCP endpoint, the connection's address.
    var url: String { "http://127.0.0.1:\(http.port)/mcp" }
    var counts: Counts { fake.withLock { $0.counts } }

    private init(fake: Fake, http: ScenarioHTTPServer) {
        self.fake = fake
        self.http = http
    }

    /// Starts on a free port of 127.0.0.1.
    ///
    /// - Throws: When it can't listen.
    static func start() async throws -> ScenarioOAuthServer {
        let fake = Fake()
        let http = try await ScenarioHTTPServer.start { fake.answer($0) }
        return ScenarioOAuthServer(fake: fake, http: http)
    }

    func stop() {
        http.stop()
    }

    /// An MCP connection over HTTP to this server, with no key: it signs in.
    func connection(named name: String) -> Connection {
        Connection(name: name, kind: .mcpHTTP(MCPHTTPServer(url: url)))
    }

    /// The config to paste in Add connection for the same connection.
    func configJSON(named name: String) -> String {
        #"{ "mcpServers": { "\#(name)": { "type": "http", "url": "\#(url)" } } }"#
    }

    // MARK: - What the scenario plays

    /// Stops taking every access token given so far: the next call gets a 401, renews and goes on unnoticed.
    func expireAccessTokens() {
        fake.withLock { $0.accessTokens.removeAll() }
    }

    /// Forgets every token given so far, as a user who revokes the app at the server: the next call gets a 401 and its
    /// renewal `invalid_grant`, and the sign-in has expired.
    func revokeSignIns() {
        fake.withLock { state in
            state.accessTokens.removeAll()
            state.refreshTokens.removeAll()
        }
    }

    /// Gives access tokens that last `seconds` from now on; under a minute, Drakkar renews before each call.
    func issueAccessTokens(lasting seconds: Int) {
        fake.withLock { $0.accessLifetime = seconds }
    }

    /// Makes the authorization page answer `access_denied`, as Cancel on the consent page does; `false` allows again.
    func denyAccess(_ denies: Bool) {
        fake.withLock { $0.deniesAccess = denies }
    }

    private struct Grant {
        var clientID: String
        var redirect: String
        var challenge: String
        var resource: String
    }

    private struct State {
        var counts = Counts()
        var clients: [String: [String]] = [:]
        var codes: [String: Grant] = [:]
        var accessTokens: Set<String> = []
        var refreshTokens: Set<String> = []
        var issued = 0
        var accessLifetime = 3600
        var deniesAccess = false
    }

    /// The server's state and its answers; each answer takes its own address from the request's `Host`, so the
    /// listener's handler holds no reference back to the server.
    private final class Fake: Sendable {
        typealias Response = ScenarioHTTPServer.Response

        private let mutex = Mutex(State())

        fileprivate func withLock<Value: Sendable>(_ body: (inout State) -> Value) -> Value {
            mutex.withLock { body(&$0) }
        }

        func answer(_ request: ScenarioHTTPServer.Request) -> Response {
            let origin = "http://\(request.headers["host"] ?? "")"
            switch request.path {
            case "/mcp":
                return mcp(request, origin: origin)
            case "/.well-known/oauth-protected-resource/mcp":
                return .json(
                    #"{"resource":"\#(origin)/mcp","authorization_servers":["\#(origin)"],"#
                        + #""scopes_supported":["read:jira-work","write:jira-work","offline_access"]}"#
                )
            case "/.well-known/oauth-authorization-server":
                return .json(
                    #"{"issuer":"\#(origin)","authorization_endpoint":"\#(origin)/authorize","#
                        + #""token_endpoint":"\#(origin)/token","registration_endpoint":"\#(origin)/register","#
                        + #""revocation_endpoint":"\#(origin)/revoke","response_types_supported":["code"],"#
                        + #""grant_types_supported":["authorization_code","refresh_token"],"#
                        + #""code_challenge_methods_supported":["S256"],"token_endpoint_auth_methods_supported":["none"]}"#
                )
            case "/register":
                return register(request)
            case "/authorize":
                return authorize(request.query)
            case "/token":
                return token(request.form, resource: "\(origin)/mcp")
            case "/revoke":
                withLock { $0.counts.revoked.append(request.form["token"] ?? "") }
                return Response()
            default:
                return Response(status: 404)
            }
        }

        private func mcp(_ request: ScenarioHTTPServer.Request, origin: String) -> Response {
            let json = try? JSONDecoder().decode(JSONValue.self, from: request.body)
            let bearer = request.headers["authorization"].flatMap {
                $0.hasPrefix("Bearer ") ? String($0.dropFirst(7)) : nil
            }
            let accepted = withLock { state in
                let accepted = bearer.map { state.accessTokens.contains($0) } ?? false
                if !accepted { state.counts.unauthorized += 1 }
                return accepted
            }
            guard accepted else {
                let metadata = "\(origin)/.well-known/oauth-protected-resource/mcp"
                return Response(status: 401, headers: ["WWW-Authenticate": #"Bearer resource_metadata="\#(metadata)""#])
            }
            switch json?["method"]?.stringValue {
            case "initialize":
                return result(
                    #"{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"#
                        + #""serverInfo":{"name":"tracker","version":"1"}}"#,
                    to: json
                )
            case "tools/list":
                let tools: [JSONValue] = ScenarioOAuthServer.tools.map { tool in
                    [
                        "name": .string(tool.name),
                        "description": .string(tool.summary),
                        "inputSchema": ["type": "object", "properties": [:]],
                    ]
                }
                let list = (try? JSONEncoder().encode(JSONValue.object(["tools": .array(tools)])))
                    .flatMap { String(bytes: $0, encoding: .utf8) }
                return result(list ?? #"{"tools":[]}"#, to: json)
            case "tools/call":
                let name = json?["params"]?["name"]?.stringValue ?? ""
                withLock { $0.counts.toolCalls.append(name) }
                return result(#"{"content":[{"type":"text","text":"\#(name) answered"}]}"#, to: json)
            default:
                return Response(status: 202)
            }
        }

        private func result(_ result: String, to request: JSONValue?) -> Response {
            let id = request?["id"].flatMap { try? JSONEncoder().encode($0) }
                .flatMap { String(bytes: $0, encoding: .utf8) }
            return .json(#"{"jsonrpc":"2.0","id":\#(id ?? "null"),"result":\#(result)}"#)
        }

        private func register(_ request: ScenarioHTTPServer.Request) -> Response {
            let json = try? JSONDecoder().decode(JSONValue.self, from: request.body)
            guard case .array(let list)? = json?["redirect_uris"] else {
                return .json(#"{"error":"invalid_client_metadata"}"#, status: 400)
            }
            let uris = list.compactMap(\.stringValue)
            return withLock { state in
                state.counts.registrations.append(json?["client_name"]?.stringValue ?? "")
                let id = "client-\(state.counts.registrations.count)"
                state.clients[id] = uris
                return .json(#"{"client_id":"\#(id)","token_endpoint_auth_method":"none"}"#, status: 201)
            }
        }

        private func authorize(_ query: [String: String]) -> Response {
            guard let redirect = query["redirect_uri"], let id = query["client_id"], let back = query["state"],
                query["code_challenge_method"] == "S256", let challenge = query["code_challenge"]
            else { return Response(status: 400) }
            let location = withLock { state -> String? in
                guard state.clients[id]?.contains(redirect) == true else { return nil }
                if state.deniesAccess { return "\(redirect)?error=access_denied&state=\(back)" }
                state.issued += 1
                let code = "code-\(state.issued)"
                state.codes[code] = Grant(
                    clientID: id,
                    redirect: redirect,
                    challenge: challenge,
                    resource: query["resource"] ?? ""
                )
                return "\(redirect)?code=\(code)&state=\(back)"
            }
            guard let location else { return Response(status: 400) }
            return Response(status: 302, headers: ["Location": location])
        }

        private func token(_ form: [String: String], resource: String) -> Response {
            withLock { state in
                state.counts.tokenRequests += 1
                switch form["grant_type"] {
                case "authorization_code":
                    guard let code = form["code"], let grant = state.codes.removeValue(forKey: code),
                        grant.clientID == form["client_id"], grant.redirect == form["redirect_uri"],
                        grant.resource == resource, form["resource"] == resource,
                        MCPOAuthPKCE(verifier: form["code_verifier"] ?? "").challenge == grant.challenge
                    else { return .json(#"{"error":"invalid_grant"}"#, status: 400) }
                    return Self.issue(&state)
                case "refresh_token":
                    state.counts.refreshes += 1
                    guard let refresh = form["refresh_token"], state.refreshTokens.remove(refresh) != nil else {
                        state.counts.refusedRefreshes += 1
                        return .json(#"{"error":"invalid_grant"}"#, status: 400)
                    }
                    return Self.issue(&state)
                default:
                    return .json(#"{"error":"unsupported_grant_type"}"#, status: 400)
                }
            }
        }

        private static func issue(_ state: inout State) -> Response {
            state.issued += 1
            let access = "access-\(state.issued)"
            let refresh = "refresh-\(state.issued)"
            state.accessTokens.insert(access)
            state.refreshTokens.insert(refresh)
            return .json(
                #"{"access_token":"\#(access)","refresh_token":"\#(refresh)","expires_in":\#(state.accessLifetime),"#
                    + #""token_type":"Bearer","scope":"read:jira-work write:jira-work offline_access"}"#
            )
        }
    }
}
#endif
