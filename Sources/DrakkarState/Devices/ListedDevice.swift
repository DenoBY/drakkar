import DrakkarProtocol
import Foundation

package struct ListedDevice: Identifiable, Hashable, Sendable {
    private enum Standing: Hashable, Sendable {
        case paired(PairedDevice)
        case leaving(LeavingDevice)
    }

    package let id: String
    package let name: String
    package let kind: DeviceKind
    private let standing: Standing

    init(_ device: PairedDevice) {
        (id, kind, standing) = (device.id, device.kind, .paired(device))
        name = DevicesWords.name(device.name, kind: device.kind)
    }

    init(_ device: LeavingDevice) {
        (id, kind, standing) = (device.id, device.kind, .leaving(device))
        name = DevicesWords.name(device.name, kind: device.kind)
    }

    package var isTablet: Bool { kind == .iPad }

    package var canBeRemoved: Bool {
        if case .paired = standing { true } else { false }
    }

    package func line(now: Date) -> String {
        switch standing {
        case .paired(let device): DevicesWords.line(device, now: now)
        case .leaving(let device): DevicesWords.line(device)
        }
    }
}
