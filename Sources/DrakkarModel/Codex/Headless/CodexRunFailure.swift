#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum CodexRunFailure: String, Sendable, CaseIterable {
    case notSignedIn = "not_signed_in"
    case regionBlocked = "region_blocked"
    case offline
    case sessionGone = "session_gone"

    /// `nil` for a failure Codex's own words tell best, such as a usage limit.
    package init?(_ words: String) {
        let known: [(String, Self)] = [
            ("Not logged in", .notSignedIn), ("401 Unauthorized", .notSignedIn),
            ("Country, region, or territory not supported", .regionBlocked), ("403 Forbidden", .regionBlocked),
            ("waiting for network", .offline), ("no rollout found", .sessionGone),
        ]
        guard let found = known.first(where: { words.contains($0.0) }) else { return nil }
        self = found.1
    }

    package var reason: String {
        switch self {
        case .notSignedIn: "Codex is not signed in. Run codex login in a terminal and try again."
        case .regionBlocked:
            "OpenAI refused the request for where it came from (HTTP 403). Check your VPN, or the proxy in "
                + "Settings › Proxy, and try again."
        case .offline: "Codex can’t reach OpenAI. Check your network, or the proxy in Settings › Proxy, and try again."
        case .sessionGone: "Codex no longer has the session of this conversation. Start a new one."
        }
    }

    /// Codex passes some answers of the server on as they came, in JSON.
    static func words(of message: String) -> String {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8)) else { return message }
        return object["error"]?["message"]?.stringValue ?? object["message"]?.stringValue ?? message
    }
}
