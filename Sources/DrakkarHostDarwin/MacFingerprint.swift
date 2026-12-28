import DrakkarHost
import Foundation
import IOKit

package enum MacFingerprint {
    package static func current() throws(DeviceKeyFailure) -> MachineFingerprint {
        let expert = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { if expert != IO_OBJECT_NULL { IOObjectRelease(expert) } }
        guard expert != IO_OBJECT_NULL,
            let id = IORegistryEntryCreateCFProperty(
                expert,
                kIOPlatformUUIDKey as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String, !id.isEmpty
        else { throw DeviceKeyFailure(sentence: "macOS did not tell which Mac this is.") }
        return MachineFingerprint(ofHardware: id)
    }
}
