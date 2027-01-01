/// A connection that dies of a check is opened again without a pause: the user came back, or the network changed.
///
/// Only soon after the check: dropped later by an update of the relay, it comes back in its turn with all the others.
package struct HurriedReturn: Sendable {
    package static let patience: Duration = .seconds(3)
    private static let closing: Duration = .seconds(2)

    private var checkedAt: ContinuousClock.Instant?

    package init() {}

    package mutating func checked(at now: ContinuousClock.Instant) {
        checkedAt = now
    }

    /// Answers once for a check: the next failure waits as usual.
    package mutating func skipsPause(after end: RelayEnd, at now: ContinuousClock.Instant) -> Bool {
        defer { checkedAt = nil }
        guard end == .lost, let checkedAt else { return false }
        return now - checkedAt <= Self.patience + Self.closing
    }
}
