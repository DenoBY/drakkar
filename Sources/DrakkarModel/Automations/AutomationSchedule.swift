#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A time of day on the clock of this Mac.
package struct AutomationTime: Sendable, Hashable, Codable {
    package var hour: Int
    package var minute: Int

    /// Makes a time, `nil` outside a day.
    package init?(hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.hour = hour
        self.minute = minute
    }

    /// Reads `8:00` or `08:00`, `nil` for anything else.
    package init?(text: String) {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
            let hour = AutomationCron.number(parts[0]), let minute = AutomationCron.number(parts[1])
        else { return nil }
        self.init(hour: hour, minute: minute)
    }

    /// `08:00`.
    package var text: String {
        "\(hour.twoDigits):\(minute.twoDigits)"
    }
}

/// When an automation fires by itself.
package enum AutomationSchedule: Sendable, Hashable, Codable {
    /// Only with Run now.
    case manual
    case everyTenMinutes
    case everyHour
    case daily(AutomationTime)
    /// Monday to Friday.
    case weekdays(AutomationTime)
    case mondays(AutomationTime)
    case custom(AutomationCron)

    /// The moments it fires as a cron expression, `nil` when it never does by itself.
    var cron: AutomationCron? {
        switch self {
        case .manual: nil
        case .everyTenMinutes: AutomationCron(everyHourAt: Set(stride(from: 0, to: 60, by: 10)))
        case .everyHour: AutomationCron(everyHourAt: [0])
        case .daily(let time): AutomationCron(time: time)
        case .weekdays(let time): AutomationCron(time: time, weekdays: [1, 2, 3, 4, 5])
        case .mondays(let time): AutomationCron(time: time, weekdays: [1])
        case .custom(let cron): cron
        }
    }
}

/// Why a cron expression cannot be read, in words for the person who typed it.
package struct AutomationCronError: Error, Sendable, Hashable {
    package var message: String
}

/// A five-field cron expression: minute, hour, day, month, weekday.
///
/// Fields take numbers, `*`, lists, ranges and steps; a weekday is 0 to 7, both ends being Sunday. A day
/// and a weekday both given mean either of them, as in cron.
package struct AutomationCron: Sendable, Hashable {
    /// The expression as written.
    package let text: String
    private let minutes: Set<Int>
    private let hours: Set<Int>
    private let days: Set<Int>
    private let months: Set<Int>
    private let weekdays: Set<Int>
    /// The hour field names hours rather than starting with `*`: the job has a fixed time of day, which
    /// a clock change must neither skip nor repeat.
    let hasFixedTime: Bool
    private let daysGiven: Bool
    private let weekdaysGiven: Bool

    /// Reads an expression.
    ///
    /// - Throws: `AutomationCronError` with a reason the person who typed it can act on.
    package init(parsing text: String) throws(AutomationCronError) {
        let fields = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard fields.count == 5 else {
            throw AutomationCronError(message: "needs 5 fields: minute, hour, day, month, weekday")
        }
        self.text = fields.joined(separator: " ")
        minutes = try Self.values(of: fields[0], named: "minute", in: 0...59)
        hours = try Self.values(of: fields[1], named: "hour", in: 0...23)
        days = try Self.values(of: fields[2], named: "day", in: 1...31)
        months = try Self.values(of: fields[3], named: "month", in: 1...12)
        weekdays = Set(try Self.values(of: fields[4], named: "weekday", in: 0...7).map { $0 % 7 })
        hasFixedTime = !fields[1].hasPrefix("*")
        daysGiven = !fields[2].hasPrefix("*")
        weekdaysGiven = !fields[4].hasPrefix("*")
    }

    /// A job at `minutes` of every hour, which follows real time through a clock change.
    fileprivate init(everyHourAt minutes: Set<Int>) {
        text = ""
        self.minutes = minutes
        hours = Set(0...23)
        days = Set(1...31)
        months = Set(1...12)
        weekdays = Set(0...6)
        hasFixedTime = false
        daysGiven = false
        weekdaysGiven = false
    }

    /// A job at `time` on `weekdays`, every day when `nil`.
    fileprivate init(time: AutomationTime, weekdays: Set<Int>? = nil) {
        text = ""
        minutes = [time.minute]
        hours = [time.hour]
        days = Set(1...31)
        months = Set(1...12)
        self.weekdays = weekdays ?? Set(0...6)
        hasFixedTime = true
        daysGiven = false
        weekdaysGiven = weekdays != nil
    }

    func matchesTime(minuteOfDay: Int) -> Bool {
        hours.contains(minuteOfDay / 60) && minutes.contains(minuteOfDay % 60)
    }

    /// Whether a date fires, with `weekday` from 0 for Sunday.
    func matchesDay(month: Int, day: Int, weekday: Int) -> Bool {
        guard months.contains(month) else { return false }
        if daysGiven && weekdaysGiven {
            return days.contains(day) || weekdays.contains(weekday)
        }
        return days.contains(day) && weekdays.contains(weekday)
    }

    fileprivate static func number(_ text: some StringProtocol) -> Int? {
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return Int(text)
    }

    private static func values(
        of field: String,
        named name: String,
        in allowed: ClosedRange<Int>
    ) throws(AutomationCronError) -> Set<Int> {
        var values = Set<Int>()
        for item in field.split(separator: ",", omittingEmptySubsequences: false) {
            values.formUnion(try itemValues(String(item), field: name, in: allowed))
        }
        return values
    }

    // One list item: `*`, `5` or `1-5`, each with an optional `/step`.
    private static func itemValues(
        _ item: String,
        field: String,
        in allowed: ClosedRange<Int>
    ) throws(AutomationCronError) -> [Int] {
        let parts = item.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let unreadable = AutomationCronError(
            message: "the \(field) field has \"\(item)\"; use numbers, *, lists, ranges and steps"
        )
        guard (1...2).contains(parts.count) else { throw unreadable }
        var step = 1
        if parts.count == 2 {
            guard let parsed = number(parts[1]), parsed > 0 else { throw unreadable }
            step = parsed
        }
        guard parts[0] != "*" else {
            return Array(stride(from: allowed.lowerBound, through: allowed.upperBound, by: step))
        }
        let ends = parts[0].split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(ends.count), let first = number(ends[0]), let last = number(ends[ends.count - 1]) else {
            throw unreadable
        }
        guard allowed.contains(first), allowed.contains(last), first <= last else {
            throw AutomationCronError(
                message:
                    "the \(field) field has \"\(item)\"; it goes from \(allowed.lowerBound) to \(allowed.upperBound)"
            )
        }
        // `5/10` steps from 5 to the end of the field, as in cron.
        let end = ends.count == 1 && parts.count == 2 ? allowed.upperBound : last
        return Array(stride(from: first, through: end, by: step))
    }
}

// As its text, so a reader checks it as the user's own: the sets inside it are not a format.
extension AutomationCron: Codable {
    package init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        do throws(AutomationCronError) {
            try self.init(parsing: text)
        } catch {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: error.message))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }
}
