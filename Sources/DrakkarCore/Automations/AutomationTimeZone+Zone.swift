import DrakkarModel
import Foundation

extension AutomationTimeZone {
    /// The zone `zone` from `start` on: its offset then and each change in the next `days` days, as this Mac's time
    /// zone database tells them.
    package init(_ zone: TimeZone, from start: Date, days: Int = coveredDays) {
        let end = start.addingTimeInterval(TimeInterval(days) * 86_400)
        var changes: [Change] = []
        var moment = start
        while let next = zone.nextDaylightSavingTimeTransition(after: moment), next < end, next > moment {
            changes.append(Change(at: next, offset: zone.secondsFromGMT(for: next)))
            moment = next
        }
        self.init(identifier: zone.identifier, offset: zone.secondsFromGMT(for: start), changes: changes)
    }
}
