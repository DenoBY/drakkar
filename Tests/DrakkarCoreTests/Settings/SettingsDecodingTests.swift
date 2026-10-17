import DrakkarCore
import Foundation
import Testing

@Suite("Settings decoding")
struct SettingsDecodingTests {
    private func decode(_ json: String) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    }

    @Test("An empty object gives the defaults")
    func emptyObject() throws {
        #expect(try decode("{}") == Settings())
    }

    @Test("Saved settings decode back to the same value")
    func roundTrip() throws {
        var settings = Settings()
        settings.onStart = .welcome
        settings.claudePath = "/opt/claude"
        settings.cursor = .bar
        settings.scrollbackLines = 500
        settings.keymap = ["newTab": "cmd+t"]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data) == settings)
    }

    @Test("Missing keys, wrong types and unknown cases keep their defaults; the rest is read")
    func tolerant() throws {
        let settings = try decode(
            """
            {
              "onStart": "somewhereNew",
              "scrollbackLines": "many",
              "cursor": "underline",
              "terminalFontSize": 15,
              "futureSetting": {"nested": true},
              "keymap": {"newTab": "cmd+t"}
            }
            """
        )
        var expected = Settings()
        expected.cursor = .underline
        expected.terminalFontSize = 15
        expected.keymap = ["newTab": "cmd+t"]
        #expect(settings == expected)
    }

    @Test("The default flow is `default` in older files and reads back when set")
    func defaultFlow() throws {
        #expect(try decode(#"{"cursor": "block"}"#).defaultFlow == "default")
        #expect(try decode(#"{"defaultFlow": "work"}"#).defaultFlow == "work")
        #expect(try decode(#"{"defaultFlow": 3}"#).defaultFlow == "default")
    }

    @Test("An explicit null clears an optional setting")
    func nullClearsOptional() throws {
        #expect(try decode(#"{"claudePath": null, "shell": "/bin/zsh"}"#).claudePath == nil)
        #expect(try decode(#"{"shell": "/bin/zsh"}"#).shell == "/bin/zsh")
    }

    @Test("The old .worktrees default moves to the new root; a custom relative folder stays in the repository")
    func worktreesFolderMapping() throws {
        let home = URL(filePath: "/Users/me", directoryHint: .isDirectory)
        let old = try decode(#"{"worktreesFolder": ".worktrees"}"#)
        #expect(old.worktreesFolder == WorktreeLocation.defaultRoot)
        #expect(old.worktreesRoot(home: home)?.path(percentEncoded: false) == "/Users/me/.drakkar/worktrees/")
        #expect(old.inRepositoryWorktreesFolder == ".worktrees")

        let custom = try decode(#"{"worktreesFolder": "wt/"}"#)
        #expect(custom.worktreesRoot(home: home) == nil)
        #expect(custom.inRepositoryWorktreesFolder == "wt")

        let absolute = try decode(#"{"worktreesFolder": "/Volumes/fast/ws"}"#)
        #expect(absolute.worktreesRoot(home: home)?.path(percentEncoded: false) == "/Volumes/fast/ws/")
        #expect(absolute.inRepositoryWorktreesFolder == ".worktrees")
    }

    @Test("Branch types default to BranchName's and read back; the merged-branch choice follows its setting")
    func branchSettings() throws {
        #expect(Settings().branchTypes == BranchName.defaultTypes)
        #expect(try decode(#"{"branchTypes": ["feat", "bug"]}"#).branchTypes == ["feat", "bug"])
        #expect(Settings().defaultBranchChoice == .ifMerged)
        #expect(try decode(#"{"deleteBranchWhenMerged": false}"#).defaultBranchChoice == .keep)
    }

    @Test("A saved old default list of branch types becomes the current default; an edited one stays")
    func oldDefaultBranchTypes() throws {
        #expect(BranchName.defaultTypes == ["feature", "fix", "chore", "refactor", "docs", "test"])
        let old = try decode(#"{"branchTypes": ["feature", "fix", "chore", "refactor", "docs"]}"#)
        #expect(old.branchTypes == BranchName.defaultTypes)
        let reordered = try decode(#"{"branchTypes": ["fix", "feature", "chore", "refactor", "docs"]}"#)
        #expect(reordered.branchTypes == ["fix", "feature", "chore", "refactor", "docs"])
        let trimmed = try decode(#"{"branchTypes": ["feature", "fix"]}"#)
        #expect(trimmed.branchTypes == ["feature", "fix"])
    }

    @Test("Close tab starts from the one closing switch of older files, then is read on its own")
    func closeTabFromOldSwitch() throws {
        let off = try decode(#"{"askBeforeClosingRunningPane": false}"#)
        #expect(!off.askBeforeClosingRunningPane)
        #expect(!off.askBeforeClosingWorkingAgent)
        let on = try decode(#"{"askBeforeClosingRunningPane": true}"#)
        #expect(on.askBeforeClosingRunningPane && on.askBeforeClosingWorkingAgent)
        let none = try decode("{}")
        #expect(none.askBeforeClosingRunningPane && none.askBeforeClosingWorkingAgent)
        let apart = try decode(#"{"askBeforeClosingRunningPane": false, "askBeforeClosingWorkingAgent": true}"#)
        #expect(!apart.askBeforeClosingRunningPane)
        #expect(apart.askBeforeClosingWorkingAgent)
        let broken = try decode(#"{"askBeforeClosingRunningPane": false, "askBeforeClosingWorkingAgent": "yes"}"#)
        #expect(!broken.askBeforeClosingWorkingAgent)

        var settings = Settings()
        settings.askBeforeClosingWorkingAgent = false
        let data = try JSONEncoder().encode(settings)
        let saved = try JSONDecoder().decode(Settings.self, from: data)
        #expect(saved.askBeforeClosingRunningPane)
        #expect(!saved.askBeforeClosingWorkingAgent)
    }

    @Test("Data that is not an object fails")
    func notAnObject() {
        #expect(throws: DecodingError.self) { try decode("[1, 2]") }
    }
}
