#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarState
import DrakkarUI
import Foundation

enum SettingsDevicesScenario {
    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsDevicesPage.swift",
            "Sources/DrakkarUI/Settings/DevicesDialog.swift",
            "Sources/DrakkarUI/Components/QRCodeView.swift",
            "Sources/DrakkarState/Devices/",
            "Sources/DrakkarProtocol/Devices/",
            "Sources/DrakkarHost/Devices/",
            "Sources/DrakkarLink/Pairing/",
            "Sources/Drakkar/MacDeviceKeys.swift",
            "Sources/Drakkar/Debug/ScenarioRelay.swift",
            "Sources/Drakkar/Debug/Scenarios/SettingsDevicesStage.swift",
            "Tests/DrakkarRelayStandIns/",
        ),
        summary:
            "Settings › Devices on a stand-in relay with stand-in phones: without a network the page says so and New code "
            + "shows one; the first iPhone scans it, both show the same digits, Cancel on the iPhone, then on the Mac, "
            + "then Connect puts it in the list, where it connects; an iPad is asked about as an iPad; a code runs out; "
            + "leaving the page and closing the window cancel the code; Remove… cuts the iPhone off at once"
    ) { s in
        let stage = try await stage(s)
        try await firstCode(stage)
        try await cancelledOnBothSides(stage)
        let paired = try await firstDevice(stage)
        try await secondKind(stage)
        try await codeRunsOut(stage)
        try await pageLeft(stage)
        try await removed(paired, stage)
    }

    private static func stage(_ s: ScenarioContext) async throws -> SettingsDevicesStage {
        let relay = try s.found(s.app.relay, "the stand-in relay")
        let repo = try await s.prepare("Make the repository shop") { try await s.disk.makeRepository("shop") }
        let projectWindow = try await s.openProject(repo)
        var settings: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: projectWindow)
        } expect: {
            settings = try s.ui.settingsWindow()
        }
        s.ui.exposeSwiftUIAccessibility()
        return SettingsDevicesStage(
            s: s,
            relay: relay,
            projectWindow: projectWindow,
            window: try s.found(settings, "the Settings window")
        )
    }

    private static func firstCode(_ stage: SettingsDevicesStage) async throws {
        let s = stage.s
        try await s.prepare("The Mac is offline") { stage.relay.network.goDown() }
        try await s.step("Click Devices in the list") {
            try stage.press("Devices")
        } expect: {
            try s.ui.requireSettingsPage("Devices", in: stage.window)
            try stage.requireText("Pair a device")
            try stage.requireText("Drakkar can't reach its relay. Check the network and try again.")
            try s.check(!stage.shows("Add device…"), "no Add device… without devices", got: "the button")
        }
        await s.shot("offline", of: stage.window)
        try await s.prepare("The network comes back, slow") {
            stage.relay.network.comeBack()
            stage.relay.holdConnections()
        }
        try await s.step("Click New code") {
            try stage.press("New code")
        } expect: {
            try stage.requireText("Getting a code…")
            try s.check(!stage.shows("QR code"), "no code yet", got: "one")
        }
        await s.shot("getting-a-code", of: stage.window)
        try await s.step("The relay answers") {
            stage.relay.letConnect()
        } expect: {
            try stage.requireCode()
        }
    }

    private static func cancelledOnBothSides(_ stage: SettingsDevicesStage) async throws {
        let s = stage.s
        let first = try await stage.scan(asking: "iPhone")
        await s.shot("connect-this-iphone", of: stage.window)
        try await s.step("Tap Cancel on the iPhone") {
            await first.phone.cancel()
        } expect: {
            try stage.requireText("Cancelled on the iPhone.")
        }
        try await stage.newCode()
        let second = try await stage.scan(asking: "iPhone")
        try await s.step("Click Cancel") {
            try stage.press("Cancel")
        } expect: {
            try stage.requireText("Cancelled, not connected.")
        }
        try await second.requireEnd(.cancelledOnMac, s)
        await s.shot("cancelled", of: stage.window)
        try await stage.newCode()
    }

    private static func firstDevice(_ stage: SettingsDevicesStage) async throws -> SettingsDevicesStage.Paired {
        let s = stage.s
        let scanned = try await stage.scan(asking: "iPhone")
        let mac = try await stage.connect(scanned, expecting: ["iPhone 17"])
        try await s.step("Look at the list") {
        } expect: {
            try stage.requireText("Add device…")
            try s.check(!stage.shows("Pair a device"), "the code gone", got: "still there")
        }
        let paired = SettingsDevicesStage.Paired(phone: scanned.phone, mac: mac, link: scanned.link)
        try await s.step("Open Drakkar on the iPhone") {
            try await stage.call(paired)
        } expect: {
            try stage.requireLine("Connected", of: "iPhone 17")
        }
        await s.shot("connected", of: stage.window)
        return paired
    }

    private static func secondKind(_ stage: SettingsDevicesStage) async throws {
        try await stage.addDevice()
        let scanned = try await stage.scan(asking: "iPad", as: .iPad, model: "iPad Pro")
        await stage.s.shot("connect-this-ipad", of: stage.window)
        _ = try await stage.connect(scanned, expecting: ["iPhone 17", "iPad Pro"])
    }

    private static func codeRunsOut(_ stage: SettingsDevicesStage) async throws {
        let s = stage.s
        try await stage.addDevice()
        try await s.step("Five minutes pass") {
            stage.relay.expireCode()
        } expect: {
            try stage.requireText("This code has expired.")
            try stage.requireText("Cancel")
        }
        await s.shot("expired", of: stage.window)
        try await stage.newCode()
        try await s.step("Click Cancel by the title") {
            try stage.press("Cancel")
        } expect: {
            try s.check(!stage.shows("Pair a device"), "the code gone", got: "still there")
            try stage.requireText("Add device…")
        }
        try await stage.requireNoCodeOnTheRelay()
    }

    private static func pageLeft(_ stage: SettingsDevicesStage) async throws {
        let s = stage.s
        try await stage.addDevice()
        try await s.step("Click Machines in the list") {
            try stage.press("Machines")
        } expect: {
            try s.ui.requireSettingsPage("Machines", in: stage.window)
        }
        try await stage.requireNoCodeOnTheRelay()
        try await s.step("Come back to Devices") {
            try stage.press("Devices")
        } expect: {
            try stage.requireText("Add device…")
            try s.check(!stage.shows("Pair a device"), "the list alone", got: "a code")
        }
        try await stage.addDevice()
        try await s.step("Close Settings") {
            stage.window.performClose(nil)
        } expect: {
            try s.check(!stage.window.isVisible, "Settings closed", got: "open")
        }
        try await stage.requireNoCodeOnTheRelay()
        try await s.step("Press ⌘, again") {
            try s.user.press(",", .command, in: stage.projectWindow)
        } expect: {
            try s.check(stage.window.isVisible, "Settings", got: "closed")
            try stage.requireText("Add device…")
        }
    }

    private static func removed(_ paired: SettingsDevicesStage.Paired, _ stage: SettingsDevicesStage) async throws {
        let s = stage.s
        var dialog: DialogView?
        try await s.step("Click Remove… of the iPhone") {
            try stage.press("Remove iPhone 17")
        } expect: {
            dialog = try s.ui.requireDialog("Remove iPhone?", in: stage.window)
        }
        await s.shot("remove", of: stage.window)
        try await s.step("Press Esc") {
            s.user.pressInFocus("\u{1b}", [], in: stage.window)
        } expect: {
            try s.check(dialog?.window == nil, "the question gone", got: "still up")
            try stage.requireLine("Connected", of: "iPhone 17")
        }
        try await s.step("Click Remove… and press ⌘↵") {
            try stage.press("Remove iPhone 17")
            try await s.whenShown("Remove iPhone?", in: stage.window)
            try s.user.press("\r", .command, in: stage.window)
        } expect: {
            _ = try s.ui.accessibleButton("Remove iPad Pro", in: stage.window)
            let left = s.ui.accessibleElements(in: stage.window).map(\.name).filter { $0.contains("iPhone 17") }
            try s.check(left.isEmpty, "the iPhone gone", got: "\(left)")
        }
        try await stage.requireCutOff(paired)
        await s.shot("removed", of: stage.window)
    }
}
#endif
