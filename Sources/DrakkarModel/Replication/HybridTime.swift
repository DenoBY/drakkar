#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A moment of a hybrid logical clock: wall-clock milliseconds, a counter for writes within one, and the replica
/// that made the write.
///
/// Times order the writes of every machine the same way whatever their clocks say: a replica's next time is past
/// every time it made or saw, so a write made after another was seen orders after it even on a machine whose clock
/// is behind.
package struct HybridTime: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Milliseconds since 1970 (UTC), as far as the replica's clock and the times it saw go.
    package var millis: Int64
    /// Writes within one millisecond, and those made while the clock stood behind a time seen.
    package var counter: Int
    /// The replica that made the write: the last word between two writes of one moment.
    package var node: String

    package init(millis: Int64, counter: Int, node: String) {
        self.millis = millis
        self.counter = counter
        self.node = node
    }

    package static func < (lhs: HybridTime, rhs: HybridTime) -> Bool {
        (lhs.millis, lhs.counter, lhs.node) < (rhs.millis, rhs.counter, rhs.node)
    }

    package var description: String { "\(millis).\(counter)@\(node)" }
}

/// The hybrid logical clock of one replica: it stamps the replica's writes and follows the times it sees.
package struct HybridClock: Codable, Hashable, Sendable {
    /// The replica the clock stamps for.
    package let node: String
    /// The latest moment the clock made or saw, without its node.
    private var millis: Int64 = 0
    private var counter = 0

    /// A clock of the replica `node` that has made and seen nothing.
    package init(node: String) {
        self.node = node
    }

    /// Returns the time of a new write: past every time made or seen, at `now` once the wall clock is past them.
    ///
    /// - Parameter now: The wall clock in milliseconds since 1970.
    /// - Returns: The time, of this clock's replica.
    package mutating func tick(now: Int64) -> HybridTime {
        if now > millis {
            millis = now
            counter = 0
        } else {
            counter += 1
        }
        return HybridTime(millis: millis, counter: counter, node: node)
    }

    /// Follows a time another replica made, so the next write orders after it.
    package mutating func observe(_ time: HybridTime) {
        if (time.millis, time.counter) > (millis, counter) {
            millis = time.millis
            counter = time.counter
        }
    }

    /// Milliseconds since 1970 of `date`, as the clock counts them.
    package static func millis(of date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
    }
}
