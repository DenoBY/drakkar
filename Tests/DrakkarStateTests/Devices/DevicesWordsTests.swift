import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarState

@MainActor
struct DevicesWordsTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
    /// 2026-12-28 15:00.
    private let now = Date(timeIntervalSince1970: 1_798_470_000)

    private func device(isConnected: Bool = false, seen: TimeInterval?) -> PairedDevice {
        PairedDevice(
            id: "one",
            name: "iPhone 17",
            kind: .iPhone,
            addedAt: Timestamp(now.addingTimeInterval(-90)),
            isConnected: isConnected,
            lastSeen: seen.map { Timestamp(now.addingTimeInterval(-$0)) }
        )
    }

    @Test(
        arguments: [
            (0, "just now"), (59, "just now"), (60, "1 min ago"), (3599, "59 min ago"), (3600, "today 14:00"),
            (15 * 3600 + 60, "yesterday 23:59"), (25 * 24 * 3600, "Dec 3"), (380 * 24 * 3600, "Dec 13, 2025"),
        ] as [(TimeInterval, String)]
    )
    func lastSeen(_ seconds: TimeInterval, _ words: String) {
        #expect(DevicesWords.line(device(seen: seconds), now: now, calendar: calendar) == "Last seen \(words)")
    }

    @Test(
        arguments: [
            ("iPad Pro (11-inch) (3rd generation)", "iPad Pro 11-inch"),
            ("iPad Pro (12.9-inch) (6th generation)", "iPad Pro 12.9-inch"), ("iPad (10th generation)", "iPad"),
            ("iPad Air 11-inch (M3)", "iPad Air 11-inch (M3)"), ("iPhone 17", "iPhone 17"), ("", "iPad"),
        ]
    )
    func modelIsNamedWithoutItsGeneration(_ model: String, _ name: String) {
        #expect(DevicesWords.name(model, kind: .iPad) == name)
    }

    @Test func connectedAndNeverConnected() {
        #expect(DevicesWords.line(device(isConnected: true, seen: 900), now: now, calendar: calendar) == "Connected")
        #expect(
            DevicesWords.line(device(seen: nil), now: now, calendar: calendar)
                == "Added 1 min ago, not connected yet"
        )
    }

    nonisolated private static func removed(isRelayTold: Bool, untold servers: String...) -> LeavingDevice {
        LeavingDevice(
            id: "one",
            name: "iPhone 17",
            kind: .iPhone,
            removedAt: Timestamp(rawValue: 0),
            isRelayTold: isRelayTold,
            untoldServers: servers
        )
    }

    @Test(arguments: [
        (removed(isRelayTold: false), "Removed here. Drakkar finishes once this Mac is online."),
        (
            removed(isRelayTold: false, untold: "dev-1", "dev-2", "dev-3"),
            "Removed here, but it can still reach dev-1, dev-2, and dev-3 until this Mac is online."
        ),
        (removed(isRelayTold: true, untold: "dev-1"), "Can't connect any more. dev-1 forgets it once it is back."),
        (
            removed(isRelayTold: true, untold: "dev-1", "dev-2"),
            "Can't connect any more. dev-1 and dev-2 forget it once they are back."
        ),
        (removed(isRelayTold: true), "Can't connect any more. Its servers forget it once they are back."),
    ])
    func removedHereAndNotEverywhere(_ device: LeavingDevice, _ words: String) {
        #expect(DevicesWords.line(device) == words)
    }

    @Test(arguments: [(272.0, "4:32"), (271.2, "4:32"), (300, "5:00"), (9, "0:09"), (0, "0:00"), (-5, "0:00")])
    func timeLeft(_ seconds: TimeInterval, _ words: String) {
        #expect(DevicesWords.expires(now.addingTimeInterval(seconds), now: now) == "Expires in \(words)")
    }

    @Test func deviceWithoutANameGoesByItsKind() {
        #expect(DevicesWords.name("", kind: .iPad) == "iPad")
        #expect(DevicesWords.name("", kind: DeviceKind(rawValue: "Vision")) == "Device")
        #expect(DevicesWords.name("Old iPhone", kind: .iPhone) == "Old iPhone")
        #expect(DevicesWords.connectTitle(DeviceKind(rawValue: "Vision")) == "Connect this device?")
        #expect(DevicesWords.removeTitle(.iPad) == "Remove iPad?")
    }

    @Test func theAddressToGetTheAppAtOpensItsPage() {
        #expect(DevicesWords.installPage?.absoluteString == "https://drakkar.run/mobile")
    }
}
