import DrakkarModel
import Foundation

/// Why a language server request or start failed.
package enum LSPError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    /// The registry has no server for the file.
    case noServer(String)
    /// The server binary is missing; the message names the install command.
    case notInstalled(String)
    case launchFailed(String)
    /// The server exited or closed its output; the reason includes the end of its stderr.
    case serverExited(String)
    case timedOut(method: String)
    /// The server answered with a JSON-RPC error.
    case response(method: String, error: RPCResponseError)
    /// The server's output broke framing and the connection was dropped.
    case protocolViolation(String)
    case notRunning

    package var description: String {
        switch self {
        case .noServer(let message), .notInstalled(let message): message
        case .launchFailed(let message): "language server failed to start: \(message)"
        case .serverExited(let reason): reason
        case .timedOut(let method): "\(method) timed out"
        case .response(let method, let error): "\(method): \(error.message)"
        case .protocolViolation(let message): "language server sent garbage: \(message)"
        case .notRunning: "language server is not running"
        }
    }
}
