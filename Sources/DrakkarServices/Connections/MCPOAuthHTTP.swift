import DrakkarCore
import DrakkarModel
import Foundation

/// The requests of a sign-in on this Mac: metadata, registration, tokens and revocation.
///
/// Nothing of them stays behind, and no redirect is followed: a token or a code goes only where it was sent.
struct MCPOAuthHTTP: Sendable {
    /// The most bytes an answer may bring: metadata and tokens are small.
    static let answerLimit = 1024 * 1024

    /// An answer: its status, the one header a sign-in reads, and the body.
    struct Reply: Sendable {
        var status: Int
        var challenge: String?
        var body: Data
    }

    private let timeout: Duration
    private let proxy: ConnectionProxySource

    init(timeout: Duration = .seconds(30), proxy: @escaping ConnectionProxySource = { nil }) {
        self.proxy = proxy
        self.timeout = timeout
    }

    /// Reads the JSON at `url`.
    ///
    /// - Throws: `MCPSignInError.unreachable` or `.cancelled`.
    func get(_ url: URL) async throws(MCPSignInError) -> Reply {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await perform(request)
    }

    /// Sends a request of the sign-in.
    ///
    /// - Throws: `MCPSignInError.unreachable` or `.cancelled`.
    func send(_ sent: MCPOAuthRequest) async throws(MCPSignInError) -> Reply {
        var request = URLRequest(url: sent.url)
        request.httpMethod = "POST"
        for (name, value) in sent.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.httpBody = sent.body
        return try await perform(request)
    }

    /// Asks the MCP server without a sign-in, for the challenge of its 401: where its metadata is, what it wants.
    ///
    /// - Parameter server: The server, with the headers of its config.
    /// - Returns: The challenge, `nil` when the server did not answer with one.
    func challenge(of server: MCPHTTPServer) async -> MCPOAuthChallenge? {
        guard let url = URL(string: server.url) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in server.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        let initialize = RPCMessage.request(
            id: .number(1),
            method: "initialize",
            params: [
                "protocolVersion": .string(MCPProtocol.supportedVersions[0]),
                "capabilities": [:],
                "clientInfo": ["name": "Drakkar", "version": "0"],
            ]
        )
        request.httpBody = try? JSONEncoder().encode(initialize.json)
        guard let reply = try? await perform(request, limit: 0), reply.status == 401 else { return nil }
        return reply.challenge.flatMap(MCPOAuthChallenge.parse)
    }

    private func perform(_ request: URLRequest, limit: Int = answerLimit) async throws(MCPSignInError) -> Reply {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout.timeInterval
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let address = request.url?.absoluteString ?? ""
        let given = await proxy()
        configuration.reach(address, through: given)
        let proxy = given?.taking(address)
        let guarding = ConnectionSessionGuard()
        let session = URLSession(configuration: configuration, delegate: guarding, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let host = request.url?.host ?? ""
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw MCPSignInError.unreachable(host: host, reason: "it did not answer as an HTTP server.")
            }
            if let proxy, response.statusCode == 407 {
                throw MCPSignInError.notReachedThroughProxy(
                    host: host,
                    endpoint: proxy.endpoint,
                    reason: ConnectionFailure.proxyRefusedSignIn
                )
            }
            var body = Data()
            if limit > 0 {
                for try await byte in bytes {
                    body.append(byte)
                    guard body.count <= limit else {
                        throw MCPSignInError.unreachable(host: host, reason: "its answer is too long.")
                    }
                }
            }
            return Reply(
                status: response.statusCode,
                challenge: response.value(forHTTPHeaderField: "WWW-Authenticate"),
                body: body
            )
        } catch let error as MCPSignInError {
            throw error
        } catch {
            if let proxy, !Task.isCancelled, let reason = guarding.reason(of: error) {
                throw .notReachedThroughProxy(
                    host: host,
                    endpoint: proxy.endpoint,
                    reason: reason
                )
            }
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw .cancelled }
            throw .unreachable(host: host, reason: ErrorText.of(error))
        }
    }
}
