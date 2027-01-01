#if DEBUG
import AppKit
import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarState
import DrakkarUI
import Foundation

final class SettingsDevicesStage {
    struct Scanned {
        let phone: PhoneStandIn
        let link: String
        let answer: Task<Result<PairedMac, PhonePairing.End>, any Error>

        func requireEnd(_ end: PhonePairing.End, _ s: ScenarioContext) async throws {
            var got: Result<PairedMac, PhonePairing.End>?
            try await s.step("Look at the phone") {
                got = try await answer.value
            } expect: {
                try s.check(got == .failure(end), "“\(end)” on the phone", got: "\(String(describing: got))")
            }
        }
    }

    struct Paired {
        let phone: PhoneStandIn
        let mac: PairedMac
        let link: String
    }

    let s: ScenarioContext
    let relay: ScenarioRelay
    let projectWindow: NSWindow
    let window: NSWindow
    private var call: (connection: PhoneRelayConnection, client: HostClient)?

    init(s: ScenarioContext, relay: ScenarioRelay, projectWindow: NSWindow, window: NSWindow) {
        self.s = s
        self.relay = relay
        self.projectWindow = projectWindow
        self.window = window
    }

    // MARK: - The page

    func press(_ button: String) throws {
        try s.user.press(try s.ui.accessibleButton(button, in: window))
    }

    func shows(_ text: String) -> Bool { s.ui.showsText(text, in: window) }

    func requireText(_ text: String) throws {
        try s.check(shows(text), "“\(text)”", got: "none; \(s.ui.buttonSummary(in: window))")
    }

    func requireLine(_ line: String, of device: String) throws {
        let row = s.ui.accessibleElements(in: window).map(\.name).filter { $0.hasPrefix(device) }
        try s.check(row.contains { $0.hasSuffix(line) }, "“\(device)” with “\(line)”", got: "\(row)")
    }

    func requireCode() throws {
        try requireText("QR code")
        try s.check(s.ui.showsText(startingWith: "Expires in ", in: window), "its time", got: "none")
        // What VoiceOver reads must not give the code away.
        let read = s.ui.accessibleElements(in: window).map(\.name)
        try s.check(!read.contains { $0.contains("/pair") }, "no link to read", got: "the link")
        _ = try scannedLink()
    }

    func newCode() async throws {
        try await s.step("Click New code") {
            try press("New code")
        } expect: {
            try requireCode()
        }
    }

    func addDevice() async throws {
        try await s.step("Click Add device…") {
            try press("Add device…")
        } expect: {
            try requireCode()
            try requireText("Pair a device")
        }
    }

    // MARK: - A phone

    private func scannedLink() throws -> String {
        let drawing = try s.found(Harnesses.drawing(of: window).flatMap(CIImage.init(data:)), "the window's drawing")
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        let codes = detector?.features(in: drawing).compactMap { ($0 as? CIQRCodeFeature)?.messageString } ?? []
        // The link itself is a secret, in a report too.
        return try s.found(codes.first { $0.contains("/pair#") }, "a code a camera reads", got: "\(codes.count) codes")
    }

    func scan(asking word: String, as kind: DeviceKind = .iPhone, model: String = "iPhone 17") async throws -> Scanned {
        let address = RelayAddress.drakkar
        let network = relay.network
        let phone = try PhoneStandIn(kind: kind, model: model, address: address.host) { room in
            try await network.open(address, room: room, through: nil)
        }
        var scanned: Scanned?
        try await s.step("Scan the code with an \(kind.word)") {
            let link = try scannedLink()
            scanned = Scanned(phone: phone, link: link, answer: Task { try await phone.pair(with: link) })
        } expect: {
            try requireText("Connect this \(word)?")
            let digits = try s.found(phone.code, "the digits on the phone")
            try requireText(digits.map(String.init).joined(separator: " "))
            try s.check(!shows("QR code"), "the code gone", got: "still there")
        }
        return try s.found(scanned, "the phone")
    }

    func connect(_ scanned: Scanned, expecting names: [String]) async throws -> PairedMac {
        var mac: PairedMac?
        try await s.step("Click Connect") {
            try press("Connect")
            mac = try await scanned.answer.value.get()
        } expect: {
            for name in names { _ = try s.ui.accessibleButton("Remove \(name)", in: window) }
            try s.check(!s.ui.showsText(startingWith: "Connect this", in: window), "no question", got: "still there")
        }
        return try s.found(mac, "the Mac on the phone")
    }

    func call(_ paired: Paired) async throws {
        let connection = try await paired.phone.enter(paired.mac)
        call = (connection, try await paired.phone.call(paired.mac, paired.link, on: connection))
    }

    func requireCutOff(_ paired: Paired) async throws {
        let connection = try s.found(call?.connection, "the call of the phone")
        var end: RelayEnd?
        try await s.step("Look at the iPhone") {
            end = await connection.ended()
        } expect: {
            try s.check(end == .refused(.closed), "the pair closed for good", got: "\(String(describing: end))")
        }
    }

    // MARK: - The relay

    func requireNoCodeOnTheRelay() async throws {
        try await s.step("Look at the relay") {
        } expect: {
            let open = relay.openCodes.count
            try s.check(open == 0, "every code over", got: "\(open) open")
        }
    }
}
#endif
