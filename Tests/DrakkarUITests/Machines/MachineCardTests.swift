import AppKit
import DrakkarTestSupport
import SwiftUI
import Testing

@testable import DrakkarUI

@MainActor
private final class SilentConnector: ServerConnecting {
    func connect(to target: ConnectTarget) {}
    func trustHostKey() {}
    func answer(_ secret: String) {}
    func addKey(password: String) {}
    func useAnotherKey() {}
    func checkPublicKey() {}
    func cancel() {}
}

@MainActor
private final class QuietSetting: MachineSetting {
    func fix(_ requirement: ServerRequirement.Kind, sudoPassword: String) {}
    func checkAgain() {}
    func install() {}
    func prepareSignIn(_ method: ClaudeSignInMethod?) {}
    func signIn(_ method: ClaudeSignInMethod, secret: String) {}
    func keepSync(instructions: Bool, connections: Bool) {}
    func checkAccess(_ hosting: String) {}
    func setIdentity(name: String, email: String) {}
    func addProject(_ name: String) {}
    func close() {}
}

/// A machine card takes its form's height as the form changes.
@MainActor
struct MachineCardTests {
    @Test func aStageOfConnectAServerTallerThanPickingGrowsTheCard() async throws {
        let window = OffscreenWindow(size: NSSize(width: 1100, height: 800))
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800))
        let connector = SilentConnector()
        let model = ConnectServerModel(hosts: [], connector: connector)
        let card = MachineCard.connectServer(model)
        card.show(in: window)
        defer { card.close() }
        let host = try #require(OverlayHost.of(window))
        let surface = try #require(host.subviews.compactMap { $0 as? Surface }.last)
        let form = try #require(surface.subviews.first)
        func ideal() -> CGFloat {
            NSHostingView(rootView: ConnectServerView(model: model)).fittingSize.height.rounded(.up)
        }
        let picking = ideal()
        #expect(surface.frame.height == picking)

        model.query = "root@box.example.org"
        model.queryChanged()
        model.confirm()
        model.lacksKey()
        model.toggleCommands()
        let connecting = ideal()
        #expect(connecting > picking)
        // A window off every display gets no updates of its own: its layout is what lays the form out again.
        #expect(
            await eventually(looks: 400) {
                form.layoutSubtreeIfNeeded()
                return surface.frame.height == connecting
            }
        )
    }

    @Test func aStepTallerThanTheWindowScrollsItsBodyAndKeepsTheHeaderAndFooterInTheCard() async throws {
        let setting = QuietSetting()
        let model = MachineSetupModel(
            machine: "dev-4",
            subtitle: "deploy@dev-4",
            requirements: [ServerRequirement(.system, .met, title: "Linux x86_64")],
            setting: setting
        )
        model.installItems = [InstallItem("Install Drakkar on the server", detail: "0.1.0", progress: .done)]
        model.serverKey = "ssh-ed25519 AAAA drakkar@dev-4"
        model.hostings = (1...8).map { GitHosting(host: "git\($0).example.org", projects: ["drakkar"]) }
        model.confirm()
        model.confirm()
        model.signedIn(ClaudeSignedIn(account: "me@example.com", method: .account))
        for index in 1...8 { model.accessChecked("git\(index).example.org", .denied("Permission denied (publickey).")) }
        #expect(model.step == .git)
        let natural = NSHostingView(rootView: MachineSetupView(model: model)).fittingSize.height
        let window = OffscreenWindow(size: NSSize(width: 1100, height: 1400))
        window.contentView = FlippedView(frame: NSRect(x: 0, y: 0, width: 1100, height: 1400))
        #expect(natural > 420 && natural < 1400 - DialogMetrics.windowMargin)

        let card = MachineCard.setup(model)
        card.show(in: window)
        defer { card.close() }
        let host = try #require(OverlayHost.of(window))
        let surface = try #require(host.subviews.compactMap { $0 as? Surface }.last)
        #expect(surface.frame.height == natural.rounded(.up))
        // The window shrinks under the card: it follows, centred, its margin kept above and below.
        window.setContentSize(NSSize(width: 1100, height: 420))
        #expect(host.bounds.height == 420)
        let tallest = 420 - DialogMetrics.windowMargin
        #expect(surface.frame.height == tallest)
        #expect(surface.frame.minY == DialogMetrics.windowMargin / 2)
        // The form gives way at its body: as tall as the card, its footer the card's last line.
        var laidOut: CGFloat = 0
        let form = NSHostingView(
            rootView: MachineSetupView(model: model)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { laidOut = $0 }
                .frame(maxHeight: .infinity, alignment: .top)
        )
        form.frame = NSRect(x: 0, y: 0, width: MachineSetupMetrics.width, height: tallest)
        #expect(
            await eventually(looks: 400) {
                form.layoutSubtreeIfNeeded()
                return laidOut == tallest
            }
        )
    }
}
