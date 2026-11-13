import AppKit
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
        #expect(form.intrinsicContentSize.height.rounded(.up) == picking)

        model.query = "root@box.example.org"
        model.queryChanged()
        model.confirm()
        let connecting = ideal()
        #expect(connecting > picking)
        // What SwiftUI does once its update finds the form's ideal size changed; a window off every display gets no
        // updates of its own.
        form.invalidateIntrinsicContentSize()
        #expect(await eventually(looks: 400) { surface.frame.height == connecting })
    }
}
