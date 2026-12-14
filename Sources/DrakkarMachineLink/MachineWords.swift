import DrakkarModel
import DrakkarProtocol
import DrakkarRemote
import Foundation

/// A moment as the machine screens say it: `14:02` today, `3 Sep 14:02` before.
package enum MachineTime {
    /// The words of `date` seen at `now`.
    package static func words(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm" : "d MMM HH:mm"
        return formatter.string(from: date)
    }

    /// The day of `date`: `6 Nov`.
    package static func day(_ date: Date, calendar: Calendar = .current) -> String {
        format(date, "d MMM", calendar: calendar)
    }

    /// The day of `date` with its year: `3 Sep 2027`.
    package static func longDay(_ date: Date, calendar: Calendar = .current) -> String {
        format(date, "d MMM yyyy", calendar: calendar)
    }

    /// How long from `start` to `end`, in its largest whole unit: `3 days`, `2 hours`, `5 minutes`, `less than a
    /// minute`.
    package static func span(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        let (count, unit) =
            switch seconds {
            case 86_400...: (seconds / 86_400, "day")
            case 3600...: (seconds / 3600, "hour")
            case 60...: (seconds / 60, "minute")
            default: (0, "")
            }
        guard count > 0 else { return "less than a minute" }
        return "\(count) \(unit)\(count == 1 ? "" : "s")"
    }

    private static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
