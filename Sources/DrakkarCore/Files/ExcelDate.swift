/// Excel's serial dates: days since the start of the workbook's date system, the time of day as the fraction.
///
/// In the 1900 system Excel counts February 29, 1900, a day that never was, as serial 60, so days before it are one
/// off from the calendar; serial 0 reads as January 0, 1900. The 1904 system counts from January 1, 1904.
enum ExcelDate {
    /// A serial date split into a calendar day and a time of day, the way Excel shows it.
    struct Moment: Hashable {
        var year: Int
        var month: Int
        var day: Int
        var hour: Int
        var minute: Int
        var second: Int
        /// The whole seconds of the serial number, for elapsed time such as `[h]:mm`.
        var totalSeconds: Int

        /// The day as ISO 8601: `2026-01-15`; Excel's `1900-02-29` and `1900-01-00` as Excel shows them.
        var isoDate: String {
            "\(zeroPadded(year, 4))-\(zeroPadded(month, 2))-\(zeroPadded(day, 2))"
        }
    }

    /// The largest serial Excel shows as a date: December 31, 9999 in the 1900 system.
    private static let lastSerial = 2_958_465.0

    /// Splits a serial number into a day and a time.
    ///
    /// - Parameters:
    ///   - serial: The number in the cell.
    ///   - date1904: True when the workbook counts from 1904.
    /// - Returns: `nil` for a negative serial or one past the year 9999, which Excel shows as `####`.
    static func moment(_ serial: Double, date1904: Bool) -> Moment? {
        guard serial.isFinite, serial >= 0, serial <= lastSerial + 1 else { return nil }
        let totalSeconds = Int((serial * 86_400).rounded())
        let days = totalSeconds / 86_400
        let seconds = totalSeconds % 86_400
        var moment = Moment(
            year: 1900,
            month: 1,
            day: 0,
            hour: seconds / 3600,
            minute: seconds / 60 % 60,
            second: seconds % 60,
            totalSeconds: totalSeconds
        )
        if date1904 {
            setDay(of: &moment, fromDays: days + epoch1904)
        } else if days == 60 {
            (moment.month, moment.day) = (2, 29)
        } else if days > 0 {
            setDay(of: &moment, fromDays: days + (days < 60 ? epoch1900 + 1 : epoch1900))
        }
        guard moment.year <= 9999 else { return nil }
        return moment
    }

    /// Turns an ISO 8601 date and time, as a cell of type `d` holds it, into a serial number.
    ///
    /// - Parameters:
    ///   - text: `2026-01-15`, `2026-01-15T14:30:00`, with an optional fraction of seconds and zone, which is ignored.
    ///   - date1904: True when the workbook counts from 1904.
    /// - Returns: The serial, or `nil` for text that is no such date.
    static func serial(iso text: String, date1904: Bool) -> Double? {
        let parts = text.split(separator: "T", maxSplits: 1)
        let date = parts.first?.split(separator: "-") ?? []
        guard date.count == 3, let year = Int(date[0]), let month = Int(date[1]), let day = Int(date[2]),
            (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        var seconds = 0.0
        if parts.count == 2 {
            let time = parts[1].prefix { $0 != "Z" && $0 != "+" && $0 != "-" }.split(separator: ":")
            guard time.count >= 2, let hour = Int(time[0]), let minute = Int(time[1]) else { return nil }
            seconds = Double(hour * 3600 + minute * 60) + (time.count > 2 ? Double(time[2]) ?? 0 : 0)
        }
        var days = days(fromCivil: year, month, day)
        if date1904 {
            days -= epoch1904
        } else {
            days -= epoch1900
            // Before March 1, 1900 the 1900 system has not yet counted its February 29.
            if days < 61 { days -= 1 }
        }
        return Double(days) + seconds / 86_400
    }

    /// December 30, 1899: serial 0 of the 1900 system for days from March 1, 1900.
    private static let epoch1900 = days(fromCivil: 1899, 12, 30)
    /// January 1, 1904: serial 0 of the 1904 system.
    private static let epoch1904 = days(fromCivil: 1904, 1, 1)

    /// Counts days from January 1, 1970 in the proleptic Gregorian calendar.
    private static func days(fromCivil year: Int, _ month: Int, _ day: Int) -> Int {
        let year = month <= 2 ? year - 1 : year
        let era = (year >= 0 ? year : year - 399) / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// Sets the calendar day of a moment from a count of days from January 1, 1970.
    private static func setDay(of moment: inout Moment, fromDays days: Int) {
        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        moment.year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        moment.month = month
        moment.day = day
    }
}

/// Writes a number with leading zeros up to `width` digits.
func zeroPadded(_ number: Int, _ width: Int) -> String {
    let digits = String(number)
    return digits.count >= width ? digits : String(repeating: "0", count: width - digits.count) + digits
}
