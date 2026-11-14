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
    private let assertions: PowerAssertions
    private let log: @Sendable (String) -> Void

    /// Creates a hold that holds nothing yet.
    ///
    /// - Parameter log: Where a hold the system refused is told.
    package convenience init(log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.init(assertions: .system, log: log)
    }

    /// Creates a hold that holds nothing yet and takes its assertions from `assertions`.
    ///
    /// - Parameters:
    ///   - assertions: The calls that take, rename and release an assertion.
    ///   - log: Where a hold the system refused is told.
    init(assertions: PowerAssertions, log: @escaping @Sendable (String) -> Void) {
        self.assertions = assertions
        self.log = log
    }

    deinit {
        release()
    }

    package func hold(reason: String) -> Bool {
        assertion.withLock { assertion in
            if let held = assertion {
                assertions.rename(held, reason)
                return true
            }
            var id = IOPMAssertionID(0)
            let result = assertions.create(reason, &id)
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
            assertions.release(held)
            assertion = nil
        }
    }

    /// True while the assertion is held.
    package var isHeld: Bool {
        assertion.withLock { $0 != nil }
    }
}

/// The IOKit calls of a ``PowerAssertionHold``: the system's, or a test's that holds nothing for real.
struct PowerAssertions: Sendable {
    /// Takes an assertion that prevents idle system sleep, named `reason`, into `id`.
    var create: @Sendable (_ reason: String, _ id: inout IOPMAssertionID) -> IOReturn
    /// Names the held assertion `reason`.
    var rename: @Sendable (_ id: IOPMAssertionID, _ reason: String) -> Void
    /// Releases the held assertion.
    var release: @Sendable (_ id: IOPMAssertionID) -> Void

    /// This Mac's power assertions.
    static let system = PowerAssertions(
        create: { reason, id in
            IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
        },
        rename: { id, reason in
            _ = IOPMAssertionSetProperty(id, kIOPMAssertionNameKey as CFString, reason as CFString)
        },
        release: { id in
            _ = IOPMAssertionRelease(id)
        }
    )
}
