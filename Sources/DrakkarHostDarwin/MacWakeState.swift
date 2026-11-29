import DrakkarHost
import Foundation
import IOKit.pwr_mgt

/// Tells a Mac's dark wake from a full one by the capabilities the power manager publishes on its root domain.
///
/// In a dark wake, such as Power Nap's maintenance with the lid closed, the system runs without graphics: the
/// capabilities lack `kIOPMSystemCapabilityGraphics` until the user wakes the Mac.
package struct MacWakeState: WakeState {
    /// The root domain's property with the current `kIOPMSystemCapability…` bits.
    private static let capabilitiesKey = "System Capabilities"

    package init() {}

    /// True also when the capabilities can't be read: a run that waits for a wake the Mac can't tell would never start.
    package var isFullyAwake: Bool {
        guard let capabilities = Self.capabilities() else { return true }
        return Self.isFull(capabilities)
    }

    /// Whether `capabilities` are those of a full wake.
    static func isFull(_ capabilities: UInt32) -> Bool {
        capabilities & UInt32(kIOPMSystemCapabilityGraphics) != 0
    }

    /// The capabilities the power manager publishes now, `nil` when it publishes none.
    static func capabilities() -> UInt32? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, capabilitiesKey as CFString, kCFAllocatorDefault, 0)
        return (value?.takeRetainedValue() as? NSNumber)?.uint32Value
    }
}
