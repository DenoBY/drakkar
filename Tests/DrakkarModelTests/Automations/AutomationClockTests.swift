import DrakkarModel
import Foundation
import Testing

@Suite("A server's schedules on the Mac's clock")
struct AutomationClockTests {
    private static let gregorian = Calendar(identifier: .gregorian)
    private static let eight: AutomationTime = {
        guard let time = AutomationTime(hour: 8, minute: 0) else { fatalError("08:00 is a time") }
        return time
    }()

    private static func at(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    /// New York's clock of March 2026 as a Mac sends it: UTC-5, then UTC-4 from the night of the 8th.
    private static func newYork() throws -> AutomationTimeZone {
        AutomationTimeZone(
            identifier: "America/New_York",
            offset: -5 * 3600,
            changes: [.init(at: try at("2026-03-08T07:00:00Z"), offset: -4 * 3600)]
        )
    }

    @Test("The offset is the one before the first change, then the last change's")
    func offsets() throws {
        let table = try Self.newYork()
        #expect(table.secondsFromGMT(for: try Self.at("2026-03-08T06:59:59Z")) == -5 * 3600)
        #expect(table.secondsFromGMT(for: try Self.at("2026-03-08T07:00:00Z")) == -4 * 3600)
    }

    @Test("A daily time fires at the right moment on both sides of a clock change in the table")
    func dailyAcrossTheChange() throws {
        let table = try Self.newYork()
        var moments: [Date] = []
        var last = try Self.at("2026-03-06T00:00:00Z")
        let end = try Self.at("2026-03-10T00:00:00Z")
        while let next = AutomationSchedule.daily(Self.eight)
            .nextFiring(after: last, calendar: Self.gregorian, timeZone: table), next <= end
        {
            moments.append(next)
            last = next
        }
        #expect(
            moments == [
                try Self.at("2026-03-06T08:00:00-05:00"), try Self.at("2026-03-07T08:00:00-05:00"),
                try Self.at("2026-03-08T08:00:00-04:00"), try Self.at("2026-03-09T08:00:00-04:00"),
            ]
        )
        // The run due at 08:00 of the 9th, the first full day after the change, is due at 12:00 UTC.
        let due = AutomationSchedule.daily(Self.eight).firing(
            since: try Self.at("2026-03-08T13:00:00Z"),
            now: try Self.at("2026-03-09T12:30:00Z"),
            within: .seconds(3600),
            calendar: Self.gregorian,
            timeZone: table
        )
        #expect(due == .run(firing: try Self.at("2026-03-09T12:00:00Z")))
    }

    @Test("A server's mode file of before the clock still reads, with no clock")
    func modeFileWithoutClock() throws {
        let old = Data(#"{"version":1,"mode":"always"}"#.utf8)
        let contents = try JSONDecoder().decode(AutomationModeContents.self, from: old)
        #expect(contents.timeZone == nil)
    }
}
