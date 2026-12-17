#if DEBUG
import Foundation

/// Waiting for a condition with a deadline, as a scenario step waits for what its action leads to.
package enum ScenarioWait {
    /// Runs `check` until it returns without throwing or `limit` runs out.
    ///
    /// `check` runs at once and then every `interval`; it runs on the caller's actor, so it may read
    /// main-actor state.
    ///
    /// - Parameters:
    ///   - limit: How long to keep trying, counted from the first try.
    ///   - interval: The pause between tries.
    ///   - check: Throws while the condition does not hold, with what it found.
    /// - Returns: `nil` once `check` passed, else the error of its last try; the last try runs at or
    ///   after the deadline, so a condition that holds by then always passes.
    nonisolated(nonsending) package static func until(
        within limit: Duration,
        every interval: Duration = .milliseconds(100),
        _ check: () async throws -> Void
    ) async -> (any Error)? {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while true {
            let finalTry = clock.now >= deadline
            do {
                try await check()
                return nil
            } catch {
                if finalTry || Task.isCancelled { return error }
            }
            // The pause never runs past the deadline: the final try comes right at it.
            let pause = min(interval, max(.zero, deadline - clock.now))
            try? await Task.sleep(for: pause)
        }
    }
}

/// A check that did not hold: what a scenario step expected and what it found.
package struct ScenarioCheckFailure: Error, Sendable, Equatable, CustomStringConvertible {
    package var expected: String
    package var actual: String

    package init(expected: String, actual: String) {
        self.expected = expected
        self.actual = actual
    }

    package var description: String {
        "expected \(expected), got \(actual)"
    }

    /// Throws unless `condition` holds.
    ///
    /// - Parameters:
    ///   - condition: What the step expects.
    ///   - expected: It in words, such as `a project window for shop`.
    ///   - actual: What there is instead, read only when the check fails.
    /// - Throws: ``ScenarioCheckFailure`` with both texts.
    package static func require(
        _ condition: Bool,
        _ expected: @autoclosure () -> String,
        got actual: @autoclosure () -> String
    ) throws(ScenarioCheckFailure) {
        guard !condition else { return }
        throw ScenarioCheckFailure(expected: expected(), actual: actual())
    }

    /// Throws unless `actual` equals `expected`.
    ///
    /// - Parameters:
    ///   - actual: The value found.
    ///   - expected: The value the step expects.
    ///   - what: What the value is, such as `the branch of shop`.
    /// - Throws: ``ScenarioCheckFailure`` naming both values.
    package static func requireEqual<Value: Equatable>(
        _ actual: Value,
        _ expected: Value,
        _ what: String
    ) throws(ScenarioCheckFailure) {
        guard actual != expected else { return }
        throw ScenarioCheckFailure(expected: "\(what) to be \(expected)", actual: "\(actual)")
    }
}
#endif
