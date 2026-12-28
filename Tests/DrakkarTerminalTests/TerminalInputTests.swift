import AppKit
import DrakkarModel
import Testing

@testable import DrakkarTerminal

@Test("Only Return and keypad Enter without ⌘ ⌥ ⌃ ⇧ retry a terminal that did not start")
@MainActor
func plainReturn() {
    #expect(TerminalInput.isPlainReturn(keyCode: 0x24, flags: []))
    #expect(TerminalInput.isPlainReturn(keyCode: 0x4C, flags: [.numericPad]))
    #expect(!TerminalInput.isPlainReturn(keyCode: 0x24, flags: [.command]))
    #expect(!TerminalInput.isPlainReturn(keyCode: 0x24, flags: [.shift]))
    #expect(!TerminalInput.isPlainReturn(keyCode: 0x31, flags: []))
}

@Test("Only the keys of the scroll bindings count as the user scrolling, not ⌘C, ⌘V, ⌘A or the font keys")
func scrollKeys() {
    for key: UInt16 in [0x73, 0x77, 0x74, 0x79, 0x7E, 0x7D] {
        #expect(TerminalInput.isScrollKey(keyCode: key))
    }
    for key: UInt16 in [0x08, 0x09, 0x00, 0x18, 0x1B, 0x1D] {
        #expect(!TerminalInput.isScrollKey(keyCode: key))
    }
}

@Test("A pressed key enters text when it types one: not Return, Esc, ⌘V or ⌃C")
func keysThatEnterText() {
    #expect(TerminalInput.entersText("a", flags: []))
    #expect(TerminalInput.entersText(" ", flags: [.shift]))
    #expect(TerminalInput.entersText("ы", flags: []))
    #expect(TerminalInput.entersText("@", flags: [.option]))
    for control in ["\r", "\u{1b}", "\t", "\u{7f}", "", nil] {
        #expect(!TerminalInput.entersText(control, flags: []))
    }
    #expect(!TerminalInput.entersText("v", flags: [.command]))
    #expect(!TerminalInput.entersText("c", flags: [.control]))
}

@Test("Only a key a program takes for an answer is told by its name: no arrow, letter or combination with it")
func keysThatAnswer() throws {
    func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> TerminalKey? {
        let event = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: flags,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: code
            )
        )
        return TerminalInput.answerKey(event, text: TerminalInput.characters(of: event))
    }
    #expect(try key(0x24, "\r") == .enter)
    #expect(try key(0x4C, "\r", .numericPad) == .enter)
    #expect(try key(0x35, "\u{1b}") == .escape)
    #expect(try key(0x08, "c", .control) == .controlC)
    #expect(try key(0x14, "3") == .digit(3))
    #expect(try key(0x24, "\r", .shift) == nil)
    #expect(try key(0x7D, "\u{F701}", [.function, .numericPad]) == nil)
    #expect(try key(0x08, "c") == nil)
    #expect(try key(0x14, "3", .command) == nil)
}
