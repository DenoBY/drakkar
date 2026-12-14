import AppKit
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Save changes? before a close or a quit", .hangGuard)
struct UnsavedDialogTests {
    @Test("The window closing under the question answers Cancel, so the close or quit that waits for it goes on")
    func closedWindowCancels() async throws {
        let window = OffscreenWindow(size: NSSize(width: 800, height: 600), styleMask: [.titled, .closable])
        let document = EditorDocument(copy: URL(filePath: "/tmp/shop", directoryHint: .isDirectory), path: "cart.swift")
        let asking = Task { await UnsavedDialog.ask(about: [document], in: window) }
        let host = try #require(OverlayHost.of(window))
        #expect(await eventually { host.isPresenting })

        window.close()

        #expect(await asking.value == .cancel)
    }
}
