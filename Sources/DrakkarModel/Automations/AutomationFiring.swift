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
    ///   - timeZone: The zone whose clock the schedule reads.
    /// - Returns: What to do now.
    package func firing(
        since: Date,
        now: Date,
        within window: Duration,
        calendar: Calendar,
        timeZone: TimeZone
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
    package func nextFiring(after date: Date, calendar: Calendar, timeZone: TimeZone) -> Date? {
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
    private let calendar: Calendar
    private let timeZone: TimeZone

    init(cron: AutomationCron, calendar: Calendar, timeZone: TimeZone) {
        self.cron = cron
        self.timeZone = timeZone
        var calendar = calendar
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    func latest(after since: Date, upTo now: Date) -> Date? {
        var moment = wholeMinute(of: now)
        for _ in 0..<Self.searchedDays {
            let dayStart = calendar.startOfDay(for: moment)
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
            let dayStart = calendar.startOfDay(for: moment)
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
            let dayEnd = calendar.startOfDay(for: tomorrow)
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
        let parts = calendar.dateComponents([.month, .day, .weekday], from: date)
        guard let month = parts.month, let day = parts.day, let weekday = parts.weekday else { return false }
        return cron.matchesDay(month: month, day: day, weekday: weekday - 1)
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
