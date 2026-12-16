import AppKit
import DrakkarCore
import Testing

@testable import DrakkarUI

@MainActor
@Suite("The keys of a search's Match case, Whole words and Regex")
struct FindOptionKeysTests {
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

    private func toggle(_ hint: String) -> OptionToggle {
        OptionToggle("Aa", hint: hint, style: DesignTokens.Text.monoLabel)
    }

    @Test("⌥C, ⌥W and ⌥X press the three options; the letter alone and ⌘C press none")
    func defaults() throws {
        #expect(Keymap.findOption(pressedBy: try press("c", .option), in: [:]) == .matchCase)
        #expect(Keymap.findOption(pressedBy: try press("w", .option), in: [:]) == .wholeWords)
        #expect(Keymap.findOption(pressedBy: try press("x", .option), in: [:]) == .regex)
        #expect(Keymap.findOption(pressedBy: try press("c", []), in: [:]) == nil)
        #expect(Keymap.findOption(pressedBy: try press("c", .command), in: [:]) == nil)
    }

    @Test("A key the user gave an option presses it instead of the default; a cleared one presses nothing")
    func changed() throws {
        let moved = ["findMatchCase": "⌃⌘I"]
        #expect(Keymap.findOption(pressedBy: try press("i", [.control, .command]), in: moved) == .matchCase)
        #expect(Keymap.findOption(pressedBy: try press("c", .option), in: moved) == nil)
        #expect(Keymap.findOption(pressedBy: try press("c", .option), in: ["findMatchCase": ""]) == nil)
    }

    @Test("The options are a scope of their own: ⌘K of Commit and ⌥C of a window command do not clash with them")
    func scope() throws {
        let matchCase = FindOptionCommand.matchCase.command
        let commit = try #require(Keymap.commands.first { $0.id == "commit" })
        #expect(matchCase.scope == .find)
        #expect(Keymap.owner(of: try #require(Shortcut("⌘K")), for: matchCase, in: [:], fixed: []) == nil)
        #expect(Keymap.owner(of: try #require(Shortcut("⌥C")), for: commit, in: [:], fixed: []) == nil)
        let taken = Keymap.owner(of: try #require(Shortcut("⌥W")), for: matchCase, in: [:], fixed: [])
        #expect(taken == .command(FindOptionCommand.wholeWords.command))
    }

    @Test("A toggle's tooltip names its key from the keymap, and only its hint without one")
    func tooltip() {
        let field = FindQueryField(font: .systemFont(ofSize: 12), placeholder: "")
        let matchCase = toggle("Match case")
        field.toggles = [.matchCase: matchCase]
        #expect(matchCase.toolTip == "Match case (⌥C)")
        field.keymap = ["findMatchCase": "⌃⌘I"]
        #expect(matchCase.toolTip == "Match case (⌃⌘I)")
        field.keymap = ["findMatchCase": ""]
        #expect(matchCase.toolTip == "Match case")
    }

    @Test("The field uses its own field editor, so the keys reach the search before the text")
    func ownEditor() throws {
        let field = FindQueryField(font: .systemFont(ofSize: 12), placeholder: "")
        let editor = try #require(field.cell?.fieldEditor(for: field))
        #expect(editor.isFieldEditor)
        #expect(field.isEditable)
    }
}
