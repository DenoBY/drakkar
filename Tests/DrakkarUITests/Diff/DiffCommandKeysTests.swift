import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The keys of a diff's Copy reference and Copy reference with code")
struct DiffCommandKeysTests {
    private func press(_ key: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false,
                keyCode: 0
            )
        )
    }

    @Test("⇧⌘C and ⌥⇧⌘C press the two commands; ⌘C presses neither")
    func defaults() throws {
        #expect(Keymap.diffCommand(pressedBy: try press("c", [.shift, .command]), in: [:]) == .copyReference)
        #expect(
            Keymap.diffCommand(pressedBy: try press("c", [.option, .shift, .command]), in: [:])
                == .copyReferenceWithCode
        )
        #expect(Keymap.diffCommand(pressedBy: try press("c", .command), in: [:]) == nil)
    }

    @Test("A key the user gave a command presses it and its menu row shows it; a cleared one presses nothing")
    func changed() throws {
        let moved = ["diffCopyReference": "⌃⌘R"]
        #expect(Keymap.diffCommand(pressedBy: try press("r", [.control, .command]), in: moved) == .copyReference)
        #expect(Keymap.diffCommand(pressedBy: try press("c", [.shift, .command]), in: moved) == nil)
        #expect(Keymap.keys(ofDiff: .copyReference, in: moved) == "⌃⌘R")
        let cleared = ["diffCopyReference": ""]
        #expect(Keymap.diffCommand(pressedBy: try press("c", [.shift, .command]), in: cleared) == nil)
        #expect(Keymap.keys(ofDiff: .copyReference, in: cleared) == nil)
    }
}
