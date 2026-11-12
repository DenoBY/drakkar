#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A clock whose offset from GMT is known at every moment: the zone a schedule reads its times of day in.
package protocol FiringZone: Sendable {
    /// The offset of the zone's clock at `date`, in seconds.
    func secondsFromGMT(for date: Date) -> Int
}

extension TimeZone: FiringZone {}

/// This Mac's time zone as a server's host keeps it: the host fires the automations there by the Mac's clock.
///
/// A host has no time zone database to resolve a name with, so the Mac sends the offsets themselves: the one now and
/// each change of the next ``coveredDays`` days, again on each connect and when its zone changes. The Mac makes it
/// from its zone (`init(_:from:days:)`, in Core).
package struct AutomationTimeZone: Codable, Hashable, Sendable, FiringZone {
    /// A change of the clock: from `at` on, the offset is `offset` seconds.
    package struct Change: Codable, Hashable, Sendable {
        package var at: Date
        package var offset: Int

        package init(at: Date, offset: Int) {
            self.at = at
            self.offset = offset
        }
    }

    /// How far ahead the Mac tells the changes: past a year, so a Mac away for months still leaves the right ones.
    package static let coveredDays = 400

    /// The zone's name on the Mac, such as `Europe/Minsk`.
    package var identifier: String
    /// The offset before the first change, in seconds.
    package var offset: Int
    /// The changes, earliest first.
    package var changes: [Change]

    package init(identifier: String, offset: Int, changes: [Change] = []) {
        self.identifier = identifier
        self.offset = offset
        self.changes = changes
    }

    package func secondsFromGMT(for date: Date) -> Int {
        changes.last { $0.at <= date }?.offset ?? offset
    }
}
