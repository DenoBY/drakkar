import DrakkarModel
import Foundation

/// Where the agents send hook events, and the token that proves a request came from Drakkar.
package struct HookEndpoint: Sendable, Hashable {
    /// `http://127.0.0.1:<port>/hook` of the running `HookServer`.
    package var url: URL
    package var token: String

    package init(url: URL, token: String) {
        self.url = url
        self.token = token
    }

    /// The address the agents' files name: the hooks, the MCP server and the token.
    package var address: HookAddress {
        HookAddress(hookURL: url.absoluteString, mcpURL: mcpURL.absoluteString, token: token)
    }

    /// `http://127.0.0.1:<port>/mcp`, Drakkar's MCP server on the same listener.
    package var mcpURL: URL {
        url.deletingLastPathComponent().appending(path: "mcp")
    }

    /// Returns where the hooks of a flow line post.
    ///
    /// - Parameters:
    ///   - line: The line's id.
    ///   - check: The fingerprint of the line as the hook was written (`FlowLine.checkFingerprint`).
    ///   - limit: The line's time limit; the server waits that long plus a margin for the check.
    /// - Returns: `http://127.0.0.1:<port>/flow?line=<id>&check=<fingerprint>&limit=<seconds>`.
    package func flowURL(line: String, check: String, limit: Duration) -> URL {
        url.deletingLastPathComponent().appending(path: "flow").appending(queryItems: [
            URLQueryItem(name: "line", value: line),
            URLQueryItem(name: "check", value: check),
            URLQueryItem(name: "limit", value: String(limit.components.seconds)),
        ])
    }
}
