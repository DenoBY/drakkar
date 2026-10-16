import Foundation

/// What Claude Code passes to a `statusLine` command on stdin: model, effort, context and limits.
///
/// Field names are the ones the user's own status line script reads
/// (https://code.claude.com/docs/en/statusline). Every field may be missing, such as the limits before
/// the first reply of a session or on an API key without a subscription; a missing or mistyped field is
/// left out and never fails the rest.
package struct ClaudeStatusLine: Sendable, Hashable {
    /// How much of the context window the conversation takes.
    package struct Context: Sendable, Hashable {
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
    package struct Limit: Sendable, Hashable {
        /// Share used, 0–100.
        package var percent: Int
        package var resetsAt: Date?

        package init(percent: Int, resetsAt: Date? = nil) {
            self.percent = percent
            self.resetsAt = resetsAt
        }
    }

    package var sessionID: String?
    /// `model.display_name`, such as `Opus 5.5`.
    package var model: String?
    /// `output_style.name`; `default` is not shown.
    package var outputStyle: String?
    /// `effort.level`, such as `high`.
    package var effort: String?
    package var context: Context?
    /// `rate_limits.five_hour`.
    package var fiveHour: Limit?
    /// `rate_limits.seven_day`.
    package var week: Limit?
    /// `cost.total_cost_usd` of the session.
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

    /// Claude Code's window when the input does not name one.
    static let defaultWindowSize = 200_000

    /// Decodes the JSON a `statusLine` command reads on stdin.
    ///
    /// - Throws: `HookEventError.invalidJSON` when the data is not a JSON object.
    package init(json data: Data) throws(HookEventError) {
        guard let object = try? JSONSerialization.jsonObject(with: data), let root = object as? [String: Any] else {
            throw .invalidJSON
        }
        let fields = Fields(root)
        self.init(
            sessionID: fields.string("session_id"),
            model: fields.object("model").string("display_name"),
            outputStyle: fields.object("output_style").string("name"),
            effort: fields.object("effort").string("level"),
            context: Self.context(fields.object("context_window")),
            fiveHour: Self.limit(fields.object("rate_limits").object("five_hour")),
            week: Self.limit(fields.object("rate_limits").object("seven_day")),
            costUSD: fields.object("cost").number("total_cost_usd")
        )
    }

    /// The context from `context_window`; `nil` before the first request, when nothing is in use.
    private static func context(_ window: Fields) -> Context? {
        let size =
            window.number("context_window_size").map { Int($0) }.flatMap { $0 > 0 ? $0 : nil }
            ?? defaultWindowSize
        let usage = window.object("current_usage")
        let parts = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"]
        let tokens = parts.compactMap { usage.number($0) }.reduce(0) { $0 + Int($1) }
        let given = window.number("used_percentage")
        guard tokens > 0 || (given ?? 0) > 0 else { return nil }
        let percent = given ?? Double(tokens) * 100 / Double(size)
        let used = tokens > 0 ? tokens : Int((percent * Double(size) / 100).rounded())
        return Context(usedTokens: used, windowSize: size, percent: Self.percent(percent))
    }

    private static func limit(_ fields: Fields) -> Limit? {
        guard let used = fields.number("used_percentage") else { return nil }
        return Limit(percent: percent(used), resetsAt: fields.date("resets_at"))
    }

    private static func percent(_ value: Double) -> Int {
        Int(min(max(value, 0), 100).rounded())
    }

    /// Lenient reads from a JSON object: a missing key or another type reads as absent.
    private struct Fields {
        let values: [String: Any]

        init(_ values: [String: Any]) {
            self.values = values
        }

        func object(_ key: String) -> Fields {
            Fields(values[key] as? [String: Any] ?? [:])
        }

        func string(_ key: String) -> String? {
            guard let text = values[key] as? String, !text.isEmpty else { return nil }
            return text
        }

        /// A number, or a string holding one.
        func number(_ key: String) -> Double? {
            switch values[key] {
            case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
                return number.doubleValue.isFinite ? number.doubleValue : nil
            case let text as String:
                return Double(text).flatMap { $0.isFinite ? $0 : nil }
            default:
                return nil
            }
        }

        /// Unix seconds (milliseconds when too large for seconds) or an ISO 8601 date.
        func date(_ key: String) -> Date? {
            if values[key] is NSNumber, let seconds = number(key) {
                return Date(timeIntervalSince1970: seconds > 1e11 ? seconds / 1000 : seconds)
            }
            guard let text = string(key) else { return nil }
            if let seconds = Double(text) {
                return Date(timeIntervalSince1970: seconds > 1e11 ? seconds / 1000 : seconds)
            }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: text)
        }
    }
}

/// How full a context window looks: the status line and the sidebar meter share the thresholds.
package enum ContextLevel: Sendable, Hashable {
    /// Under 50%.
    case normal
    /// From 50%: yellow.
    case warning
    /// From 75%: coral, time for `/compact` or a new conversation.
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
