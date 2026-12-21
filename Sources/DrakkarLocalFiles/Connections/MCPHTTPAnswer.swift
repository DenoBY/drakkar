import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an MCP server over HTTP answered one message with, read as a machine's transport brings it: the head, then the
/// body, JSON or an event stream, until the answer the message waits for is there.
package struct MCPHTTPAnswer: Sendable {
    /// The most bytes one answer may bring.
    package static let limit = 16 * 1024 * 1024
    private static let dataField = Data("data:".utf8)
    private static let newline = UInt8(ascii: "\n")

    /// `nil` until the head came.
    package private(set) var status: Int?
    /// The headers by lowercased name.
    private var headers: [String: String] = [:]
    /// The request it answers; `nil` for a notification, whose answer is not read.
    private let wanted: RPCRequestID?
    private var body = Data()
    /// Where in ``body`` the line being read begins.
    private var lineStart = 0
    private var result: Result<JSONValue, RPCResponseError>?

    init(to wanted: RPCRequestID?) {
        self.wanted = wanted
    }

    package mutating func take(status: Int, headers: [String: String]) {
        self.status = status
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }) { first, _ in first }
    }

    /// Whether the body holds an answer: not one to a notification or of a status that refuses the message.
    package var hasBodyToRead: Bool {
        wanted != nil && status.map { (200...299).contains($0) } ?? true
    }

    /// Takes the body's next byte.
    ///
    /// - Returns: Whether the transport may stop: the answer is there, though its stream may stay open.
    package mutating func take(_ byte: UInt8) throws(MCPClientError) -> Bool {
        guard hasBodyToRead else { return true }
        guard body.count < Self.limit else { throw .failed("The answer is too long.") }
        // By bytes, not by lines of text: those also break at U+2028, which JSON may hold inside a string.
        body.append(byte)
        guard byte == Self.newline else { return false }
        return endLine()
    }

    func header(_ name: String) -> String? {
        headers[name.lowercased()]
    }

    /// The answer, once the transport is done.
    mutating func ended() throws(MCPClientError) -> Result<JSONValue, RPCResponseError> {
        try checkStatus()
        _ = endLine()
        if let result { return result }
        if let answer = message(in: body[...]) { return answer }
        let isStream = header("Content-Type")?.lowercased().contains("event-stream") == true
        throw .notMCP(
            isStream ? "The server closed the stream without answering." : "The server's answer can't be read."
        )
    }

    /// Reads the line that ended; each `data:` line of a stream is taken as a whole message, as these servers send
    /// them.
    ///
    /// - Returns: Whether it is the answer.
    private mutating func endLine() -> Bool {
        let line = body[(body.startIndex + lineStart)...]
        lineStart = body.count
        guard line.starts(with: Self.dataField), let answer = message(in: line.dropFirst(Self.dataField.count)) else {
            return false
        }
        result = answer
        return true
    }

    private func message(in text: Data.SubSequence) -> Result<JSONValue, RPCResponseError>? {
        guard let wanted, let json = try? JSONDecoder().decode(JSONValue.self, from: Data(text)),
            case .response(wanted, let result)? = try? RPCMessage(json: json)
        else { return nil }
        return result
    }

    private func checkStatus() throws(MCPClientError) {
        guard let status else { throw .notMCP("This address did not answer as an HTTP server.") }
        switch status {
        case 200...299:
            return
        case 300...399:
            throw .failed("The server redirects somewhere else (\(status)). Use the final address.")
        case 404, 405, 406, 415:
            throw .notMCP("The server answered with HTTP \(status).")
        default:
            throw .failed("The server answered with HTTP \(status).")
        }
    }
}
