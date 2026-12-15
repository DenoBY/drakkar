/// When a child process that crashed starts again by itself, one policy for all of them, as vscode-languageclient
/// does it for its servers: the pause doubles from the first crash, and the ``limit``th crash within ``window`` ends
/// the attempts until the user starts it.
package enum RestartPolicy {
    /// How long a crash counts.
    package static let window: Duration = .seconds(180)
    /// Crashes within ``window`` that end the attempts.
    package static let limit = 5

    /// Recent crashes of each process, by `Key`.
    package struct Crashes<Key: Hashable & Sendable>: Sendable {
        private var times: [Key: [ContinuousClock.Instant]] = [:]

        package init() {}

        /// Records a crash of the process `key` at `now`.
        ///
        /// - Parameters:
        ///   - key: The process that crashed.
        ///   - now: When it crashed.
        ///   - firstPause: The pause after the first crash; each later one in the window doubles it.
        /// - Returns: How long to wait before starting it again; `nil` once it crashed ``RestartPolicy/limit`` times
        ///   within ``RestartPolicy/window``.
        package mutating func record(_ key: Key, at now: ContinuousClock.Instant, firstPause: Duration) -> Duration? {
            var recent = (times[key] ?? []).filter { now - $0 < RestartPolicy.window }
            recent.append(now)
            times[key] = recent
            guard recent.count < RestartPolicy.limit else { return nil }
            return firstPause * (1 << (recent.count - 1))
        }

        /// Forgets the crashes of `key`, as when the user starts it again.
        package mutating func reset(_ key: Key) {
            times[key] = nil
        }
    }
}
