#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A run of Drakkar's status line in one style.
package struct StatusLinePiece: Sendable, Hashable {
    /// How a run looks; the terminal gets an ANSI colour, the Settings sample a theme colour.
    package enum Style: Sendable, Hashable {
        /// The terminal's own text colour.
        case plain
        /// From 50% of a context window or a limit: ANSI 3, yellow.
        case warning
        /// From 75%: ANSI 1, coral.
        case critical

        init(_ level: ContextLevel) {
            switch level {
            case .normal: self = .plain
            case .warning: self = .warning
            case .critical: self = .critical
            }
        }
    }

    package var text: String
    package var style: Style

    package init(_ text: String, _ style: Style = .plain) {
        self.text = text
        self.style = style
    }
}

/// Drakkar's status line under an agent: `Opus 5.5 (Concise) | high | 65.8K/1M (7%) | 5h 2% → 19:00 |
/// week 15% → Sat 04:00`, plus `$1.84` when the cost is ticked.
///
/// Plain text, with the context and the limits yellow from 50% and coral from 75%. No branch: Drakkar
/// shows it in its own window.
package enum StatusLineRenderer {
    /// The line for a terminal, with ANSI colours; empty when no part has anything to show.
    ///
    /// - Parameters:
    ///   - status: What the agent reported for the status line.
    ///   - segments: The parts the user ticked.
    ///   - now: The moment reset times are measured from.
    ///   - timeZone: The zone of the reset times.
    /// - Returns: The line, without a newline.
    package static func render(
        _ status: AgentUsage,
        segments: StatusLineSegments,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        ansi(pieces(status, segments: segments, now: now, timeZone: timeZone))
    }

    /// The runs of the line, separators included.
    package static func pieces(
        _ status: AgentUsage,
        segments: StatusLineSegments,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> [StatusLinePiece] {
        var parts: [StatusLinePiece] = []
        for segment in StatusLineSegment.allCases where segments.contains(segment) {
            parts += part(segment, of: status, now: now, timeZone: timeZone)
        }
        var line: [StatusLinePiece] = []
        for (index, part) in parts.enumerated() {
            if index > 0 { line.append(StatusLinePiece(" | ")) }
            line.append(part)
        }
        return line
    }

    /// The runs of one part, one per `|`-separated item; empty when the input has nothing for it.
    private static func part(
        _ segment: StatusLineSegment,
        of status: AgentUsage,
        now: Date,
        timeZone: TimeZone
    ) -> [StatusLinePiece] {
        switch segment {
        case .model:
            return model(of: status).map { [StatusLinePiece($0)] } ?? []
        case .effort:
            return status.effort.map { [StatusLinePiece($0)] } ?? []
        case .context:
            guard let context = status.context, context.usedTokens > 0 else { return [] }
            let text = "\(tokens(context.usedTokens))/\(window(context.windowSize)) (\(context.percent)%)"
            return [StatusLinePiece(text, StatusLinePiece.Style(context.level))]
        case .limits:
            return [("5h", status.fiveHour), ("week", status.week)].compactMap { label, limit in
                limit.map { self.limit(label, $0, now: now, timeZone: timeZone) }
            }
        case .cost:
            guard let cost = status.costUSD else { return [] }
            return [StatusLinePiece("$" + cost.twoPlaces)]
        }
    }

    /// `Opus 5.5 (Concise)`: the model and its output style with a capital, the default style left out.
    private static func model(of status: AgentUsage) -> String? {
        guard let model = status.model else { return nil }
        guard let style = status.outputStyle, style.lowercased() != "default" else { return model }
        return "\(model) (\(style.prefix(1).uppercased() + style.dropFirst()))"
    }

    private static func limit(
        _ label: String,
        _ limit: AgentUsage.Limit,
        now: Date,
        timeZone: TimeZone
    ) -> StatusLinePiece {
        var text = "\(label) \(limit.percent)%"
        if let resetsAt = limit.resetsAt {
            text += " → " + resetTime(resetsAt, now: now, timeZone: timeZone)
        }
        return StatusLinePiece(text, StatusLinePiece.Style(ContextLevel(percent: limit.percent)))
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

    /// A token count as the line shows it: `950`, `65.8K`, `5.0K`, `581.2K`; tenths cut, not rounded.
    package static func tokens(_ count: Int) -> String {
        guard count >= 1000 else { return String(count) }
        let tenths = count / 100
        return "\(tenths / 10).\(tenths % 10)K"
    }

    /// A window size: `1M`, `200K`, whole units cut.
    package static func window(_ size: Int) -> String {
        size >= 1_000_000 ? "\(size / 1_000_000)M" : "\(size / 1000)K"
    }

    /// The runs with ANSI colours, each reset after itself so the terminal's own colour shows between them.
    package static func ansi(_ pieces: [StatusLinePiece]) -> String {
        pieces.map { piece in
            guard let code = sgr(piece.style) else { return piece.text }
            return "\u{1B}[\(code)m\(piece.text)\u{1B}[0m"
        }
        .joined()
    }

    private static func sgr(_ style: StatusLinePiece.Style) -> Int? {
        switch style {
        case .plain: nil
        case .warning: 33
        case .critical: 31
        }
    }
}

extension AgentUsage {
    /// The Settings sample: Opus 5.5 (Concise), high, 65.8K of 1M, the 5-hour limit back at 19:00 and the
    /// week's three days from now at 04:00.
    package static func sample(calendar: Calendar = .current, now: Date = Date()) -> AgentUsage {
        let today = calendar.startOfDay(for: now)
        let sevenPM = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: today)
        let weekReset = calendar.date(byAdding: .day, value: 3, to: today).flatMap {
            calendar.date(bySettingHour: 4, minute: 0, second: 0, of: $0)
        }
        return AgentUsage(
            model: "Opus 5.5",
            outputStyle: "Concise",
            effort: "high",
            context: Context(usedTokens: 65_800, windowSize: 1_000_000, percent: 7),
            fiveHour: Limit(percent: 2, resetsAt: sevenPM),
            week: Limit(percent: 15, resetsAt: weekReset),
            costUSD: 1.84
        )
    }
}
