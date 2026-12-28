import Foundation

package enum MomentWords {
    /// `just now`, `5 min ago`, `today 14:02`, `yesterday 09:12`, in the middle of a line; for a day before, `older`.
    package static func ago(_ date: Date, now: Date, calendar: Calendar, older: () -> String) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        if calendar.isDate(date, inSameDayAs: now) { return "today \(time)" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
            calendar.isDate(date, inSameDayAs: yesterday)
        {
            return "yesterday \(time)"
        }
        return older()
    }

    /// `1:52`: minutes and seconds, rounded up.
    package static func clock(_ left: Duration) -> String {
        let (seconds, attoseconds) = left.components
        let whole = max(0, Int(seconds) + (attoseconds > 0 ? 1 : 0))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }
}
