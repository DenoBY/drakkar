#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A line of the host's log as Logs shows it: `18:06:41  error    A client connection broke: timedOut`.
///
/// The log file holds a JSON object a line, its `time` in UTC. Shown, a line is its time of day on the viewer's clock,
/// its level and its message, errors in red and warnings in yellow; a process other than the daemon names itself
/// before the message. A line that is no such object is shown as it is.
package enum HostLogLine {
    /// The column of the level: as wide as `warning`.
    static let levelWidth = 7
    static let red = "\u{1B}[31m"
    static let yellow = "\u{1B}[33m"
    static let reset = "\u{1B}[0m"

    /// Turns one line of the log into the line shown.
    ///
    /// - Parameters:
    ///   - line: The line's bytes, without its line break.
    ///   - utcOffset: The viewer's offset from UTC in seconds at a moment given in seconds since 1970.
    /// - Returns: The line to show, without a line break.
    package static func shown(_ line: [UInt8], utcOffset: (Int64) -> Int) -> String {
        guard let entry = entry(of: line), let moment = secondsSince1970(entry.time) else {
            // Shown all the same: a byte that is not UTF-8 becomes U+FFFD.
            // swiftlint:disable:next optional_data_string_conversion
            return String(decoding: line, as: UTF8.self)
        }
        var message = printable(entry.message)
        if let process = entry.metadata?["process"], process != "daemon" {
            message = "\(printable(process)): \(message)"
        }
        let level = printable(entry.level)
        let padded = level + String(repeating: " ", count: max(0, levelWidth - level.count))
        let text = "\(padded)  \(message)"
        let colored =
            switch entry.level {
            case "error", "critical": red + text + reset
            case "warning": yellow + text + reset
            default: text
            }
        return "\(clock(moment + Int64(utcOffset(moment))))  \(colored)"
    }

    /// The line as the host writes it; `nil` for anything else.
    private static func entry(of line: [UInt8]) -> Entry? {
        guard line.first(where: { $0 != UInt8(ascii: " ") }) == UInt8(ascii: "{") else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: Data(line))
    }

    /// `18:06:41` of a moment already moved to the viewer's clock.
    private static func clock(_ seconds: Int64) -> String {
        let day = Int64(24 * 60 * 60)
        let time = (seconds % day + day) % day
        func two(_ value: Int64) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(two(time / 3600)):\(two(time / 60 % 60)):\(two(time % 60))"
    }

    /// Seconds since 1970 of `2026-11-13T18:06:41.651Z`, the fraction dropped; `nil` for another form.
    package static func secondsSince1970(_ time: String) -> Int64? {
        let parts = time.split(separator: "T", maxSplits: 1)
        guard parts.count == 2, parts[1].last == "Z" else { return nil }
        let date = parts[0].split(separator: "-", omittingEmptySubsequences: false).compactMap { Int64($0) }
        let clock = parts[1].prefix(8).split(separator: ":", omittingEmptySubsequences: false).compactMap { Int64($0) }
        guard date.count == 3, clock.count == 3, (1...12).contains(date[1]), (1...31).contains(date[2]),
            (0...23).contains(clock[0]), (0...59).contains(clock[1]), (0...60).contains(clock[2])
        else { return nil }
        return days(year: date[0], month: date[1], day: date[2]) * 86_400 + clock[0] * 3600 + clock[1] * 60 + clock[2]
    }

    /// Days since 1970-01-01 of a date of the proleptic Gregorian calendar.
    private static func days(year: Int64, month: Int64, day: Int64) -> Int64 {
        // Howard Hinnant's days_from_civil: the year starts in March, so February's leap day ends it.
        let year = month <= 2 ? year - 1 : year
        let era = (year >= 0 ? year : year - 399) / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * (month > 2 ? month - 3 : month + 9) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// `text` with no control character but the line break and the tab, so a message cannot drive the terminal.
    private static func printable(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            let value = scalar.value
            let isControl = (value < 0x20 && scalar != "\n" && scalar != "\t") || (0x7F...0x9F).contains(value)
            kept.append(isControl ? "\u{FFFD}" : scalar)
        }
        return String(kept)
    }

    /// The fields of a line Logs shows.
    private struct Entry: Decodable {
        var time: String
        var level: String
        var message: String
        var metadata: [String: String]?
    }
}
