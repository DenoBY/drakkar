import DrakkarModel
import Foundation
import Testing

@Suite("Copy list with modes")
struct WorkspaceCopyListTests {
    private let agents = TestAgents.registry

    @Test("A mode reads by its name or the old one, copied or synced, and is written by its name")
    func modeNames() throws {
        let decoded = try JSONDecoder().decode(
            [CopyMode].self,
            from: Data(#"["copy","sync","copied","synced"]"#.utf8)
        )
        #expect(decoded == [.copy, .sync, .copy, .sync])
        let encoded = try JSONEncoder().encode([CopyMode.copy, .sync])
        #expect(String(bytes: encoded, encoding: .utf8) == #"["copy","sync"]"#)
        #expect(CopyMode(name: "synced") == .sync && CopyMode(name: "linked") == nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([CopyMode].self, from: Data(#"["linked"]"#.utf8))
        }
    }

    @Test("Without a synced list, presets named in copy are synced lines, the defaults inside them stay copied")
    func legacyList() {
        let list = WorkspaceCopyList(
            stored: [".env*", "CLAUDE.local.md", "/.claude/", "vendor/"],
            sync: nil,
            removedPresets: nil,
            agents: agents
        )
        #expect(list.copied == [".env*", "vendor/", ".claude/settings.local.json"])
        #expect(list.synced == ["CLAUDE.local.md", ".claude"])
        #expect(list.removedPresets.isEmpty)
        #expect(list.syncedRoots == ["CLAUDE.local.md", ".claude", "CLAUDE.md"])
    }

    @Test("A project never set up syncs every preset and copies the defaults")
    func defaults() {
        let list = WorkspaceCopyList(stored: agents.defaultCopy, sync: nil, removedPresets: nil, agents: agents)
        #expect(list.copied == [".env*", ".claude/settings.local.json"])
        #expect(list.synced.isEmpty)
        #expect(list.implicitPresets.map(\.path) == ["CLAUDE.md", ".claude", "CLAUDE.local.md"])
        #expect(list.implicitPresets.allSatisfy { $0.agents == ["claude"] })
    }

    @Test("With a synced list a preset in copy is copied, a removed one is not synced, the rest are")
    func newList() {
        let list = WorkspaceCopyList(
            stored: [".env*", ".claude/"],
            sync: ["/docs/private/", "notes"],
            removedPresets: ["CLAUDE.local.md"],
            agents: agents
        )
        #expect(list.copied == [".env*", ".claude/"])
        #expect(list.synced == ["docs/private", "notes"])
        #expect(list.syncedRoots == ["docs/private", "notes", "CLAUDE.md"])
        #expect(
            list.rows == [
                CopyRow(path: "docs/private", mode: .sync), CopyRow(path: "notes", mode: .sync),
                CopyRow(path: ".env*", mode: .copy), CopyRow(path: ".claude/", mode: .copy),
            ]
        )
    }

    @Test("A removed preset that is also a line, or no preset at all, is not kept as removed")
    func removedOnlyPresets() {
        let list = WorkspaceCopyList(
            copied: ["CLAUDE.md"],
            synced: [],
            removedPresets: ["CLAUDE.md", "notes", ".claude/"],
            presets: agents.presets
        )
        #expect(list.removedPresets == [".claude"])
        let both = WorkspaceCopyList(copied: [".claude/", ".env"], synced: [".claude"], presets: agents.presets)
        #expect(both.copied == [".env"] && both.synced == [".claude"])
    }

    @Test("An agent's list replaces the lines; a preset it does not name keeps its line or removal")
    func replacingLines() {
        let before = WorkspaceCopyList(
            copied: [".env", ".claude/"],
            synced: ["notes"],
            removedPresets: ["CLAUDE.md"],
            presets: agents.presets
        )
        let after = before.replacingLines(copied: ["vendor/"], synced: ["docs"])
        #expect(after.copied == ["vendor/", ".claude/"])
        #expect(after.synced == ["docs"])
        #expect(after.removedPresets == ["CLAUDE.md"])

        let named = before.replacingLines(copied: [], synced: ["CLAUDE.md", ".claude"])
        #expect(named.copied.isEmpty)
        #expect(named.synced == ["CLAUDE.md", ".claude"])
        #expect(named.removedPresets.isEmpty)
    }

    @Test("Only one path can be synced: no glob, no negation, no step out")
    func onePath() {
        for line in ["notes", "/docs/private/", ".claude", "my notes.md"] {
            #expect(WorkspaceCopyList.namesOnePath(line), "\(line)")
        }
        for line in ["*.md", "notes/**", "!notes", "a/../b", "", "/", "docs[12]"] {
            #expect(!WorkspaceCopyList.namesOnePath(line), "\(line)")
        }
        #expect(WorkspaceCopyList.path("docs/private/plan.md", isIn: "docs/private"))
        #expect(!WorkspaceCopyList.path("docs/privateer", isIn: "docs/private"))
        #expect(agents.preset(named: "/.claude/")?.path == ".claude")
        #expect(agents.preset(named: ".claude/skills") == nil)
    }

    @Test(
        "A preset names who reads it and shows a folder with its slash; Claude's presets stand as .claude/ and CLAUDE.md"
    )
    func presetTexts() throws {
        let folder = try #require(agents.preset(named: ".claude"))
        #expect(folder.readers.first == "Claude Code")
        #expect(folder.shownPath == ".claude/")
        #expect(agents.preset(named: "CLAUDE.md")?.shownPath == "CLAUDE.md")
        #expect(agents.presetExamples == ".claude/ and CLAUDE.md")
    }

    @Test("Claude's set carries a nested root of a record; what it never carries stays out")
    func nestedRoots() {
        let set = TestAgents.files.with(roots: ["docs/private", ".claude"])
        #expect(set.carries("docs/private"))
        #expect(set.carries("docs/private/plan.md"))
        #expect(!set.carries("docs/readme.md"))
        #expect(!set.carries("docs/privateer/x"))
        #expect(!set.carries("CLAUDE.md"))
        #expect(!set.carries(".claude/settings.local.json"))
        #expect(!set.carries("docs/private/.DS_Store"))
    }

    @Test("The file's sync and removedPresets decode and encode; a file without them reads as before modes")
    func configKeys() throws {
        let json = #"{"copy": [".env"], "sync": ["notes"], "removedPresets": ["CLAUDE.md"]}"#
        let config = try WorkspaceConfig.decode(Data(json.utf8))
        #expect(config == WorkspaceConfig(copy: [".env"], sync: ["notes"], removedPresets: ["CLAUDE.md"]))
        let encoded = try JSONEncoder().encode(config)
        #expect(try WorkspaceConfig.decode(encoded) == config)

        let legacy = try WorkspaceConfig.decode(Data(#"{"copy": ["CLAUDE.local.md"]}"#.utf8))
        #expect(legacy.sync == nil && legacy.removedPresets == nil)
        let object = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(legacy)) as? [String: Any]
        #expect(object?.keys.sorted() == ["copy"])
        let wrong = try WorkspaceConfig.decode(Data(#"{"copy": [".env"], "sync": "notes"}"#.utf8))
        #expect(wrong.copy == [".env"] && wrong.sync == nil)
        #expect(!agents.defaultCopy.contains("CLAUDE.local.md"))
    }
}
