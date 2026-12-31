import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation

@testable import DrakkarHost
@testable import DrakkarState

extension Harness {
    func tell(_ devices: [PairedDevice]) async -> Bool {
        guard let engine = hooks.engine.withLock({ $0 }) else { return false }
        return await eventually {
            await engine.isolated { $0.publish(.devices(DevicesState(devices: devices)), key: "") }
            return devices.isEmpty ? store.devices.isKnownToHaveNone : store.devices.hasDevices
        }
    }
}

extension PairedDevice {
    static let iPhone = PairedDevice(
        id: "one",
        name: "iPhone",
        kind: .iPhone,
        addedAt: Timestamp(rawValue: 0),
        isConnected: false,
        lastSeen: nil
    )
}
