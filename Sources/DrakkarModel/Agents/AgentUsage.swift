#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent reports of its session for the window's status bar: model, effort, context and limits.
///
/// Every field may be missing, such as the limits before the first reply of a session or on an API key
/// without a subscription.
package struct AgentUsage: Sendable, Hashable, Codable {
    /// How much of the context window the conversation takes.
    package struct Context: Sendable, Hashable, Codable {
        /// Input tokens of the last request: fresh, read from cache and written to cache.
        package var usedTokens: Int
        package var windowSize: Int
        /// Share of the window in use, 0–100.
        package var percent: Int

        package init(usedTokens: Int, windowSize: Int, percent: Int) {
            self.usedTokens = usedTokens
            self.windowSize = windowSize
            self.percent = percent
        }

        /// The colour the share calls for.
        package var level: ContextLevel {
            ContextLevel(percent: percent)
        }
    }

    /// A subscription limit: how much of the window is used and when it starts over.
    package struct Limit: Sendable, Hashable, Codable {
        /// Share used, 0–100.
        package var percent: Int
        package var resetsAt: Date?

        package init(percent: Int, resetsAt: Date? = nil) {
            self.percent = percent
            self.resetsAt = resetsAt
        }
    }

    package var sessionID: String?
    /// The model's name, such as `Opus 5.5`.
    package var model: String?
    /// The output style; `default` is not shown.
    package var outputStyle: String?
    /// The reasoning effort, such as `high`.
    package var effort: String?
    package var context: Context?
    /// The five-hour subscription limit.
    package var fiveHour: Limit?
    /// The weekly subscription limit.
    package var week: Limit?
    /// What the session has cost so far, in US dollars.
    package var costUSD: Double?

    package init(
        sessionID: String? = nil,
        model: String? = nil,
        outputStyle: String? = nil,
        effort: String? = nil,
        context: Context? = nil,
        fiveHour: Limit? = nil,
        week: Limit? = nil,
        costUSD: Double? = nil
    ) {
        self.sessionID = sessionID
        self.model = model
        self.outputStyle = outputStyle
        self.effort = effort
        self.context = context
        self.fiveHour = fiveHour
        self.week = week
        self.costUSD = costUSD
    }

    /// True when the update tells of a subscription limit at all.
    package var hasLimits: Bool {
        fiveHour != nil || week != nil
    }

    /// When the subscription limit the agent ran into starts over: the five-hour or weekly one that is used up,
    /// the later of them when both are.
    ///
    /// A limit of its own on a model leaves both under 100%: the time of either would not be its.
    ///
    /// - Parameter now: The moment the agent ran into the limit.
    /// - Returns: `nil` when neither limit is used up, or the one that is starts over by `now`.
    package func limitReset(now: Date) -> Date? {
        let usedUp = [fiveHour, week].compactMap(\.self).filter { $0.percent >= 100 }
        guard let reset = usedUp.compactMap(\.resetsAt).max(), reset > now else { return nil }
        return reset
    }
}

/// How full a context window looks: the status bar and the sidebar meter share the thresholds.
package enum ContextLevel: Sendable, Hashable {
    /// Under 50%.
    case normal
    /// From 50%: yellow.
    case warning
    /// From 75%: red, time for `/compact` or a new conversation.
    case critical

    package init(percent: Int) {
        if percent >= 75 {
            self = .critical
        } else if percent >= 50 {
            self = .warning
        } else {
            self = .normal
        }
    }
}
