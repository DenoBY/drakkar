import DrakkarLocalFiles
import DrakkarModel
import Foundation

struct MCPURLSessionTransport: MCPHTTPTransport {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        // Nothing of a login may stay behind on this Mac.
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        // Each message brings its own limit, which the default minute here must not cut.
        configuration.timeoutIntervalForRequest = configuration.timeoutIntervalForResource
        session = URLSession(configuration: configuration, delegate: RedirectRefusal(), delegateQueue: nil)
    }

    func post(_ message: MCPHTTPMessage, answer: inout MCPHTTPAnswer) async throws(MCPClientError) {
        guard let url = URL(string: message.address) else { throw .badAddress }
        var request = URLRequest(url: url, timeoutInterval: message.timeout.timeInterval)
        request.httpMethod = "POST"
        for (name, value) in message.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = message.body
        let bytes: URLSession.AsyncBytes
        do {
            let response: URLResponse
            (bytes, response) = try await session.bytes(for: request)
            guard let response = response as? HTTPURLResponse else { return bytes.task.cancel() }
            answer.take(status: response.statusCode, headers: Self.headers(of: response))
        } catch {
            throw .failed("Couldn't reach the server: \(ErrorText.of(error))")
        }
        // The stream may stay open after the answer.
        defer { bytes.task.cancel() }
        guard answer.hasBodyToRead else { return }
        do {
            for try await byte in bytes where try answer.take(byte) { return }
        } catch let error as MCPClientError {
            throw error
        } catch {
            throw .failed("The server's answer broke off: \(ErrorText.of(error))")
        }
    }

    func close() {
        session.invalidateAndCancel()
    }

    private static func headers(of response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for case (let name as String, let value as String) in response.allHeaderFields { headers[name] = value }
        return headers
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
