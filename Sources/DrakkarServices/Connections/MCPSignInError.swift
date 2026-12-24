import DrakkarModel
import Foundation

/// Why signing in to an MCP server did not go through, in words for the box under the machine's row.
package enum MCPSignInError: Error, Sendable, Hashable {
    /// The user stopped it in Drakkar: nothing to show.
    case cancelled
    /// The user said no on the server's page.
    case cancelledInBrowser
    /// Nobody came back from the browser within the limit.
    case timedOut
    /// The browser did not open the page.
    case browserDidNotOpen
    /// The server does not say how to sign in to it.
    case noSignIn(host: String)
    /// The authorization server lets no client register itself, or refused this one.
    case registrationRefused(host: String, MCPOAuthRefusal?)
    /// The authorization server refused the sign-in itself, in OAuth's words.
    case refused(host: String, MCPOAuthRefusal)
    /// What the servers said of themselves does not make a sign-in Drakkar can do.
    case unusable(host: String, MCPOAuthError)
    /// A server did not answer.
    case unreachable(host: String, reason: String)
    case notReachedThroughProxy(host: String, endpoint: String, reason: String)
    /// The listener the browser comes back to did not start.
    case noListener(reason: String)
    case keychain(KeychainError)

    /// What happened, as a sentence.
    package var why: String {
        switch self {
        case .cancelled: "The sign-in was cancelled."
        case .cancelledInBrowser: "The browser sign-in was cancelled."
        case .timedOut: "The browser sign-in timed out."
        case .browserDidNotOpen: "The browser didn't open."
        case .noSignIn(let host): "\(host) doesn't say how to sign in."
        case .registrationRefused(let host, _): "\(host) refused to register Drakkar."
        case .refused(let host, let refusal): "\(host) refused the sign-in: \(refusal.detail ?? refusal.code)."
        case .unusable(_, .insecureAddress(let address)): "The sign-in goes to \(address), which isn't https."
        case .unusable(_, .otherResource(let resource)): "The server's sign-in is for another address, \(resource)."
        case .unusable(let host, _): "\(host) doesn't offer a sign-in Drakkar can use."
        case .unreachable(let host, let reason): "Couldn't reach \(host): \(reason)"
        case .notReachedThroughProxy(let host, let endpoint, let reason):
            "Couldn't reach \(host) through the proxy \(endpoint): \(reason)"
        case .noListener(let reason): "Drakkar couldn't wait for the browser: \(reason)"
        case .keychain: "Keychain didn't keep the sign-in."
        }
    }

    /// What to do about it.
    package var fix: String {
        let key = "put it in the config as ${NAME}."
        switch self {
        case .cancelled, .cancelledInBrowser, .timedOut: return "Nothing changed. Sign in again when you are ready."
        case .browserDidNotOpen, .noListener, .refused: return "Sign in again."
        case .registrationRefused: return "Its admin may allow only approved apps. If not, use a key: \(key)"
        case .unusable(_, .otherResource): return "Check \"url\" in the config: it must be the server's own address."
        case .noSignIn, .unusable: return "Use a key: \(key)"
        case .unreachable: return "Check the network, then sign in again."
        case .notReachedThroughProxy: return ConnectionFailure.proxyFix
        case .keychain(let error): return ErrorText.of(error)
        }
    }
}

extension MCPSignInError {
    /// The host of `address`, as the words name a server.
    static func host(of address: String) -> String {
        URLComponents(string: address)?.host ?? address
    }
}
