import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Keymap search by pressing a shortcut")
struct KeymapShortcutSearchTests {
    private let menu = [
        FixedKey(name: "Quit Drakkar", shortcut: Shortcut(modifiers: .command, key: "q")),
        FixedKey(name: "Copy", shortcut: Shortcut(modifiers: .command, key: "c")),
        FixedKey(name: "Bigger", shortcut: Shortcut(modifiers: .command, key: "+")),
    ]

    private func shortcut(_ text: String) throws -> Shortcut {
        try #require(Shortcut(text))
    }

    private func names(_ text: String, in keymap: [String: String] = [:]) throws -> [String] {
        KeySearch.commands(using: try shortcut(text), in: keymap, fixed: menu).map(\.name)
    }

    private func note(_ text: String) throws -> String? {
        KeySearch.note(for: try shortcut(text), in: [:], fixed: menu)
    }

    @Test("Keys find only the command with exactly those keys, not one that has them inside")
    func exactKeys() throws {
        #expect(try names("⌘K") == ["Commit…"])
        #expect(try names("⇧⌘K") == ["Push…"])
        #expect(try names("⌘J") == ["Show or hide Scratch"])
    }

    @Test("A press finds what it reaches in every scope, however the key is typed")
    func everyScope() throws {
        for keys in ["⌘+", "⌘=", "⇧⌘+", "⇧⌘="] {
            #expect(try names(keys) == ["Expand all", "Zoom in"], "\(keys)")
            #expect(KeySearch.shown(try shortcut(keys), in: [:], fixed: menu).text == "⌘+", "\(keys)")
        }
        #expect(try names("⌥C") == ["Match case"])
    }

    @Test("Keys nothing uses find no command and say so, as pressed")
    func freeKeys() throws {
        #expect(try names("⌘Y").isEmpty)
        #expect(KeySearch.shown(try shortcut("⌘Y"), in: [:], fixed: menu).text == "⌘Y")
        #expect(try note("⌘Y") == "No command uses ⌘Y.")
    }

    @Test("Rows that say it all need no note")
    func noNote() throws {
        #expect(try note("⌘K") == nil)
    }

    @Test("A menu key is named under the list, alone or besides the commands that also use it")
    func menuKeys() throws {
        #expect(try names("⌘Q").isEmpty)
        #expect(try note("⌘Q") == "⌘Q is used by Quit Drakkar and can’t be changed.")
        #expect(try names("⌘C") == ["Copy path"])
        #expect(try note("⌘C") == "⌘C is also used by Copy and can’t be changed.")
        #expect(try note("⌘+") == "⌘+ is also used by Bigger and can’t be changed.")
        #expect(KeySearch.shown(try shortcut("⌘Q"), in: [:], fixed: menu).text == "⌘Q")
    }

    @Test("A command moved to other keys is found by them and no longer by the old ones")
    func movedCommand() throws {
        let keymap = ["commit": "⌘J"]
        #expect(try names("⌘J", in: keymap) == ["Commit…"])
        #expect(try names("⌘K", in: keymap).isEmpty)
    }

    @Test("Each press replaces the last and recording goes on; Esc stops it and keeps the filter")
    func recordingGoesOn() throws {
        var search = KeySearch()
        search.start()
        let first = search.record(.shortcut(try shortcut("⌘K")))
        #expect(first)
        #expect(search.shortcut == (try shortcut("⌘K")))
        let second = search.record(.shortcut(try shortcut("⌘J")))
        #expect(second)
        #expect(search.shortcut == (try shortcut("⌘J")))
        #expect(search.isRecording)
        let esc = search.record(.cancel)
        #expect(!esc)
        #expect(!search.isRecording)
        #expect(search.shortcut == (try shortcut("⌘J")))
        search.clear()
        #expect(search.shortcut == nil)
    }

    @Test("Esc before any press leaves no filter")
    func cancelBeforePress() {
        var search = KeySearch()
        search.start()
        let filters = search.record(.cancel)
        #expect(!filters)
        #expect(!search.isRecording)
        #expect(search.shortcut == nil)
    }

    @Test("↵ filters nothing and recording goes on")
    func returnKey() {
        var search = KeySearch()
        search.start()
        let filters = search.record(.confirm)
        #expect(!filters)
        #expect(search.isRecording)
        #expect(search.shortcut == nil)
    }
}
