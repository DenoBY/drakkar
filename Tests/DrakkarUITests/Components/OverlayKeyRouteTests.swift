import AppKit
import Testing

@testable import DrakkarUI

private func route(_ modifiers: NSEvent.ModifierFlags, _ key: String, editing: Bool = false) -> OverlayKeyRoute {
    OverlayKeyRoute.of(modifiers: modifiers, key: key, editingText: editing)
}

@Test("Keys without ⌘ or ⌃ stay with the menu: digits, arrows, Esc, ⇧ and ⌥")
func plainKeysStay() {
    #expect(route([], "1") == .keep)
    #expect(route([], "\u{1b}") == .keep)
    #expect(route(.shift, "2") == .keep)
    #expect(route(.option, "1") == .keep)
    #expect(route([.numericPad, .function], "\u{F701}") == .keep)
}

@Test("⌘, ⇧⌘ and ⌃ shortcuts close a menu without a search field and run")
func shortcutsClose() {
    #expect(route(.command, "t") == .closeAndPass)
    #expect(route([.command, .shift], "f") == .closeAndPass)
    #expect(route([.control, .command], "t") == .closeAndPass)
    #expect(route(.control, "c") == .closeAndPass)
    #expect(route(.command, "1") == .closeAndPass)
    // Paste means nothing to a menu without a field.
    #expect(route(.command, "v") == .closeAndPass)
}

@Test("Editing keys stay with a search field; other shortcuts still close the menu")
func searchFieldEditing() {
    for key in ["a", "c", "v", "x", "z"] {
        #expect(route(.command, key, editing: true) == .keep)
    }
    #expect(route([.command, .shift], "Z", editing: true) == .keep)
    #expect(route(.control, "n", editing: true) == .keep)
    #expect(route(.control, "e", editing: true) == .keep)
    #expect(route([.command, .shift], "C", editing: true) == .closeAndPass)
    #expect(route([.command, .option], "c", editing: true) == .closeAndPass)
    #expect(route(.command, "t", editing: true) == .closeAndPass)
    #expect(route(.control, "c", editing: true) == .closeAndPass)
    #expect(route([.control, .command], "a", editing: true) == .closeAndPass)
}

@Test("The key of Close pane closes the menu alone, in its search field too")
func closePaneEndsAtMenu() {
    for editing in [false, true] {
        let route = OverlayKeyRoute.of(modifiers: .command, key: "w", editingText: editing, closesPane: true)
        #expect(route == .close)
    }
}

@MainActor
@Test("Close pane is known by the key it has in the menu, a changed one too")
func closePaneKey() throws {
    let item = NSMenuItem(
        title: "Close Pane",
        action: #selector(ProjectWindowController.closePane(_:)),
        keyEquivalent: "w"
    )
    let menu = NSMenu()
    menu.addItem(item)
    #expect(Keymap.pressesClosePane(try press("w"), in: menu))
    #expect(!Keymap.pressesClosePane(try press("t"), in: menu))
    item.keyEquivalent = "t"
    #expect(Keymap.pressesClosePane(try press("t"), in: menu))
    #expect(!Keymap.pressesClosePane(try press("w"), in: menu))
}

@MainActor
private func press(_ key: String) throws -> NSEvent {
    try #require(
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: key,
            charactersIgnoringModifiers: key,
            isARepeat: false,
            keyCode: key == "w" ? 13 : 17
        )
    )
}
