import DrakkarModel
import Foundation
import Testing

@Suite("Automation firing")
struct AutomationScheduleTests {
    private static let newYork = TimeZone(identifier: "America/New_York") ?? .gmt
    private static let gregorian = Calendar(identifier: .gregorian)
    private static let twelveHours = Duration.seconds(12 * 3600)
    private static let eight: AutomationTime = {
        guard let time = AutomationTime(hour: 8, minute: 0) else { fatalError("08:00 is a time") }
        return time
    }()

    /// A moment written with its offset, so that both passes of a repeated hour can be named.
    private static func at(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    private static func firing(
        _ schedule: AutomationSchedule,
        since: Date,
        now: Date,
        within window: Duration = twelveHours
    ) -> AutomationFiring {
        schedule.firing(since: since, now: now, within: window, calendar: gregorian, timeZone: newYork)
    }

    /// Every moment `schedule` fires after `start` and up to `end`.
    private static func firings(_ schedule: AutomationSchedule, from start: Date, to end: Date) -> [Date] {
        var moments: [Date] = []
        var last = start
        while let next = schedule.nextFiring(after: last, calendar: gregorian, timeZone: newYork), next <= end {
            moments.append(next)
            last = next
        }
        return moments
    }

    private static func time(_ text: String) throws -> AutomationTime {
        try #require(AutomationTime(text: text))
    }

    @Test("Sleep across two firings gives one run, of the latest, and no second run after it")
    func sleepAcrossTwoFirings() throws {
        let lastRun = try Self.at("2026-06-08T08:00:20-04:00")
        let wake = try Self.at("2026-06-10T09:30:00-04:00")
        let due = Self.firing(.daily(Self.eight), since: lastRun, now: wake)
        #expect(due == .run(firing: try Self.at("2026-06-10T08:00:00-04:00")))

        let nextTick = wake.addingTimeInterval(60)
        guard case .wait(let next) = Self.firing(.daily(Self.eight), since: wake, now: nextTick) else {
            Issue.record("The run that just started must cover both firings")
            return
        }
        #expect(next == (try Self.at("2026-06-11T08:00:00-04:00")))
    }

    @Test("Several short firings passed in sleep also give one run")
    func sleepAcrossManyTenMinuteFirings() throws {
        let due = Self.firing(
            .everyTenMinutes,
            since: try Self.at("2026-06-08T01:00:10-04:00"),
            now: try Self.at("2026-06-08T03:47:00-04:00")
        )
        #expect(due == .run(firing: try Self.at("2026-06-08T03:40:00-04:00")))
    }

    @Test("A firing older than the limit does not run")
    func beyondLimit() throws {
        let lastRun = try Self.at("2026-06-08T08:00:20-04:00")
        let firing = try Self.at("2026-06-09T08:00:00-04:00")
        let late = try Self.at("2026-06-09T20:00:01-04:00")
        #expect(Self.firing(.daily(Self.eight), since: lastRun, now: late) == .missed(firing: firing))

        let exactlyAtLimit = try Self.at("2026-06-09T20:00:00-04:00")
        #expect(Self.firing(.daily(Self.eight), since: lastRun, now: exactlyAtLimit) == .run(firing: firing))

        // Once recorded, the missed firing does not come back; the next one is ahead.
        guard case .wait(let next) = Self.firing(.daily(Self.eight), since: late, now: late.addingTimeInterval(60))
        else {
            Issue.record("A recorded miss must not repeat")
            return
        }
        #expect(next == (try Self.at("2026-06-10T08:00:00-04:00")))
    }

    @Test("A firing during a run stays due and runs once after it")
    func firingDuringARun() throws {
        let started = try Self.at("2026-06-08T08:00:20-04:00")
        let ended = try Self.at("2026-06-08T08:25:00-04:00")
        let firing = try Self.at("2026-06-08T08:20:00-04:00")
        #expect(Self.firing(.everyTenMinutes, since: started, now: ended) == .run(firing: firing))
    }

    @Test("The firing the last run started at does not fire again")
    func sinceIsExclusive() throws {
        let firing = try Self.at("2026-06-08T08:00:00-04:00")
        guard case .wait = Self.firing(.daily(Self.eight), since: firing, now: firing) else {
            Issue.record("A run started at its firing must cover it")
            return
        }
    }

    @Test("A new automation does not start for a firing from before it existed")
    func firstSeenIsTheStart() throws {
        let firstSeen = try Self.at("2026-06-08T09:00:00-04:00")
        guard case .wait(let next) = Self.firing(.daily(Self.eight), since: firstSeen, now: firstSeen) else {
            Issue.record("Nothing has fired since it was first seen")
            return
        }
        #expect(next == (try Self.at("2026-06-09T08:00:00-04:00")))
    }

    @Test("Manual never fires by itself")
    func manual() throws {
        let start = try Self.at("2020-01-01T00:00:00-04:00")
        #expect(Self.firing(.manual, since: start, now: try Self.at("2026-06-08T08:00:00-04:00")) == .wait(next: nil))
        #expect(
            AutomationSchedule.manual.nextFiring(after: start, calendar: Self.gregorian, timeZone: Self.newYork) == nil
        )
    }

    @Test("Weekdays skip the weekend and Mondays fire once a week")
    func weekdays() throws {
        // 2026-06-05 is a Friday.
        let friday = try Self.at("2026-06-05T08:00:00-04:00")
        let tuesday = try Self.at("2026-06-09T08:00:00-04:00")
        #expect(
            Self.firings(.weekdays(Self.eight), from: friday, to: tuesday) == [
                try Self.at("2026-06-08T08:00:00-04:00"), tuesday,
            ]
        )
        #expect(
            Self.firings(.mondays(Self.eight), from: friday, to: try Self.at("2026-06-16T00:00:00-04:00")) == [
                try Self.at("2026-06-08T08:00:00-04:00"), try Self.at("2026-06-15T08:00:00-04:00"),
            ]
        )
    }

    // MARK: - Daylight saving (New York: clocks go 02:00 to 03:00 on March 8 and 02:00 to 01:00 on November 1, 2026)

    @Test("A time the clock skips fires once, at the first minute after the jump")
    func springForwardFixedTime() throws {
        let schedule = AutomationSchedule.daily(try Self.time("02:30"))
        let moments = Self.firings(
            schedule,
            from: try Self.at("2026-03-07T12:00:00-05:00"),
            to: try Self.at("2026-03-09T12:00:00-04:00")
        )
        #expect(moments == [try Self.at("2026-03-08T03:00:00-04:00"), try Self.at("2026-03-09T02:30:00-04:00")])
    }

    @Test("A time the clock repeats fires only the first time")
    func fallBackFixedTime() throws {
        let schedule = AutomationSchedule.daily(try Self.time("01:30"))
        let moments = Self.firings(
            schedule,
            from: try Self.at("2026-10-31T12:00:00-04:00"),
            to: try Self.at("2026-11-02T12:00:00-05:00")
        )
        #expect(moments == [try Self.at("2026-11-01T01:30:00-04:00"), try Self.at("2026-11-02T01:30:00-05:00")])
    }

    @Test("A time next to the change is not disturbed by it")
    func nextToTheChange() throws {
        let schedule = AutomationSchedule.daily(try Self.time("03:30"))
        let spring = Self.firings(
            schedule,
            from: try Self.at("2026-03-08T00:00:00-05:00"),
            to: try Self.at("2026-03-08T12:00:00-04:00")
        )
        #expect(spring == [try Self.at("2026-03-08T03:30:00-04:00")])
        let fall = Self.firings(
            schedule,
            from: try Self.at("2026-11-01T00:00:00-04:00"),
            to: try Self.at("2026-11-01T12:00:00-05:00")
        )
        #expect(fall == [try Self.at("2026-11-01T03:30:00-05:00")])
    }

    @Test("Every hour follows real time: 23 firings on the short day, 25 on the long one")
    func hourlyOverClockChanges() throws {
        let short = Self.firings(
            .everyHour,
            from: try Self.at("2026-03-07T23:59:00-05:00"),
            to: try Self.at("2026-03-08T23:59:00-04:00")
        )
        #expect(short.count == 23)
        let long = Self.firings(
            .everyHour,
            from: try Self.at("2026-10-31T23:59:00-04:00"),
            to: try Self.at("2026-11-01T23:59:00-05:00")
        )
        #expect(long.count == 25)
        #expect(long.contains(try Self.at("2026-11-01T01:00:00-04:00")))
        #expect(long.contains(try Self.at("2026-11-01T01:00:00-05:00")))
    }

    @Test("The limit counts real time over a clock change, not the wall clock")
    func limitOverClockChange() throws {
        let lastRun = try Self.at("2026-10-31T08:00:20-04:00")
        let schedule = AutomationSchedule.daily(try Self.time("01:30"))
        let firing = try Self.at("2026-11-01T01:30:00-04:00")
        // 12 hours by the wall clock from 01:30 is 13 hours of real time on this day.
        let wallClockTwelve = try Self.at("2026-11-01T13:30:00-05:00")
        #expect(Self.firing(schedule, since: lastRun, now: wallClockTwelve) == .missed(firing: firing))
        #expect(
            Self.firing(schedule, since: lastRun, now: try Self.at("2026-11-01T12:30:00-05:00")) == .run(firing: firing)
        )
    }

    @Test("A sleep over the skipped hour still runs the skipped time once")
    func sleepOverSkippedHour() throws {
        let schedule = AutomationSchedule.daily(try Self.time("02:30"))
        let due = Self.firing(
            schedule,
            since: try Self.at("2026-03-07T02:30:10-05:00"),
            now: try Self.at("2026-03-08T07:00:00-04:00")
        )
        #expect(due == .run(firing: try Self.at("2026-03-08T03:00:00-04:00")))
    }

    // MARK: - Cron

    @Test("Custom cron with fixed hours keeps clock changes like a set time")
    func cronFixedHour() throws {
        let cron = try AutomationCron(parsing: "30 1 * * *")
        let moments = Self.firings(
            .custom(cron),
            from: try Self.at("2026-11-01T00:00:00-04:00"),
            to: try Self.at("2026-11-01T12:00:00-05:00")
        )
        #expect(moments == [try Self.at("2026-11-01T01:30:00-04:00")])
    }

    @Test("Custom cron reads lists, ranges and steps; a day and a weekday both given mean either")
    func cronFields() throws {
        let workdays = AutomationSchedule.custom(try AutomationCron(parsing: "0 8 * * 1-5"))
        #expect(
            Self.firings(
                workdays,
                from: try Self.at("2026-06-05T08:00:00-04:00"),
                to: try Self.at("2026-06-08T12:00:00-04:00")
            ) == [try Self.at("2026-06-08T08:00:00-04:00")]
        )
        let steps = AutomationSchedule.custom(try AutomationCron(parsing: "5/20 9,11 * * *"))
        #expect(
            Self.firings(
                steps,
                from: try Self.at("2026-06-08T00:00:00-04:00"),
                to: try Self.at("2026-06-08T09:59:00-04:00")
            ) == [
                try Self.at("2026-06-08T09:05:00-04:00"), try Self.at("2026-06-08T09:25:00-04:00"),
                try Self.at("2026-06-08T09:45:00-04:00"),
            ]
        )
        // The 12th is a Friday and the 14th a Sunday, written as 7.
        let either = AutomationSchedule.custom(try AutomationCron(parsing: "0 8 12 * 7"))
        #expect(
            Self.firings(
                either,
                from: try Self.at("2026-06-08T00:00:00-04:00"),
                to: try Self.at("2026-06-15T00:00:00-04:00")
            ) == [try Self.at("2026-06-12T08:00:00-04:00"), try Self.at("2026-06-14T08:00:00-04:00")]
        )
    }

    @Test(
        "A bad cron expression gives a reason",
        arguments: [
            ("", "5 fields"), ("* * * *", "5 fields"), ("61 * * * *", "minute"), ("* 24 * * *", "hour"),
            ("* * 0 * *", "day"), ("* * * 13 *", "month"), ("* * * * 8", "weekday"), ("*/0 * * * *", "minute"),
            ("a * * * *", "minute"), ("5-1 * * * *", "minute"), ("1,,2 * * * *", "minute"), ("1/2/3 * * * *", "minute"),
        ]
    )
    func badCron(text: String, word: String) {
        do {
            _ = try AutomationCron(parsing: text)
            Issue.record("\"\(text)\" must not parse")
        } catch {
            #expect(error.message.contains(word), "\(error.message)")
        }
    }

    @Test("A date that never comes gives no next firing rather than a hang")
    func neverComes() throws {
        let schedule = AutomationSchedule.custom(try AutomationCron(parsing: "0 8 31 2 *"))
        let start = try Self.at("2026-06-08T00:00:00-04:00")
        #expect(schedule.nextFiring(after: start, calendar: Self.gregorian, timeZone: Self.newYork) == nil)
        #expect(Self.firing(schedule, since: start, now: start) == .wait(next: nil))
    }

    @Test("A time reads as written and refuses what is not a time")
    func times() {
        #expect(AutomationTime(text: "8:05")?.text == "08:05")
        #expect(AutomationTime(text: "23:59")?.text == "23:59")
        for text in ["24:00", "08:60", "8", "08:5", "", "a:bc", "-1:00", "١٢:٠٠"] {
            #expect(AutomationTime(text: text) == nil, "\(text)")
        }
    }
}
