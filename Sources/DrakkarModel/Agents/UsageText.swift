#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A run of the agent's usage in the window's status bar, in one colour.
package struct UsagePiece: Sendable, Hashable {
    package var text: String
    /// The colour the share calls for; `.normal` is the bar's own text colour.
    package var level: ContextLevel

    package init(_ text: String, _ level: ContextLevel = .normal) {
        self.text = text
        self.level = level
    }
}

/// How far the usage in the status bar gives way to a narrow window.
///
/// Each step leaves out one more thing: effort (and the cost), the reset times, the window size, the output style,
/// the model. The shares never go.
package enum UsageFold: Int, Sendable, Hashable, Comparable, CaseIterable {
    /// Everything ticked.
    case none
    case effort
    case reset
    case window
    case style
    case model

    package static func < (lhs: UsageFold, rhs: UsageFold) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// The agent's usage as Drakkar words it: `Opus 5.5 (Concise) · high · 51% of 1M · 5h 12% → 18:00 ·
/// week 29% → Sat 04:00`, plus `$1.84` when the cost is ticked, and the times limits start over.
///
/// The context and the limits are yellow from 50% and red from 75%. A part the agent does not report is left out
/// with its separator.
package enum UsageText {
    /// The runs of the status bar's usage, separators included; empty when no part has anything to show.
    ///
    /// - Parameters:
    ///   - usage: What the agent reported.
    ///   - parts: The parts the user ticked.
    ///   - fold: How much gives way to the bar's width.
    ///   - now: The moment reset times are measured from.
    ///   - timeZone: The zone of the reset times.
    /// - Returns: The runs, ` · ` between the parts.
    package static func pieces(
        _ usage: AgentUsage,
        parts: StatusBarParts,
        fold: UsageFold = .none,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [UsagePiece] {
        var shown: [UsagePiece] = []
        for part in StatusBarPart.allCases where parts.contains(part) {
            shown += pieces(of: part, usage, fold: fold, now: now, timeZone: timeZone)
        }
        var line: [UsagePiece] = []
        for (index, piece) in shown.enumerated() {
            if index > 0 { line.append(UsagePiece(" · ")) }
            line.append(piece)
        }
        return line
    }

    /// The tooltip of the usage: `Opus 5.5 (Concise) · 514.8K of 1M tokens · effort high`, whatever is ticked or
    /// folded; `nil` when the agent reported none of it.
    package static func toolTip(_ usage: AgentUsage) -> String? {
        var parts: [String] = []
        if let model = model(of: usage, style: true) { parts.append(model) }
        if let context = usage.context, context.usedTokens > 0 {
            parts.append("\(tokens(context.usedTokens)) of \(window(context.windowSize)) tokens")
        }
        if let effort = usage.effort { parts.append("effort \(effort)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The runs of one part, one per item; empty when the agent reported nothing for it or the fold took it.
    private static func pieces(
        of part: StatusBarPart,
        _ usage: AgentUsage,
        fold: UsageFold,
        now: Date,
        timeZone: TimeZone
    ) -> [UsagePiece] {
        switch part {
        case .model:
            guard fold < .model else { return [] }
            return model(of: usage, style: fold < .style).map { [UsagePiece($0)] } ?? []
        case .effort:
            guard fold < .effort else { return [] }
            return usage.effort.map { [UsagePiece($0)] } ?? []
        case .context:
            guard let context = usage.context, context.usedTokens > 0 else { return [] }
            let text = fold < .window ? "\(context.percent)% of \(window(context.windowSize))" : "\(context.percent)%"
            return [UsagePiece(text, context.level)]
        case .limits:
            return [("5h", usage.fiveHour), ("week", usage.week)].compactMap { label, limit in
                limit.map { self.limit(label, $0, withReset: fold < .reset, now: now, timeZone: timeZone) }
            }
        case .cost:
            guard fold < .effort, let cost = usage.costUSD else { return [] }
            return [UsagePiece("$" + cost.twoPlaces)]
        }
    }

    /// `Opus 5.5 (Concise)`: the model and, with `style`, its output style with a capital; the default style is left
    /// out.
    private static func model(of usage: AgentUsage, style withStyle: Bool) -> String? {
        guard let model = usage.model else { return nil }
        guard withStyle, let style = usage.outputStyle, style.lowercased() != "default" else { return model }
        return "\(model) (\(style.prefix(1).uppercased() + style.dropFirst()))"
    }

    private static func limit(
        _ label: String,
        _ limit: AgentUsage.Limit,
        withReset: Bool,
        now: Date,
        timeZone: TimeZone
    ) -> UsagePiece {
        var text = "\(label) \(limit.percent)%"
        if withReset, let resetsAt = limit.resetsAt {
            text += " → " + resetTime(resetsAt, now: now, timeZone: timeZone)
        }
        return UsagePiece(text, ContextLevel(percent: limit.percent))
    }

    /// When a limit starts over, in 24-hour local time: `19:00` within a day, `Sat 04:00` within a
    /// week, `Oct 24` beyond that.
    package static func resetTime(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let ahead = date.timeIntervalSince(now)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.month, .day, .weekday, .hour, .minute], from: date)
        let time = "\((parts.hour ?? 0).twoDigits):\((parts.minute ?? 0).twoDigits)"
        switch ahead {
        case ..<(24 * 3600):
            return time
        case ...(7 * 24 * 3600):
            let weekdays = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
            return "\(weekdays[((parts.weekday ?? 1) - 1) % 7]) \(time)"
        default:
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            return "\(months[((parts.month ?? 1) - 1) % 12]) \(parts.day ?? 1)"
        }
    }

    /// When a limit starts over, in words: `resets at 19:00` within a day, `resets Sat 04:00` within a week,
    /// `resets Oct 24` beyond that.
    package static func resetPhrase(_ date: Date, now: Date, timeZone: TimeZone = .current) -> String {
        let time = resetTime(date, now: now, timeZone: timeZone)
        return date.timeIntervalSince(now) < 24 * 3600 ? "resets at \(time)" : "resets \(time)"
    }

    /// A token count: `950`, `65.8K`, `5.0K`, `581.2K`; tenths cut, not rounded.
    package static func tokens(_ count: Int) -> String {
        guard count >= 1000 else { return String(count) }
        let tenths = count / 100
        return "\(tenths / 10).\(tenths % 10)K"
    }

    /// A window size: `1M`, `200K`, whole units cut.
    package static func window(_ size: Int) -> String {
        size >= 1_000_000 ? "\(size / 1_000_000)M" : "\(size / 1000)K"
    }
}

extension AgentUsage {
    /// The Settings sample: Opus 5.5 (Concise), high, 514.8K of 1M, the 5-hour limit back at 18:00 and the week's
    /// three days from now at 04:00.
    package static func sample(calendar: Calendar = .current, now: Date = Date()) -> AgentUsage {
        let today = calendar.startOfDay(for: now)
        let sixPM = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: today)
        let weekReset = calendar.date(byAdding: .day, value: 3, to: today).flatMap {
            calendar.date(bySettingHour: 4, minute: 0, second: 0, of: $0)
        }
        return AgentUsage(
            model: "Opus 5.5",
            outputStyle: "Concise",
            effort: "high",
            context: Context(usedTokens: 514_800, windowSize: 1_000_000, percent: 51),
            fiveHour: Limit(percent: 12, resetsAt: sixPM),
            week: Limit(percent: 29, resetsAt: weekReset),
            costUSD: 1.84
        )
    }
}
