/// The receiving side of credits: when to confirm processed DATA bytes.
///
/// Bytes count as processed once their consumer is done with them (a terminal parsed them, a
/// helper wrote them out), not when they are read: otherwise a slow consumer never slows the
/// sender. A CREDIT goes out at once when `threshold` bytes wait for one or when none went out for
/// `interval`; the rest goes with the next timer flush, at most `interval` later. So the echo of a
/// typed character is confirmed as soon as it is processed, and a run of small chunks costs about
/// one CREDIT per interval.
package struct CreditReporter: Sendable {
    /// At most a quarter of the smallest window, so the sender never stalls on a full window
    /// waiting for a CREDIT that is not due yet.
    package static let defaultThreshold = 16 * 1024
    /// Short enough that a tail below the threshold never hangs, long enough that small chunks do not
    /// cost a CREDIT each.
    package static let defaultInterval: Duration = .milliseconds(25)

    package let threshold: Int
    /// The least time between two CREDITs below the threshold that do not wait for the timer.
    package let interval: Duration
    /// Counted bytes processed so far.
    package private(set) var consumed: UInt64 = 0
    private var reported: UInt64 = 0
    /// When the last CREDIT went out, `nil` before the first.
    private var reportedAt: Duration?

    package init(
        threshold: Int = CreditReporter.defaultThreshold,
        interval: Duration = CreditReporter.defaultInterval
    ) {
        self.threshold = threshold
        self.interval = interval
    }

    /// Whether processed bytes wait for a CREDIT.
    package var hasUnreported: Bool { consumed > reported }

    /// Records processed bytes.
    ///
    /// - Parameters:
    ///   - byteCount: Counted bytes the consumer is done with.
    ///   - now: The current time.
    /// - Returns: The CREDIT to send now, or `nil` while fewer than `threshold` bytes wait and a CREDIT went out
    ///   within `interval`: the timer flush confirms them.
    package mutating func consume(_ byteCount: Int, at now: Duration) -> Credit? {
        consumed += UInt64(byteCount)
        let isQuiet = reportedAt.map { now - $0 >= interval } ?? true
        return isQuiet || consumed - reported >= UInt64(threshold) ? flush(at: now) : nil
    }

    /// Confirms whatever waits, on the timer.
    ///
    /// - Parameter now: The current time.
    /// - Returns: The CREDIT, or `nil` when nothing waits.
    package mutating func flush(at now: Duration) -> Credit? {
        guard hasUnreported else { return nil }
        reported = consumed
        reportedAt = now
        return Credit(consumed: consumed)
    }
}
