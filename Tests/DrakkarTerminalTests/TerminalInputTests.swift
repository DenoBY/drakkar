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
