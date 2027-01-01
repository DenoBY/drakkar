import DrakkarModel
import DrakkarProtocol
import Foundation

package enum DevicesWords {
    package static let lead =
        "See and control your agents from an iPhone or iPad. Everything is encrypted end to end: only your devices "
        + "can read it."
    package static let addDevice = "Add device…"
    package static let removeDevice = "Remove…"
    package static let newCode = "New code"
    package static let pairTitle = "Pair a device"
    package static let install: [(text: String, isStrong: Bool)] = [
        ("Get ", false), ("Drakkar", true), (" for iPhone and iPad at ", false),
    ]
    package static let installAddress = "drakkar.run/mobile"
    package static let installPage = URL(string: "https://\(installAddress)")
    package static let scan = "Open it and scan this code"
    package static let alreadyInstalled = "Already have it? Open Settings › Machines there and tap +"
    package static let preparing = "Getting a code…"
    package static let qrCode = "QR code"
    package static let checkCode =
        "Check that it shows the same code. If it shows another one, click Cancel: somebody else scanned yours."
    package static let full = ErrorText.of(HostError.refused(.tooManyDevices))

    // MARK: - Pairing

    package static func connectTitle(_ kind: DeviceKind) -> String { "Connect this \(kind.word)?" }

    package static func expires(_ date: Date, now: Date) -> String {
        // Whole milliseconds: a double a hair over a whole second would count a second twice.
        "Expires in " + MomentWords.clock(.milliseconds(Int((date.timeIntervalSince(now) * 1000).rounded())))
    }

    static func why(_ end: DevicePairing.End, kind: DeviceKind?) -> String {
        switch end {
        case .cancelled: "Cancelled, not connected."
        case .cancelledOnDevice: "Cancelled on the \((kind ?? DeviceKind(rawValue: "")).word)."
        case .expired: "This code has expired."
        }
    }

    // MARK: - The list

    static func name(_ name: String, kind: DeviceKind) -> String {
        guard name.isEmpty else { return shortModel(name) }
        return [.iPhone, .iPad].contains(kind) ? kind.word : "Device"
    }

    private static func shortModel(_ name: String) -> String {
        name.replacing(/\ \(\d+\w+ generation\)/, with: "").replacing(/\(([\d.]+-inch)\)/) { $0.1 }
    }

    static func line(_ device: PairedDevice, now: Date, calendar: Calendar = .current) -> String {
        if device.isConnected { return "Connected" }
        guard let seen = device.lastSeen else {
            return "Added \(ago(device.addedAt.date, now: now, calendar: calendar)), not connected yet"
        }
        return "Last seen \(ago(seen.date, now: now, calendar: calendar))"
    }

    /// A day before yesterday is `Dec 3`, in another year `Dec 3, 2025`.
    private static func ago(_ date: Date, now: Date, calendar: Calendar) -> String {
        MomentWords.ago(date, now: now, calendar: calendar) {
            let day = Date.FormatStyle(
                locale: Locale(identifier: "en_US"),
                calendar: calendar,
                timeZone: calendar.timeZone
            ).month(.abbreviated).day()
            return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? day : day.year())
        }
    }

    static func line(_ device: LeavingDevice) -> String {
        let servers = device.untoldServers.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        guard device.isRelayTold else {
            return device.untoldServers.isEmpty
                ? "Removed here. Drakkar finishes once this Mac is online."
                : "Removed here, but it can still reach \(servers) until this Mac is online."
        }
        return switch device.untoldServers.count {
        case 0: "Can't connect any more. Its servers forget it once they are back."
        case 1: "Can't connect any more. \(servers) forgets it once it is back."
        default: "Can't connect any more. \(servers) forget it once they are back."
        }
    }

    // MARK: - Remove

    package static func removeTitle(_ kind: DeviceKind) -> String { "Remove \(kind.word)?" }
    package static let removeEffect = "It will no longer reach this Mac and its servers."
    package static func removeElsewhere(_ kind: DeviceKind) -> String {
        "Each Mac is paired with it separately. If you have another one, remove the \(kind.word) there too."
    }

    static func removeFailed(_ error: HostError, kind: DeviceKind) -> String {
        guard case .refused(.devicesNotSaved) = error else { return ErrorText.of(error) }
        return "\(ErrorText.of(error)) The \(kind.word) is disconnected, but can come back when Drakkar restarts."
    }
}

package struct DevicesProblem: Hashable, Sendable {
    package let title: String
    package let detail: String?
    package let canRetry: Bool
    /// Nothing is held up: the page tells it and goes on.
    package let isPast: Bool

    init(_ trouble: DevicesTrouble) {
        canRetry = if case .keysRefused = trouble { true } else { false }
        isPast = trouble == .listLost
        switch trouble {
        case .keysRefused(let reason):
            title = ErrorText.of(HostError.refused(.deviceKeysRefused))
            detail = "\(reason) Your devices can't connect until then."
        case .keysLost:
            title = "The keys of the paired devices are gone."
            detail = "They can't connect. Remove them here and pair them again."
        case .fileUnreadable:
            title = ErrorText.of(HostError.refused(.devicesFileUnreadable))
            detail = "Your devices can't connect, and none can be added. Check devices.json, then restart Drakkar."
        case .listLost:
            title = "The list of devices was damaged, so Drakkar started a new one."
            detail = "Pair your devices again."
        case .updateRequired:
            title = ErrorText.of(HostError.refused(.drakkarTooOld))
            detail = nil
        }
    }
}
