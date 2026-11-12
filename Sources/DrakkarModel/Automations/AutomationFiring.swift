#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a schedule asks for at a moment.
package enum AutomationFiring: Sendable, Hashable {
    /// Nothing yet; `next` is when it fires, `nil` when it never does.
    case wait(next: Date?)
    /// Run once now: `firing` is the latest moment that has passed since the last run.
    case run(firing: Date)
    /// The latest `firing` is older than the limit, so it does not run. Record it and pass this moment
    /// as `since` from now on, or the same answer comes back at every tick.
    case missed(firing: Date)
}

extension AutomationSchedule {
    /// Says what the schedule asks for at `now`.
    ///
    /// Only the latest firing since `since` counts, so any number of firings passed in sleep give one run,
    /// and only within `window`. Passing the run's start as `since` afterwards keeps the same firing from
    /// running twice; a firing during a run stays due until the run ends and the caller asks again.
    ///
    /// Fixed times of day stay once a day over a clock change: a time the clock skips fires at the first
    /// minute after the jump, a time the clock repeats fires only the first time. Schedules with no fixed
    /// hour, such as every hour, follow real time and so fire in the repeated hour too.
    ///
    /// - Parameters:
    ///   - since: The start of the last run. When it never ran, the moment the schedule first saw it, so
    ///     that a new automation does not start at once for a firing from before it existed.
    ///   - now: The current moment.
    ///   - window: How long after a firing it may still run, in real time.
    ///   - calendar: A Gregorian calendar, as cron's fields assume.
    ///   - timeZone: The zone whose clock the schedule reads: a system zone, or a table of offsets a server keeps of
    ///     the Mac's.
    /// - Returns: What to do now.
    package func firing(
        since: Date,
        now: Date,
        within window: Duration,
        calendar: Calendar,
        timeZone: any FiringZone
    ) -> AutomationFiring {
        guard let cron else { return .wait(next: nil) }
        let clock = FiringClock(cron: cron, calendar: calendar, timeZone: timeZone)
        guard let firing = clock.latest(after: since, upTo: now) else {
            return .wait(next: clock.next(after: max(since, now)))
        }
        let isWithin = now.timeIntervalSince(firing) <= TimeInterval(window.components.seconds)
        return isWithin ? .run(firing: firing) : .missed(firing: firing)
    }

    /// Returns the first moment it fires after `date`, `nil` when it never does.
    package func nextFiring(after date: Date, calendar: Calendar, timeZone: any FiringZone) -> Date? {
        guard let cron else { return nil }
        return FiringClock(cron: cron, calendar: calendar, timeZone: timeZone).next(after: date)
    }
}

/// Finds firings by walking real minutes of the days a cron expression names.
///
/// Real minutes, not wall-clock values: a day of a clock change has 23 or 25 hours, and only real time
/// sees a skipped or repeated minute for what it is.
private struct FiringClock {
    private static let minute: TimeInterval = 60
    private static let minutesInDay = 1440
    /// More than the 8 years between two February 29ths; an expression with no match stops here.
    private static let searchedDays = 3000
    /// Longer than any clock change, so a moment this far back is on the old offset.
    private static let beforeAnyChange: TimeInterval = 4 * 3600

    private let cron: AutomationCron
    private let days: FiringDays
    private let timeZone: any FiringZone

    init(cron: AutomationCron, calendar: Calendar, timeZone: any FiringZone) {
        self.cron = cron
        self.timeZone = timeZone
        days = FiringDays(calendar: calendar, zone: timeZone)
    }

    func latest(after since: Date, upTo now: Date) -> Date? {
        var moment = wholeMinute(of: now)
        for _ in 0..<Self.searchedDays {
            let dayStart = days.start(of: moment)
            if matchesDay(of: dayStart) {
                while moment >= dayStart, moment > since {
                    if fires(at: moment) { return moment }
                    moment -= Self.minute
                }
            }
            guard dayStart > since else { return nil }
            moment = dayStart - Self.minute
        }
        return nil
    }

    func next(after date: Date) -> Date? {
        var moment = wholeMinute(of: date) + Self.minute
        for _ in 0..<Self.searchedDays {
            let dayStart = days.start(of: moment)
            guard let dayEnd = days.start(after: dayStart) else { return nil }
            if matchesDay(of: dayStart) {
                while moment < dayEnd {
                    if fires(at: moment) { return moment }
                    moment += Self.minute
                }
            }
            moment = dayEnd
        }
        return nil
    }

    private func wholeMinute(of date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 / Self.minute).rounded(.down) * Self.minute)
    }

    private func matchesDay(of date: Date) -> Bool {
        guard let parts = days.parts(of: date) else { return false }
        return cron.matchesDay(month: parts.month, day: parts.day, weekday: parts.weekday - 1)
    }

    private func fires(at moment: Date) -> Bool {
        let offset = timeZone.secondsFromGMT(for: moment)
        let wallMinute = wrapped(Int((moment.timeIntervalSince1970 / Self.minute).rounded(.down)) + offset / 60)
        let matches = cron.matchesTime(minuteOfDay: wallMinute)
        guard cron.hasFixedTime else { return matches }
        if matches { return !repeatsEarlierMinute(moment, offset: offset) }
        let jump = (offset - timeZone.secondsFromGMT(for: moment - Self.minute)) / 60
        guard jump > 0 else { return false }
        return (1...jump).contains { cron.matchesTime(minuteOfDay: wrapped(wallMinute - $0)) }
    }

    // After the clock went back, the wall time at `moment` was already shown `shift` seconds earlier.
    private func repeatsEarlierMinute(_ moment: Date, offset: Int) -> Bool {
        let oldOffset = timeZone.secondsFromGMT(for: moment - Self.beforeAnyChange)
        let shift = oldOffset - offset
        guard shift > 0 else { return false }
        return timeZone.secondsFromGMT(for: moment - TimeInterval(shift)) == oldOffset
    }

    private func wrapped(_ minute: Int) -> Int {
        ((minute % Self.minutesInDay) + Self.minutesInDay) % Self.minutesInDay
    }
}

/// The days of a zone's clock: where each starts, and its month, day and weekday.
///
/// A system zone's calendar knows them; a table of offsets has no calendar of its own, so its days are GMT days
/// shifted by the offset of the moment.
private struct FiringDays {
    private static let hour: TimeInterval = 3600
    private let calendar: Calendar
    /// The table, `nil` for a system zone, whose calendar is `calendar`.
    private let table: (any FiringZone)?

    init(calendar: Calendar, zone: any FiringZone) {
        var calendar = calendar
        if let system = zone as? TimeZone {
            calendar.timeZone = system
            table = nil
        } else {
            calendar.timeZone = .gmt
            table = zone
        }
        self.calendar = calendar
    }

    /// The first moment of the day of `moment`.
    func start(of moment: Date) -> Date {
        guard let table else { return calendar.startOfDay(for: moment) }
        let offset = TimeInterval(table.secondsFromGMT(for: moment))
        let wallStart = calendar.startOfDay(for: moment + offset)
        // The offset at midnight may differ from the one at `moment`: a clock change between them.
        let guess = wallStart - offset
        return wallStart - TimeInterval(table.secondsFromGMT(for: guess))
    }

    /// The first moment of the day after the one starting at `dayStart`.
    func start(after dayStart: Date) -> Date? {
        guard table != nil else {
            return calendar.date(byAdding: .day, value: 1, to: dayStart).map(calendar.startOfDay(for:))
        }
        // A day has 23 to 25 hours: 26 hours on is in the next one.
        return start(of: dayStart + 26 * Self.hour)
    }

    /// The month, day and weekday (1 for Sunday) of a day.
    struct Parts {
        var month: Int
        var day: Int
        var weekday: Int
    }

    /// The month, day and weekday of the day starting at `dayStart`.
    func parts(of dayStart: Date) -> Parts? {
        // Noon is on the day whatever the clock did at its start.
        let moment = table.map { dayStart + 12 * Self.hour + TimeInterval($0.secondsFromGMT(for: dayStart)) }
        let parts = calendar.dateComponents([.month, .day, .weekday], from: moment ?? dayStart)
        guard let month = parts.month, let day = parts.day, let weekday = parts.weekday else { return nil }
        return Parts(month: month, day: day, weekday: weekday)
    }
}
