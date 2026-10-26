import AppKit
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
