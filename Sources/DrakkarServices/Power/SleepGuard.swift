import Foundation
import Synchronization

/// Keeps the Mac from sleeping on its own while held; when to hold it is decided by the caller.
package protocol SleepGuard: Sendable {
    /// Pauses idle system sleep until `release()`; holding again does nothing.
    func hold()

    /// Lets the Mac sleep again; releasing when not held does nothing.
    func release()
}

/// Holds a `ProcessInfo` activity that disables idle system sleep.
///
/// Only system sleep is paused: the display still turns off, and closing the lid still sleeps.
package final class SystemSleepGuard: SleepGuard {
    private let reason: String
    private let activity = Mutex<(any NSObjectProtocol)?>(nil)

    /// - Parameter reason: What `pmset -g assertions` shows as the assertion's name.
    package init(reason: String = "Agents are working") {
        self.reason = reason
    }

    package func hold() {
        activity.withLock { activity in
            guard activity == nil else { return }
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: reason)
        }
    }

    package func release() {
        activity.withLock { activity in
            guard let held = activity else { return }
            ProcessInfo.processInfo.endActivity(held)
            activity = nil
        }
    }

    deinit {
        release()
    }
}
