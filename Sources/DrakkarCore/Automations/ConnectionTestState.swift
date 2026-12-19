import DrakkarModel
import Foundation

/// Where the user's test of a connection stands, while its card or Add connection shows it.
package enum ConnectionTestState: Sendable, Hashable {
    case running
    case passed(ConnectionTestPass)
    case failed(ConnectionFailure)
}

/// What a test that went through found.
package enum ConnectionTestPass: Sendable, Hashable {
    /// An SSH host let the key in, in this many seconds.
    case connected(seconds: Double)
    /// MCP servers started and listed this many tools.
    case started(tools: Int)
    /// An HTTP MCP server in Add connection asked for a sign-in, which comes once it is added.
    case needsSignIn

    /// The line beside the link: `Connected · 0.4 s`, `Started · 14 tools`.
    package var words: String {
        switch self {
        case .connected(let seconds): "Connected · \(Self.seconds(seconds)) s"
        case .started(let tools): "Started · \(plural(tools, "tool"))"
        case .needsSignIn: "Needs sign-in — sign in after adding"
        }
    }

    /// `0.4`: seconds to a tenth.
    package static func seconds(_ seconds: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), max(seconds, 0.1))
    }
}

/// How talking to a connection's MCP server went.
package enum MCPServerStatus: Sendable, Hashable {
    case connecting
    /// `initialize` and `tools/list` worked.
    case connected(tools: [MCPTool])
    /// The reason, in words for the user, with secret values hidden.
    case failed(reason: String)
    /// An HTTP server answered 401: it wants a login or a key.
    case needsSignIn
}
