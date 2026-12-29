import AppKit
import DrakkarState
import DrakkarTestSupport
import SwiftUI
import Testing

@testable import DrakkarUI

/// The machines whose setup card asked to close, in turn.
@MainActor
private final class Closes: MachineSetupOpeningDelegate, MachineSetupDelegate {
    var machines: [String] = []

    func close(_ opening: MachineSetupOpening) { machines.append(opening.machine) }
    func retry(_ opening: MachineSetupOpening) {}
    func setupClosed(_ setup: MachineSetupModel) { machines.append(setup.machine) }
    func setupCancelled(_ setup: MachineSetupModel) {}
    func setup(_ setup: MachineSetupModel, opensInTab command: String) {}
    func setupPicksAnotherProject(_ setup: MachineSetupModel) {}
}

/// Esc closes the setup card from any step, while it loads, and while a field of it has the keyboard.
@MainActor
struct MachineCardEscapeTests {
    private let setting = QuietSetting()
    private let closes = Closes()
    private let window: NSWindow = {
        let window = OffscreenWindow(size: NSSize(width: 1100, height: 900))
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 1100, height: 900))
        return window
    }()

    /// The setup at Git access, with its Name and Email fields.
    private func gitStep() -> MachineSetupModel {
        let model = MachineSetupModel(
            machine: "dev-4",
            subtitle: "deploy@dev-4",
            requirements: [ServerRequirement(.system, .met, title: "Linux x86_64")],
            agents: [.claude],
            setting: setting
        )
        model.installItems = [
            InstallItem("Install Drakkar on the server", detail: "0.1.0", progress: .done),
            InstallItem("Install Claude Code", progress: .done, agent: .claude),
        ]
        model.serverKey = "ssh-ed25519 AAAA drakkar@dev-4"
        model.hostings = [GitHosting(host: "github.com", projects: ["drakkar"])]
        model.commitName = "Me"
        model.confirm()
        model.confirm()
        model.signedIn(.claude, AgentSignedIn(account: "me@example.com", method: .account))
        model.confirm()
        return model
    }

    /// Presses Esc in the window, as the keyboard does: through the app, which hands it to the window's first responder.
    private func pressEscape() throws {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}",
                isARepeat: false,
                keyCode: 53
            )
        )
        NSApplication.shared.sendEvent(event)
    }

    private func textFields(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { subview -> [NSTextField] in
            let own = (subview as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []
            return own + textFields(in: subview)
        }
    }

    @Test func escClosesTheCardWhileItLoads() throws {
        let opening = MachineSetupOpening(machine: "dev-4", subtitle: "deploy@dev-4", delegate: closes)
        let card = MachineCard.setup(opening)
        card.show(in: window)
        defer { card.close() }
        try pressEscape()
        #expect(closes.machines == ["dev-4"])
    }

    @Test func escClosesTheSetupOnceItCameAndWhileAFieldHasTheKeyboard() async throws {
        let opening = MachineSetupOpening(machine: "dev-4", subtitle: "deploy@dev-4", delegate: closes)
        let card = MachineCard.setup(opening)
        card.show(in: window)
        defer { card.close() }
        let model = gitStep()
        #expect(model.step == .git)
        model.delegate = closes
        opening.loaded(model)
        let host = try #require(OverlayHost.of(window))
        let surface = try #require(host.subviews.compactMap { $0 as? Surface }.last)
        let fields = await eventuallyRead {
            surface.layoutSubtreeIfNeeded()
            let fields = textFields(in: surface)
            return fields.count >= 2 ? fields : nil
        }
        try pressEscape()
        #expect(closes.machines.count == 1)

        let name = try #require(fields?.first { $0.stringValue == "Me" })
        #expect(window.makeFirstResponder(name))
        try pressEscape()
        #expect(closes.machines.count == 2)
    }

    @Test func escClosesTheCardWhileAViewUnderItHasTheKeyboard() throws {
        let under = NSTextField(frame: NSRect(x: 20, y: 20, width: 200, height: 24))
        try #require(window.contentView).addSubview(under, positioned: .below, relativeTo: nil)
        let opening = MachineSetupOpening(machine: "dev-4", subtitle: "deploy@dev-4", delegate: closes)
        let card = MachineCard.setup(opening)
        card.show(in: window)
        defer { card.close() }
        #expect(window.makeFirstResponder(under))
        try pressEscape()
        #expect(closes.machines == ["dev-4"])
    }

    @Test func escGoesToTheCardOnTopOnly() throws {
        let lower = MachineSetupOpening(machine: "dev-4", subtitle: "deploy@dev-4", delegate: closes)
        let upper = MachineSetupOpening(machine: "dev-5", subtitle: "deploy@dev-5", delegate: closes)
        let lowerCard = MachineCard.setup(lower)
        let upperCard = MachineCard.setup(upper)
        lowerCard.show(in: window)
        upperCard.show(in: window)
        defer { lowerCard.close() }
        try pressEscape()
        #expect(closes.machines == ["dev-5"])
        upperCard.close()
        try pressEscape()
        #expect(closes.machines == ["dev-5", "dev-4"])
    }
}
