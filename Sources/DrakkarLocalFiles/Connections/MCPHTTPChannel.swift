import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a channel gets the `Authorization` of each request: this machine's sign-in to the connection's server.
package protocol MCPSignInSource: Sendable {
    /// The `Authorization` of the next request, `nil` when the machine is not signed in; `rejected` is the value the
    /// server just answered 401 to, renewed unless another renewal already replaced it.
    func authorization(rejected: String?) async throws(MCPClientError) -> String?
}

/// How a machine posts a message to an MCP server over HTTP.
package protocol MCPHTTPTransport: Sendable {
    /// Posts `message`, no redirect followed: it would carry the headers' secrets to another address. The request ends
    /// once `answer` has enough.
    func post(_ message: MCPHTTPMessage, answer: inout MCPHTTPAnswer) async throws(MCPClientError)
    func close() async
}

package struct MCPHTTPMessage: Sendable {
    package var address: String
    package var headers: [String: String]
    package var body: Data
    /// How long the request may take: later than the caller's own limit, which comes first and says what happened.
    package var timeout: Duration
}

/// MCP over Streamable HTTP: a POST per message, answered with JSON or an event stream.
///
/// A server whose config sends no key of its own gets the machine's sign-in, read for each request rather than once:
/// the tokens are renewed while the conversation goes on, and a renewal does not start it again. A server a network in
/// between could read gets none.
package actor MCPHTTPChannel: MCPChannel {
    private static let timeoutSlack = Duration.seconds(5)

    private let server: MCPHTTPServer
    private let signIn: (any MCPSignInSource)?
    private let transport: any MCPHTTPTransport
    private let timeout: Duration
    /// `Mcp-Session-Id` from the answer to `initialize`, sent back on every later message.
    private var sessionID: String?
    /// The version the server chose, sent on every later message as HTTP servers expect.
    private var protocolVersion: String?
    /// The tokens sent, which the words of a failure must not show.
    private var sentTokens: [String] = []
    private var posts: [Int: Task<Result<MCPHTTPAnswer, MCPClientError>, Never>] = [:]
    private var nextPost = 0
    private var isClosed = false

    /// Prepares the conversation, without `signIn` when the config sends a key of its own; nothing is sent yet.
    package init(
        server: MCPHTTPServer,
        sendsKey: Bool,
        signIn: (any MCPSignInSource)?,
        transport: @autoclosure () -> any MCPHTTPTransport,
        timeout: Duration
    ) throws(MCPClientError) {
        guard !server.url.contains(where: \.isNewline), let url = URL(string: server.url),
            let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme)
        else {
            throw .badAddress
        }
        self.server = server
        self.signIn = !sendsKey && MCPOAuthAddress.isSecure(server.url) ? signIn : nil
        self.transport = transport()
        self.timeout = timeout
    }

    package func request(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue {
        do throws(MCPClientError) {
            return try await exchange(id: id, method: method, params: params)
        } catch {
            throw error.hiding(sentTokens)
        }
    }

    package func notify(method: String) async throws(MCPClientError) {
        do throws(MCPClientError) {
            // Only a sign-in matters here, which `post` checks: a server fussy about notifications shows itself on
            // the next request, if at all.
            _ = try await post(.notification(method: method, params: nil), wanted: nil)
        } catch {
            throw error.hiding(sentTokens)
        }
    }

    package func close() async {
        isClosed = true
        let posts = Array(posts.values)
        for post in posts { post.cancel() }
        for post in posts { _ = await post.value }
        await transport.close()
    }

    private func exchange(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue {
        let wanted = RPCRequestID.number(id)
        var answer = try await post(.request(id: wanted, method: method, params: params), wanted: wanted)
        switch try answer.ended() {
        case .success(let value):
            if method == "initialize" {
                sessionID = answer.header("Mcp-Session-Id")
                protocolVersion = value["protocolVersion"]?.stringValue
            }
            return value
        case .failure(let error):
            throw .refused(method, error)
        }
    }

    /// Posts `message` with the sign-in's token; a 401 to a token gets it renewed once and the message sent again.
    private func post(_ message: RPCMessage, wanted: RPCRequestID?) async throws(MCPClientError) -> MCPHTTPAnswer {
        guard let body = try? JSONEncoder().encode(message.json) else {
            throw .notTried("The call could not be written.")
        }
        let token = try await signIn?.authorization(rejected: nil)
        var answer = try await send(body, authorization: token, wanted: wanted)
        if answer.status == 401, let token, let renewed = try await signIn?.authorization(rejected: token) {
            answer = try await send(body, authorization: renewed, wanted: wanted)
        }
        guard answer.status == 401 else { return answer }
        throw .needsSignIn(answer.header("WWW-Authenticate").flatMap(MCPOAuthChallenge.parse))
    }

    private func send(
        _ body: Data,
        authorization: String?,
        wanted: RPCRequestID?
    ) async throws(MCPClientError) -> MCPHTTPAnswer {
        var own = ["Content-Type": "application/json", "Accept": "application/json, text/event-stream"]
        own["Mcp-Session-Id"] = sessionID
        own["MCP-Protocol-Version"] = protocolVersion
        if let authorization {
            own["Authorization"] = authorization
            let token = String(authorization.dropFirst("Bearer ".count))
            if !sentTokens.contains(token) { sentTokens.append(token) }
        }
        let replaced = Set(own.keys.map { $0.lowercased() })
        let headers = server.headers.filter { !replaced.contains($0.key.lowercased()) }
        let message = MCPHTTPMessage(
            address: server.url,
            headers: headers.merging(own) { _, own in own },
            body: body,
            timeout: timeout + Self.timeoutSlack
        )
        // The channel may have been closed while the sign-in was read: a closed transport takes no message.
        guard !isClosed else { throw .cancelled }
        let post = Task { [transport] () async -> Result<MCPHTTPAnswer, MCPClientError> in
            var answer = MCPHTTPAnswer(to: wanted)
            do throws(MCPClientError) {
                try await transport.post(message, answer: &answer)
                return .success(answer)
            } catch {
                return .failure(error)
            }
        }
        let id = nextPost
        nextPost += 1
        posts[id] = post
        defer { posts[id] = nil }
        return try await withTaskCancellationHandler {
            await post.value
        } onCancel: {
            post.cancel()
        }.get()
    }
}
