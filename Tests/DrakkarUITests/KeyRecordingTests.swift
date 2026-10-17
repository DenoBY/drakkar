import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Keymap recording row")
struct KeyRecordingTests {
    private let copy = [FixedKey(name: "Copy", shortcut: Shortcut(modifiers: .command, key: "c"))]

    private func command(_ id: String) throws -> KeyCommand {
        try #require(Keymap.commands.first { $0.id == id })
    }

    private func key(_ text: String) throws -> RecordedKey {
        .shortcut(try #require(Shortcut(text)))
    }

    private func recording(_ id: String) -> KeyRecording {
        var recording = KeyRecording()
        recording.command = id
        return recording
    }

    @Test("A free shortcut is saved at once and the row stops recording")
    func freeShortcut() throws {
        var row = recording("push")
        let saved = row.record(try key("⌘J"), for: try command("push"), in: [:], fixed: copy)
        #expect(saved == ["push": "⌘J"])
        #expect(row.command == nil)
        #expect(row.conflict == nil)
    }

    @Test("A taken shortcut names its owner; ↵ replaces, leaving the owner with none")
    func takenThenReplace() throws {
        let push = try command("push")
        var row = recording("push")
        #expect(row.record(try key("⌘K"), for: push, in: [:], fixed: copy) == nil)
        #expect(row.command == "push")
        #expect(row.conflict?.shortcut == Shortcut(modifiers: .command, key: "k"))
        #expect(row.conflict?.owner == .command(try command("commit")))
        #expect(row.record(.confirm, for: push, in: [:], fixed: copy) == ["push": "⌘K", "commit": ""])
        #expect(row.command == nil)
    }

    @Test("A fixed key has no Replace: ↵ keeps the row waiting")
    func fixedOwner() throws {
        let push = try command("push")
        var row = recording("push")
        #expect(row.record(try key("⌘C"), for: push, in: [:], fixed: copy) == nil)
        #expect(row.conflict?.owner == .fixed("Copy"))
        #expect(row.record(.confirm, for: push, in: [:], fixed: copy) == nil)
        #expect(row.command == "push")
        #expect(row.conflict?.owner == .fixed("Copy"))
    }

    @Test("Esc keeps the old shortcut, and leaving the row drops its conflict")
    func cancel() throws {
        let push = try command("push")
        var row = recording("push")
        _ = row.record(try key("⌘K"), for: push, in: [:], fixed: copy)
        #expect(row.record(.cancel, for: push, in: [:], fixed: copy) == nil)
        #expect(row.command == nil)
        #expect(row.conflict == nil)
        _ = row.record(try key("⌘K"), for: push, in: [:], fixed: copy)
        row.command = "update"
        #expect(row.conflict == nil)
    }

    @Test("Reset to default on a taken default opens the conflict on that row")
    func resetToTakenDefault() throws {
        let commit = try command("commit")
        let keymap = ["push": "⌘K", "commit": ""]
        var row = KeyRecording()
        #expect(row.resetToDefault(commit, in: keymap, fixed: copy) == nil)
        #expect(row.command == "commit")
        #expect(row.conflict?.owner == .command(try command("push")))
        #expect(row.replace(in: keymap, fixed: copy) == ["push": ""])
        var free = KeyRecording()
        #expect(free.resetToDefault(commit, in: ["commit": ""], fixed: copy) == [:])
    }

    @Test("Replace asks again who has the shortcut, as the settings may have changed meanwhile")
    func replaceAsksAgain() throws {
        let push = try command("push")
        var freed = recording("push")
        _ = freed.record(try key("⌘K"), for: push, in: [:], fixed: copy)
        #expect(freed.replace(in: ["commit": "⌥⌘J"], fixed: copy) == ["push": "⌘K", "commit": "⌥⌘J"])
        var moved = recording("push")
        _ = moved.record(try key("⌘K"), for: push, in: [:], fixed: copy)
        let keymap = ["commit": "⌥⌘J", "update": "⌘K"]
        #expect(moved.replace(in: keymap, fixed: copy) == ["push": "⌘K", "commit": "⌥⌘J", "update": ""])
        var nowFixed = recording("push")
        _ = nowFixed.record(try key("⌘K"), for: push, in: [:], fixed: copy)
        let kill = [FixedKey(name: "Kill", shortcut: Shortcut(modifiers: .command, key: "k"))]
        #expect(nowFixed.replace(in: [:], fixed: kill) == nil)
        #expect(nowFixed.conflict?.owner == .fixed("Kill"))
    }
}
