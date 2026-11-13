#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a known kind of failed run means for the person: a title, the cause, and what to do about it.
///
/// The agent's adapter explains the codes its agent gives; Drakkar explains its own, ``RunFailureCode``.
package struct RunFailureExplanation: Sendable, Hashable {
    /// A page that tells more, at the end of ``whatToDo``.
    package struct Link: Sendable, Hashable {
        package var title: String
        package var url: URL

        package init(title: String, url: URL) {
            self.title = title
            self.url = url
        }
    }

    /// The failure in a few words, in place of the item's own title.
    package var title: String
    /// What happened and why, in place of the agent's text of the error.
    package var reason: String
    /// What the person can do about it, `nil` when nothing helps but waiting for the next run.
    package var whatToDo: String?
    package var link: Link?

    package init(title: String, reason: String, whatToDo: String? = nil, link: Link? = nil) {
        self.title = title
        self.reason = reason
        self.whatToDo = whatToDo
        self.link = link
    }

    /// Returns the explanation of one of Drakkar's own codes, `nil` for a code it doesn't give.
    ///
    /// - Parameter code: The code, such as ``RunFailureCode/timeout``.
    /// - Returns: The explanation.
    package static func ofDrakkar(_ code: String) -> RunFailureExplanation? {
        switch code {
        case RunFailureCode.timeout:
            RunFailureExplanation(
                title: "Stopped: no result after 1 hour",
                reason: "The time limit stopped the run. The next one runs on schedule."
            )
        default:
            nil
        }
    }
}

/// The codes of failures Drakkar itself gives a run, beside the codes of the agents.
package enum RunFailureCode {
    /// The run reached its time limit and was stopped.
    package static let timeout = "timeout"
}
