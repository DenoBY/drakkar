import DrakkarModel
import Foundation
import Testing

@Suite("A server's schedules on the Mac's clock")
struct AutomationTimeZoneTests {
    private static let newYork = TimeZone(identifier: "America/New_York") ?? .gmt
    private static let gregorian = Calendar(identifier: .gregorian)
    private static let eight: AutomationTime = {
        guard let time = AutomationTime(hour: 8, minute: 0) else { fatalError("08:00 is a time") }
        return time
    }()

    private static func at(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    /// Every moment `schedule` fires after `start` and up to `end`, read in `zone`.
    private static func firings(
        _ schedule: AutomationSchedule,
        from start: Date,
        to end: Date,
        in zone: any FiringZone
    ) -> [Date] {
        var moments: [Date] = []
        var last = start
        while let next = schedule.nextFiring(after: last, calendar: gregorian, timeZone: zone), next <= end {
            moments.append(next)
            last = next
        }
        return moments
    }

    @Test("The table holds the offset now and each clock change of the next 400 days")
    func tableHoldsTheChanges() throws {
        let start = try Self.at("2026-01-10T12:00:00Z")
        let table = AutomationTimeZone(Self.newYork, from: start)
        #expect(table.identifier == "America/New_York")
        #expect(table.offset == -5 * 3600)
        // Spring and autumn of 2026: the spring of 2027 is past the 400 days.
        #expect(table.changes.count == 2)
        #expect(table.changes.first == .init(at: try Self.at("2026-03-08T07:00:00Z"), offset: -4 * 3600))
        #expect(table.secondsFromGMT(for: try Self.at("2026-07-01T00:00:00Z")) == -4 * 3600)
        #expect(table.secondsFromGMT(for: try Self.at("2026-12-01T00:00:00Z")) == -5 * 3600)
    }

    @Test("A daily time fires at the right moment on both sides of a clock change in the table")
    func dailyAcrossTheChange() throws {
        let table = AutomationTimeZone(Self.newYork, from: try Self.at("2026-03-01T00:00:00Z"))
        let moments = Self.firings(
            .daily(Self.eight),
            from: try Self.at("2026-03-06T00:00:00Z"),
            to: try Self.at("2026-03-10T00:00:00Z"),
            in: table
        )
        #expect(
            moments == [
                try Self.at("2026-03-06T08:00:00-05:00"), try Self.at("2026-03-07T08:00:00-05:00"),
                try Self.at("2026-03-08T08:00:00-04:00"), try Self.at("2026-03-09T08:00:00-04:00"),
            ]
        )
    }

    @Test("The table fires as the zone itself over a year, skipped and repeated hours too")
    func tableFiresAsTheZone() throws {
        let start = try Self.at("2026-01-01T00:00:00Z")
        let end = try Self.at("2026-12-31T00:00:00Z")
        let table = AutomationTimeZone(Self.newYork, from: start)
        let cron = try AutomationCron(parsing: "30 1,2 * * *")
        for schedule in [AutomationSchedule.daily(Self.eight), .custom(cron), .weekdays(Self.eight)] {
            #expect(
                Self.firings(schedule, from: start, to: end, in: table)
                    == Self.firings(schedule, from: start, to: end, in: Self.newYork)
            )
        }
    }

    @Test("A zone without changes is its one offset")
    func zoneWithoutChanges() throws {
        let minsk = try #require(TimeZone(identifier: "Europe/Minsk"))
        let table = AutomationTimeZone(minsk, from: try Self.at("2026-01-01T00:00:00Z"))
        #expect(table.changes.isEmpty)
        let next = AutomationSchedule.daily(Self.eight)
            .nextFiring(after: try Self.at("2026-05-01T00:00:00Z"), calendar: Self.gregorian, timeZone: table)
        #expect(next == (try Self.at("2026-05-01T05:00:00Z")))
    }

    @Test("A server's mode file of before the clock still reads, with no clock")
    func modeFileWithoutClock() throws {
        let old = Data(#"{"version":1,"mode":"always"}"#.utf8)
        let contents = try JSONDecoder().decode(AutomationModeContents.self, from: old)
        #expect(contents.timeZone == nil)
    }
}
