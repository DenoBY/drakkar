import AppKit
import Foundation
import Testing

@testable import DrakkarUI

@MainActor
@Suite("App screens")
struct AppScreensTests {
    @Test("Shortcuts parse the glyph form and print it back with modifiers in ⌃⌥⇧⌘ order")
    func shortcutText() throws {
        let shortcut = try #require(Shortcut("⇧⌘K"))
        #expect(shortcut.key == "k")
        #expect(shortcut.modifiers == [.shift, .command])
        #expect(Shortcut(modifiers: [.command, .option, .control], key: "t").text == "⌃⌥⌘T")
        #expect(Shortcut("⌘") == nil)
    }

    @Test("Every keymap command has a default shortcut that parses")
    func keymapDefaults() {
        for command in Keymap.commands {
            #expect(Shortcut(command.defaultKeys) != nil, "\(command.id)")
        }
        #expect(Set(Keymap.commands.map(\.id)).count == Keymap.commands.count)
        // The app menu's commands all have shortcuts of their own (the trees reuse ⌘C and the like
        // only while a tree has the keyboard).
        let menu = Keymap.commands.filter { $0.group != "TREES" }
        #expect(Set(menu.compactMap { Shortcut($0.defaultKeys) }).count == menu.count)
    }

    @Test("Tree shortcuts match their key presses, F-keys included, and follow the user's keymap")
    func treeShortcuts() throws {
        func press(_ characters: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16) throws -> NSEvent {
            try #require(
                NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: 0,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: keyCode
                )
            )
        }
        let f6 = String(Character(try #require(UnicodeScalar(NSF6FunctionKey))))
        #expect(Shortcut("⇧F6")?.text == "⇧F6")
        #expect(Keymap.treeCommand(pressedBy: try press(f6, .shift, keyCode: 97), in: [:]) == .rename)
        #expect(Keymap.treeCommand(pressedBy: try press(f6, [], keyCode: 97), in: [:]) == nil)
        #expect(Keymap.treeCommand(pressedBy: try press("C", .command, keyCode: 8), in: [:]) == .copyPath)
        let delete = try press("\u{7F}", .command, keyCode: 51)
        #expect(Keymap.treeCommand(pressedBy: delete, in: [:]) == .delete)
        #expect(Keymap.treeCommand(pressedBy: delete, in: ["treeDelete": "⌥⌘⌫"]) == nil)
        #expect(Keymap.keys(of: .copyReference, in: [:]) == "⇧⌘C")
        let trees = TreeCommand.allCases.count + TreeFoldCommand.allCases.count
        #expect(Keymap.commands.filter { $0.group == "TREES" }.count == trees)
        #expect(TreeCommand.copyReference.command.name == "Copy @path for agent")
        // ⌘+ is on the = key: ⌘= and ⇧⌘= press it too.
        #expect(Keymap.foldCommand(pressedBy: try press("=", .command, keyCode: 24), in: [:]) == .expandAll)
        #expect(Keymap.foldCommand(pressedBy: try press("+", [.shift, .command], keyCode: 24), in: [:]) == .expandAll)
        #expect(Keymap.foldCommand(pressedBy: try press("-", .command, keyCode: 27), in: [:]) == .collapseAll)
        #expect(Keymap.foldCommand(pressedBy: try press("C", .command, keyCode: 8), in: [:]) == nil)
        #expect(
            Keymap.foldCommand(pressedBy: try press("-", .command, keyCode: 27), in: ["treeCollapseAll": "⌥⌘-"]) == nil
        )
    }

    @Test("The keymap sets the menu items it knows and leaves the others alone")
    func keymapApplies() throws {
        let menu = NSMenu()
        let commit = NSMenuItem(title: "Commit…", action: NSSelectorFromString("commitChanges:"), keyEquivalent: "k")
        let other = NSMenuItem(title: "Other", action: NSSelectorFromString("other:"), keyEquivalent: "x")
        menu.addItem(commit)
        menu.addItem(other)
        Keymap.apply(["commit": "⌥⌘C"], to: menu)
        #expect(commit.keyEquivalent == "c")
        #expect(commit.keyEquivalentModifierMask == [.option, .command])
        #expect(other.keyEquivalent == "x")
    }

    @Test("Settings search keeps the pages with a match and counts them")
    func settingsSearch() {
        let pages = Set(SettingsCatalog.matches("font").map(\.page))
        #expect(pages == [.appearance])
        #expect(SettingsCatalog.matches("").count == SettingsCatalog.entries.count)
        #expect(SettingsCatalog.matches("commit").contains { $0.id == "key.commit" })
    }

    @Test("Ages read as now, minutes, hours, days and weeks")
    func shortAges() {
        let now = Date()
        #expect(ShortAge.text(since: now.addingTimeInterval(-20), now: now) == "now")
        #expect(ShortAge.text(since: now.addingTimeInterval(-5 * 60), now: now) == "5m")
        #expect(ShortAge.text(since: now.addingTimeInterval(-2 * 3600), now: now) == "2h")
        #expect(ShortAge.text(since: now.addingTimeInterval(-3 * 86400), now: now) == "3d")
        #expect(ShortAge.text(since: now.addingTimeInterval(-15 * 86400), now: now) == "2w")
    }
}
