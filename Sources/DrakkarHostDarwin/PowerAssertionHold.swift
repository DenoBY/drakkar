import DrakkarHost
import Foundation
import IOKit.pwr_mgt
import Synchronization

/// Keeps a Mac from sleeping on its own with a power assertion that prevents idle system sleep.
///
/// It is the assertion `idleSystemSleepDisabled` of `ProcessInfo` takes: it holds on battery too, while the display
/// still turns off and the screen still locks.
///
/// macOS releases the assertion when the process ends, so a crashed app never keeps the Mac awake.
package final class PowerAssertionHold: SleepHold {
    private let assertion = Mutex<IOPMAssertionID?>(nil)
    private let log: @Sendable (String) -> Void

    /// Creates a hold that holds nothing yet.
    ///
    /// - Parameter log: Where a hold the system refused is told.
    package init(log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.log = log
    }

    deinit {
        release()
    }

    package func hold(reason: String) -> Bool {
        assertion.withLock { assertion in
            if let held = assertion {
                IOPMAssertionSetProperty(held, kIOPMAssertionNameKey as CFString, reason as CFString)
                return true
            }
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
            guard result == kIOReturnSuccess else {
                log("The power assertion was refused: \(result)")
                return false
            }
            assertion = id
            return true
        }
    }

    package func release() {
        assertion.withLock { assertion in
            guard let held = assertion else { return }
            IOPMAssertionRelease(held)
            assertion = nil
        }
    }

    /// True while the assertion is held.
    package var isHeld: Bool {
        assertion.withLock { $0 != nil }
    }
}
