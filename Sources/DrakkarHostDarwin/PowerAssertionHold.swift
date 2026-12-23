import DrakkarModel
import Foundation
import IOKit.pwr_mgt
import Synchronization

/// Keeps a Mac from sleeping on its own with a power assertion, which holds on battery too.
///
/// macOS releases the assertion when the process ends, so a crashed app never keeps the Mac awake.
package final class PowerAssertionHold: SleepHold {
    package enum Kept: Sendable {
        /// Prevents idle system sleep: the display still turns off and the screen still locks.
        case mac
        /// Prevents idle display sleep, and with it the screen saver, the lock and the Mac's own sleep.
        case screen

        fileprivate var assertionType: String {
            switch self {
            case .mac: kIOPMAssertionTypePreventUserIdleSystemSleep
            case .screen: kIOPMAssertionTypePreventUserIdleDisplaySleep
            }
        }
    }

    private let assertion = Mutex<IOPMAssertionID?>(nil)
    private let assertions: PowerAssertions
    private let log: @Sendable (String) -> Void

    /// Creates a hold that holds nothing yet.
    ///
    /// - Parameters:
    ///   - kept: What stays awake.
    ///   - log: Where a hold the system refused is told.
    package convenience init(keeping kept: Kept = .mac, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.init(assertions: .system(keeping: kept), log: log)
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
    /// Takes an assertion named `reason` into `id`.
    var create: @Sendable (_ reason: String, _ id: inout IOPMAssertionID) -> IOReturn
    /// Names the held assertion `reason`.
    var rename: @Sendable (_ id: IOPMAssertionID, _ reason: String) -> Void
    /// Releases the held assertion.
    var release: @Sendable (_ id: IOPMAssertionID) -> Void

    /// This Mac's power assertions.
    static func system(keeping kept: PowerAssertionHold.Kept) -> PowerAssertions {
        PowerAssertions(
            create: { reason, id in
                IOPMAssertionCreateWithName(
                    kept.assertionType as CFString,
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
}
