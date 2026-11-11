#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What the `api_error` codes of `claude` mean for the person, for the codes worth more than the error's text.
package enum ClaudeFailureExplanation {
    /// The code of a request that the network in front of the API refused for where it came from.
    package static let networkEdgeBlocked = "network_edge_blocked"
    /// The code of a request refused by the account's usage limit or spend cap.
    package static let usageLimitReached = "usage_limit_reached"
    /// The code of a request for a model that runs on usage credits the account doesn't have.
    package static let modelRequiresUsageCredits = "model_requires_usage_credits"

    /// Returns the explanation of `code`, `nil` for one shown by the error's own text.
    package static func of(_ code: String) -> RunFailureExplanation? {
        switch code {
        case networkEdgeBlocked:
            RunFailureExplanation(
                title: "Network blocked before Anthropic’s API (HTTP 403)",
                reason: "The request was stopped before it reached Anthropic’s API: the network it came from isn’t "
                    + "allowed — usually an unsupported region, a VPN, a proxy or a hosting network. Signing in again "
                    + "won’t change this.",
                whatToDo: "Check your VPN or network and run again.",
                link: URL(string: "https://anthropic.com/supported-countries").map {
                    RunFailureExplanation.Link(title: "Supported regions", url: $0)
                }
            )
        case usageLimitReached:
            RunFailureExplanation(
                title: "Usage limit reached",
                reason: "Your account’s usage limit refused the request: a limit of your plan, for the session, the "
                    + "week or the model, or a spend cap on usage credits.",
                whatToDo: "Run again once the limit resets, or raise it in your plan."
            )
        case modelRequiresUsageCredits:
            RunFailureExplanation(
                title: "The model needs usage credits",
                reason: "For your account this model runs on usage credits, and they are off or the included "
                    + "allowance is used up.",
                whatToDo: "Turn usage credits on, or pick another model in the automation’s General, and run again."
            )
        default:
            nil
        }
    }
}
