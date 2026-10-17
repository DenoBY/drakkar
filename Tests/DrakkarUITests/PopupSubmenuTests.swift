import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Menu with a submenu")
struct PopupSubmenuTests {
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

    private func key(_ code: UInt16, _ characters: String = "") throws -> NSEvent {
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

    @Test("Move to group opens beside its menu, which stays; Esc and ← close only the submenu; a pick closes both")
    func cascade() throws {
        var picked: [String] = []
        var children: [PopupMenu] = []
        var move = MenuItem("Move to group")
        move.submenu = {
            let child = PopupMenu([.item(MenuItem("Work") { picked.append("Work") })], width: 190)
            children.append(child)
            return child
        }
        let parent = PopupMenu([.item(move), .item(MenuItem("Rename…") { picked.append("Rename") })], width: 210)
        parent.show(in: window, anchor: nil, placement: .at(NSPoint(x: 600, y: 200)))
        parent.keyDown(with: try key(125))
        parent.keyDown(with: try key(124))
        let first = try #require(children.last)
        #expect(first.superview != nil && parent.superview != nil)
        #expect(first.frame.maxX <= parent.frame.minX)
        first.keyDown(with: try key(53, "\u{1b}"))
        #expect(first.superview == nil && parent.superview != nil)
        parent.keyDown(with: try key(36, "\r"))
        let second = try #require(children.last)
        #expect(second !== first && second.superview != nil)
        second.keyDown(with: try key(123))
        #expect(second.superview == nil && parent.superview != nil)
        parent.keyDown(with: try key(36, "\r"))
        let third = try #require(children.last)
        third.keyDown(with: try key(36, "\r"))
        #expect(picked == ["Work"])
        #expect(third.superview == nil && parent.superview == nil)
    }
}
