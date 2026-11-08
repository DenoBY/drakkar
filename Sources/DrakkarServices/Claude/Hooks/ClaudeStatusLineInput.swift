import DrakkarModel
import Foundation

/// Reads what Claude Code passes to a `statusLine` command on stdin.
///
/// Field names are the ones the user's own status line script reads
/// (https://code.claude.com/docs/en/statusline). A missing or mistyped field is left out and never fails
/// the rest.
package enum ClaudeStatusLineInput {
    /// Claude Code's window when the input does not name one.
    static let defaultWindowSize = 200_000

    /// Decodes the JSON a `statusLine` command reads on stdin.
    ///
    /// - Parameter data: The status line input.
    /// - Returns: The usage it reports.
    /// - Throws: `ClaudeHookEventError.invalidJSON` when the data is not a JSON object.
    package static func usage(json data: Data) throws(ClaudeHookEventError) -> AgentUsage {
        guard let object = try? JSONSerialization.jsonObject(with: data), let root = object as? [String: Any] else {
            throw .invalidJSON
        }
        let fields = Fields(root)
        return AgentUsage(
            sessionID: fields.string("session_id"),
            model: fields.object("model").string("display_name"),
            outputStyle: fields.object("output_style").string("name"),
            effort: fields.object("effort").string("level"),
            context: context(fields.object("context_window")),
            fiveHour: limit(fields.object("rate_limits").object("five_hour")),
            week: limit(fields.object("rate_limits").object("seven_day")),
            costUSD: fields.object("cost").number("total_cost_usd")
        )
    }

    /// The context from `context_window`; `nil` before the first request, when nothing is in use.
    private static func context(_ window: Fields) -> AgentUsage.Context? {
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
        return AgentUsage.Context(usedTokens: used, windowSize: size, percent: Self.percent(percent))
    }

    private static func limit(_ fields: Fields) -> AgentUsage.Limit? {
        guard let used = fields.number("used_percentage") else { return nil }
        return AgentUsage.Limit(percent: percent(used), resetsAt: fields.date("resets_at"))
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
