import Foundation
import Testing

@testable import DrakkarState

@Suite("When a session was last written, short, as the Scratch history and the row menu show it")
struct SessionDatesShortTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    /// Friday, 6 Nov 2026, 10:05.
    private var now: Date { at(2026, 11, 6, 10, 5) }

    private func at(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))
            ?? .distantPast
    }

    private func when(_ date: Date?) -> String {
        SessionDates.short(date, now: now, calendar: calendar)
    }

    @Test("Today it counts minutes and hours")
    func today() {
        #expect(when(nil) == "now")
        #expect(when(now.addingTimeInterval(-20)) == "now")
        #expect(when(now.addingTimeInterval(-5 * 60)) == "5m")
        #expect(when(now.addingTimeInterval(-3 * 3600)) == "3h")
    }

    @Test("Yesterday is a word even past 24 hours")
    func yesterday() {
        #expect(when(at(2026, 11, 5, 21, 40)) == "Yesterday")
        #expect(when(at(2026, 11, 5, 8, 0)) == "Yesterday")
    }

    @Test("Older days show the date day first, as Sessions does, with the year when it is not this year")
    func olderDays() {
        #expect(when(at(2026, 11, 3, 12, 0)) == "3 Nov")
        #expect(when(at(2026, 10, 28, 12, 0)) == "28 Oct")
        #expect(when(at(2025, 10, 28, 12, 0)) == "28 Oct 2025")
    }
}
