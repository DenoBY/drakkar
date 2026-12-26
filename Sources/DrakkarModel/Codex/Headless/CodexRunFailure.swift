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

    /// `nil` for a failure Codex's own words tell best, such as a usage limit or what a provider of the user's own says.
    package init?(_ words: String, hasOwnProvider: Bool = false) {
        let known: [(String, Self)] = [
            ("Not logged in", .notSignedIn), ("401 Unauthorized", .notSignedIn),
            ("sign in again", .notSignedIn), ("routing discovery unauthorized", .notSignedIn),
            ("Country, region, or territory not supported", .regionBlocked), ("403 Forbidden", .regionBlocked),
            ("waiting for network", .offline), ("routing discovery timed out", .offline),
            ("no rollout found", .sessionGone),
        ]
        guard let found = known.first(where: { words.contains($0.0) }), !hasOwnProvider || found.1 == .sessionGone
        else { return nil }
        self = found.1
    }

    /// With a ChatGPT account Codex first asks OpenAI where to send its requests, and tells of a refusal there only that
    /// it failed: the status is in what it prints besides.
    package init?(_ words: String, printing errorOutput: String, hasOwnProvider: Bool) {
        if let known = Self(words, hasOwnProvider: hasOwnProvider) {
            self = known
        } else if words.contains("workspace routing discovery failed"),
            errorOutput.contains("unexpected status 403 Forbidden")
        {
            self = .regionBlocked
        } else {
            return nil
        }
    }

    package var reason: String {
        switch self {
        case .notSignedIn:
            "Codex is not signed in. Run codex login in a terminal, for a server sign in from Settings › Machines, and "
                + "try again."
        case .regionBlocked:
            "OpenAI refused the request for where it came from (HTTP 403). Check your VPN, or the proxy in "
                + "Settings › Proxy, and try again."
        case .offline: "Codex can’t reach OpenAI. Check your network, or the proxy in Settings › Proxy, and try again."
        case .sessionGone: "Codex no longer has the session of this conversation. Start a new one."
        }
    }

    package var explanation: RunFailureExplanation {
        switch self {
        case .notSignedIn:
            RunFailureExplanation(
                title: "Codex is not signed in",
                reason: "OpenAI takes no requests from this Codex until you sign in.",
                whatToDo: "Run codex login in a terminal, for a server sign in from Settings › Machines, then run the "
                    + "automation again."
            )
        case .regionBlocked:
            RunFailureExplanation(
                title: "OpenAI refused the request (HTTP 403)",
                reason:
                    "The network the request came from isn’t allowed — usually an unsupported region, a VPN, a proxy "
                    + "or a hosting network. Signing in again won’t change this.",
                whatToDo: "Check your VPN, or the proxy in Settings › Proxy, and run again."
            )
        case .offline:
            RunFailureExplanation(
                title: "Codex can’t reach OpenAI",
                reason: "Codex kept waiting for the network, so the run was stopped.",
                whatToDo: "Check your network, or the proxy in Settings › Proxy, and run again."
            )
        case .sessionGone:
            RunFailureExplanation(
                title: "This conversation is gone",
                reason: "Codex no longer has the session of this conversation, so it can’t go on.",
                whatToDo: "Run the automation again to start a new one."
            )
        }
    }

    /// Codex passes some answers of the server on as they came, in JSON.
    static func words(of message: String) -> String {
        guard let object = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8)) else { return message }
        return object["error"]?["message"]?.stringValue ?? object["message"]?.stringValue ?? message
    }
}
