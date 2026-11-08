/// The pauses between reconnect attempts: 1, 2, 4 … 30 seconds.
package struct Backoff: Sendable, Hashable {
    package var first: Duration
    package var longest: Duration

    package init(first: Duration = .seconds(1), longest: Duration = .seconds(30)) {
        self.first = first
        self.longest = longest
    }

    /// The pause before attempt `attempt + 1`.
    ///
    /// - Parameter attempt: Failed attempts so far, from 1.
    /// - Returns: `first` doubled per earlier failure, at most `longest`.
    package func delay(after attempt: Int) -> Duration {
        var delay = first
        for _ in 1..<max(attempt, 1) {
            guard delay < longest else { break }
            delay *= 2
        }
        return min(delay, longest)
    }
}
