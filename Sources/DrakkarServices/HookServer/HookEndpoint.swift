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
        url.deletingLastPathComponent().appending(path: HookRoute.mcp.rawValue)
    }
}
