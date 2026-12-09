import DrakkarCore
import DrakkarModel
import Foundation

/// Where a channel gets the `Authorization` of each request: this Mac's sign-in to the connection's server.
struct MCPSignInSource: Sendable {
    let signIns: ConnectionSignIns
    let connection: String
}

/// MCP over Streamable HTTP: a POST per message, answered with JSON or an event stream.
///
/// A server whose config sends no `Authorization` of its own gets the sign-in's, read for each request rather than
/// once: the tokens are renewed while the conversation goes on. A server a network in between could read gets none.
actor MCPHTTPChannel: MCPChannel {
    /// The most bytes one answer may bring.
    private static let answerLimit = 16 * 1024 * 1024

    private let url: URL
    private let headers: [String: String]
    private let signIn: MCPSignInSource?
    private let session: URLSession
    /// `Mcp-Session-Id` from the answer to `initialize`, sent back on every later message.
    private var sessionID: String?
    /// The version the server chose, sent on every later message as HTTP servers expect.
    private var protocolVersion: String?
    /// The tokens sent, which the words of a failure must not show.
    private var sentTokens: [String] = []

    /// Prepares the conversation; nothing is sent yet.
    ///
    /// - Parameters:
    ///   - server: The server, values in.
    ///   - timeout: How long a request may take.
    ///   - signIn: The sign-in to send when the config sends no `Authorization` of its own.
    /// - Throws: `MCPClientError.failed` when the address does not parse.
    init(server: MCPHTTPServer, timeout: Duration, signIn: MCPSignInSource? = nil) throws(MCPClientError) {
        guard let url = URL(string: server.url), let scheme = url.scheme?.lowercased(),
            ["http", "https"].contains(scheme)
        else {
            throw .failed("This address can't be used. Check the \"url\" in the config.")
        }
        self.url = url
        headers = server.headers
        let ownsAuthorization = server.headers.keys.contains { $0.lowercased() == "authorization" }
        self.signIn = ownsAuthorization || !MCPOAuthAddress.isSecure(server.url) ? nil : signIn
        let configuration = URLSessionConfiguration.ephemeral
        // Later than the client's own deadline, which comes first and says what happened.
        configuration.timeoutIntervalForRequest = timeout.timeInterval + 5
        // Nothing of a login may stay behind on this Mac.
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
    }

    func request(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue {
        do throws(MCPClientError) {
            return try await exchange(id: id, method: method, params: params)
        } catch {
            throw error.hiding(sentTokens)
        }
    }

    func notify(method: String) async throws(MCPClientError) {
        do throws(MCPClientError) {
            // Only a sign-in matters here, which `post` checks: a server fussy about notifications shows itself on
            // the next request, if at all.
            let (bytes, _) = try await post(.notification(method: method, params: nil))
            bytes.task.cancel()
        } catch {
            throw error.hiding(sentTokens)
        }
    }

    private func exchange(id: Int, method: String, params: JSONValue?) async throws(MCPClientError) -> JSONValue {
        let wanted = RPCRequestID.number(id)
        let (bytes, response) = try await post(.request(id: wanted, method: method, params: params))
        try check(response)
        if method == "initialize" { sessionID = response.value(forHTTPHeaderField: "Mcp-Session-Id") }
        let isStream = response.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("event-stream") == true
        let answer = try await isStream ? answerInStream(bytes, wanted: wanted) : answerInBody(bytes, wanted: wanted)
        switch answer {
        case .success(let value):
            if method == "initialize" { protocolVersion = value["protocolVersion"]?.stringValue }
            return value
        case .failure(let error):
            throw .refused(method, error)
        }
    }

    func close() {
        session.invalidateAndCancel()
    }

    /// Sends `message` with the sign-in's token; a 401 to a token gets it renewed once and the message sent again.
    private func post(_ message: RPCMessage) async throws(MCPClientError) -> (URLSession.AsyncBytes, HTTPURLResponse) {
        let token = try await authorization { signIns, connection, address throws(KeychainError) in
            try await signIns.authorization(for: connection, serverURL: address)
        }
        var (bytes, response) = try await send(message, authorization: token)
        if response.statusCode == 401, let token {
            bytes.task.cancel()
            let renewed = try await authorization { signIns, connection, address throws(KeychainError) in
                try await signIns.authorization(for: connection, serverURL: address, rejected: token)
            }
            if let renewed { (bytes, response) = try await send(message, authorization: renewed) }
        }
        guard response.statusCode == 401 else { return (bytes, response) }
        bytes.task.cancel()
        throw .needsSignIn(response.value(forHTTPHeaderField: "WWW-Authenticate").flatMap(MCPOAuthChallenge.parse))
    }

    private func authorization(
        _ read: (ConnectionSignIns, String, String) async throws(KeychainError) -> String?
    ) async throws(MCPClientError) -> String? {
        guard let signIn else { return nil }
        do throws(KeychainError) {
            return try await read(signIn.signIns, signIn.connection, url.absoluteString)
        } catch {
            throw .failed("Keychain did not give the sign-in: \(error.description)")
        }
    }

    private func send(
        _ message: RPCMessage,
        authorization: String?
    ) async throws(MCPClientError) -> (URLSession.AsyncBytes, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let authorization {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            let token = String(authorization.dropFirst("Bearer ".count))
            if !sentTokens.contains(token) { sentTokens.append(token) }
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionID { request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id") }
        if let protocolVersion { request.setValue(protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version") }
        do {
            request.httpBody = try JSONEncoder().encode(message.json)
            let (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else {
                throw MCPClientError.notMCP("This address did not answer as an HTTP server.")
            }
            return (bytes, response)
        } catch let error as MCPClientError {
            throw error
        } catch {
            throw .failed("Couldn't reach the server: \(error.localizedDescription)")
        }
    }

    private func check(_ response: HTTPURLResponse) throws(MCPClientError) {
        switch response.statusCode {
        case 200...299:
            return
        case 300...399:
            throw .failed("The server redirects somewhere else (\(response.statusCode)). Use the final address.")
        case 404, 405, 406, 415:
            throw .notMCP("The server answered with HTTP \(response.statusCode).")
        default:
            throw .failed("The server answered with HTTP \(response.statusCode).")
        }
    }

    private func answerInBody(
        _ bytes: URLSession.AsyncBytes,
        wanted: RPCRequestID
    ) async throws(MCPClientError) -> Result<JSONValue, RPCResponseError> {
        var body = Data()
        do {
            for try await byte in bytes {
                body.append(byte)
                guard body.count <= Self.answerLimit else { throw MCPClientError.failed("The answer is too long.") }
            }
        } catch let error as MCPClientError {
            throw error
        } catch {
            throw .failed("The server's answer broke off: \(error.localizedDescription)")
        }
        guard let answer = Self.answer(in: body, wanted: wanted) else {
            throw .notMCP("The server's answer can't be read.")
        }
        return answer
    }

    /// Reads events until the wanted answer.
    ///
    /// Each `data:` line is taken as a whole message, as these servers send them.
    private func answerInStream(
        _ bytes: URLSession.AsyncBytes,
        wanted: RPCRequestID
    ) async throws(MCPClientError) -> Result<JSONValue, RPCResponseError> {
        let dataField = Data("data:".utf8)
        var line = Data()
        var seen = 0
        do {
            // By bytes, not `lines`: that also breaks at U+2028, which JSON may hold inside a string.
            for try await byte in bytes {
                seen += 1
                guard seen <= Self.answerLimit else { throw MCPClientError.failed("The answer is too long.") }
                guard byte == 0x0A else {
                    line.append(byte)
                    continue
                }
                if line.starts(with: dataField),
                    let answer = Self.answer(in: line.dropFirst(dataField.count), wanted: wanted)
                {
                    // The stream may stay open after the answer.
                    bytes.task.cancel()
                    return answer
                }
                line.removeAll()
            }
        } catch let error as MCPClientError {
            throw error
        } catch {
            throw .failed("The server's answer broke off: \(error.localizedDescription)")
        }
        throw .notMCP("The server closed the stream without answering.")
    }

    private static func answer(in text: Data, wanted: RPCRequestID) -> Result<JSONValue, RPCResponseError>? {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: text),
            case .response(wanted, let result)? = try? RPCMessage(json: json)
        else { return nil }
        return result
    }
}

/// Stops a redirect from carrying a connection's secret headers to another address.
final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
