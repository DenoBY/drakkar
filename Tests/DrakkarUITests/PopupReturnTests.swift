import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Return and digit keys in a menu")
struct PopupReturnTests {
    private let window: NSWindow = {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }()

    private func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
    }

    /// Claude above Shell with Shell selected, as in the "+" menu.
    private func menu(_ picked: @escaping (String) -> Void) -> PopupMenu {
        var claude = MenuItem("Claude") { picked("claude") }
        claude.accessKey = "1"
        var shell = MenuItem("Shell") { picked("shell") }
        shell.accessKey = "2"
        shell.isSelected = true
        let menu = PopupMenu([.item(claude), .item(shell)], width: 260)
        menu.show(in: window, anchor: nil, placement: .at(NSPoint(x: 100, y: 100)))
        return menu
    }

    @Test("↵ with nothing highlighted picks the selected row, not the first")
    func returnPicksSelected() throws {
        var picked: [String] = []
        menu { picked.append($0) }.keyDown(with: try key(36, "\r"))
        #expect(picked == ["shell"])
    }

    @Test("1 picks the first row and 2 the second")
    func digitsPick() throws {
        var picked: [String] = []
        menu { picked.append($0) }.keyDown(with: try key(18, "1"))
        menu { picked.append($0) }.keyDown(with: try key(19, "2"))
        #expect(picked == ["claude", "shell"])
    }
}
