/// The receiving side of credits: when to confirm processed DATA bytes.
///
/// Bytes count as processed once their consumer is done with them (a terminal parsed them, a
/// helper wrote them out), not when they are read: otherwise a slow consumer never slows the
/// sender. A CREDIT goes out once `threshold` bytes wait for one, and the rest goes with the
/// next timer flush: a tail smaller than the threshold would otherwise never be confirmed.
package struct CreditReporter: Sendable {
    /// At most a quarter of the smallest window, so the sender never stalls on a full window
    /// waiting for a CREDIT that is not due yet.
    package static let defaultThreshold = 16 * 1024

    package let threshold: Int
    /// Counted bytes processed so far.
    package private(set) var consumed: UInt64 = 0
    private var reported: UInt64 = 0

    package init(threshold: Int = CreditReporter.defaultThreshold) {
        self.threshold = threshold
    }

    /// Whether processed bytes wait for a CREDIT.
    package var hasUnreported: Bool { consumed > reported }

    /// Records processed bytes.
    ///
    /// - Parameter byteCount: Counted bytes the consumer is done with.
    /// - Returns: The CREDIT to send now, or `nil` while fewer than `threshold` bytes wait.
    package mutating func consume(_ byteCount: Int) -> Credit? {
        consumed += UInt64(byteCount)
        return consumed - reported >= UInt64(threshold) ? flush() : nil
    }

    /// Confirms whatever waits, on the timer.
    ///
    /// - Returns: The CREDIT, or `nil` when nothing waits.
    package mutating func flush() -> Credit? {
        guard hasUnreported else { return nil }
        reported = consumed
        return Credit(consumed: consumed)
    }
}
