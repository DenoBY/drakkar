import DrakkarCore
import DrakkarModel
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
        #expect(Settings().updateReferencesOnRename)
    }

    @Test("Scratch settings default to the default folder and Manual; a bad value keeps its default")
    func scratchSettings() throws {
        #expect(try decode("{}").scratch == ScratchSettings())
        #expect(ScratchSettings().folder == nil)
        #expect(ScratchSettings().permissionMode == .manual)
        let bad = try decode(#"{"scratch":{"folder":"~/Notes","permissionMode":"bogus"}}"#)
        #expect(bad.scratch == ScratchSettings(folder: "~/Notes", permissionMode: .manual))
        #expect(try decode(#"{"scratch":{"folder":3,"permissionMode":"plan"}}"#).scratch.permissionMode == .plan)
        #expect(try decode(#"{"scratch":3}"#).scratch == ScratchSettings())
        var settings = Settings()
        settings.scratch = ScratchSettings(folder: "/tmp/notes", permissionMode: .bypassPermissions)
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data).scratch == settings.scratch)
    }

    @Test("Saved settings decode back to the same value")
    func roundTrip() throws {
        var settings = Settings()
        settings.onStart = .welcome
        settings.agentPaths[.claude] = "/opt/claude"
        settings.cursor = .bar
        settings.scrollbackLines = 500
        settings.keymap = ["newTab": "cmd+t"]
        settings.updateReferencesOnRename = false
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data) == settings)
    }

    @Test("An agent's path goes under a key named after it; an older version's status line mode is dropped")
    func agentKeys() throws {
        let saved = try decode(#"{"claudePath": "/opt/claude", "claudeStatusLine": "off"}"#)
        #expect(saved.agentPaths == [.claude: "/opt/claude"])
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any]
        #expect(object?["claudePath"] as? String == "/opt/claude")
        #expect(object?["claudeStatusLine"] == nil)
        #expect(object?["agentPaths"] == nil && object?["statusLines"] == nil)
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
        #expect(try decode(#"{"claudePath": null, "shell": "/bin/zsh"}"#).agentPaths[.claude] == nil)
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

    @Test("Interface font size is 13 unless the file says otherwise")
    func interfaceFontSizeDefault() throws {
        #expect(try decode("{}").interfaceFontSize == 13)
        #expect(try decode(#"{"interfaceFontSize": 15}"#).interfaceFontSize == 15)
    }

    @Test("An older file's one closing switch goes to Close tab; Close pane starts on once")
    func closingSwitchesFromOldFile() throws {
        let off = try decode(#"{"askBeforeClosingRunningPane": false}"#)
        #expect(off.askBeforeClosingRunningPane)
        #expect(!off.askBeforeClosingWorkingAgent)
        #expect(off.closingSwitchesSplit)
        let on = try decode(#"{"askBeforeClosingRunningPane": true}"#)
        #expect(on.askBeforeClosingRunningPane && on.askBeforeClosingWorkingAgent)
        let none = try decode("{}")
        #expect(none.askBeforeClosingRunningPane && none.askBeforeClosingWorkingAgent)
        let badMarker = try decode(#"{"askBeforeClosingRunningPane": false, "closingSwitchesSplit": "yes"}"#)
        #expect(badMarker.askBeforeClosingRunningPane)
        #expect(!badMarker.askBeforeClosingWorkingAgent)
    }

    @Test("Once the closing switches are apart, each keeps what the user chose")
    func closingSwitchesApart() throws {
        let paneOff = try decode(
            #"{"askBeforeClosingRunningPane": false, "askBeforeClosingWorkingAgent": true, "closingSwitchesSplit": true}"#
        )
        #expect(!paneOff.askBeforeClosingRunningPane)
        #expect(paneOff.askBeforeClosingWorkingAgent)
        let brokenTab = try decode(
            #"{"askBeforeClosingRunningPane": false, "askBeforeClosingWorkingAgent": 3, "closingSwitchesSplit": true}"#
        )
        #expect(!brokenTab.askBeforeClosingRunningPane)
        #expect(brokenTab.askBeforeClosingWorkingAgent)

        // The migrated file is saved with the marker: a later "Don't ask again" sticks.
        var migrated = try decode(#"{"askBeforeClosingRunningPane": false}"#)
        migrated.askBeforeClosingRunningPane = false
        let saved = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(migrated))
        #expect(!saved.askBeforeClosingRunningPane)
        #expect(!saved.askBeforeClosingWorkingAgent)
        #expect(saved == migrated)
    }

    @Test("The agents' proxy: none before the first start took it, then kept without its password; bad values default")
    func agentProxy() throws {
        #expect(try decode("{}").agentProxy == nil)
        var settings = Settings()
        settings.agentProxy = MacProxySetting(
            mode: .custom,
            fields: AgentProxyFields(address: "http://p:1", user: "u", bypass: "corp"),
            imported: true
        )
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data).agentProxy == settings.agentProxy)
        #expect(String(bytes: data, encoding: .utf8)?.contains("password") == false)
        let odd = try decode(#"{"agentProxy":{"mode":"socks","fields":{"address":"http://p:1"}}}"#)
        #expect(odd.agentProxy == MacProxySetting(fields: AgentProxyFields(address: "http://p:1")))
        let server = try JSONDecoder().decode(
            SavedServer.self,
            from: Data(
                #"""
                {"name": "dev-1", "address": "a@b", "port": 22, "syncInstructions": true, "syncConnections": false,
                 "setupFinished": true, "proxy": {"mode": "later"}}
                """#.utf8
            )
        )
        #expect(server.proxy == ServerProxySetting())
    }

    @Test("A nested setting with a member or case of a newer version stays as the file has it until changed here")
    func newerNestedSettings() throws {
        let file = #"""
            {"agentProxy": {"mode": "socks", "fields": {"address": "http://p:1"}},
             "scratch": {"permissionMode": "yolo", "folder": "/s"},
             "notifications": {"needsYou": {"inWindow": false, "macOS": true, "sound": "none", "badge": true}}}
            """#
        var settingsFile = try SettingsFile(data: Data(file.utf8))
        var settings = settingsFile.settings
        settings.copyOnSelect.toggle()
        let kept = try settingsFile.content(for: settings)
        let held = try JSONDecoder().decode(JSONValue.self, from: Data(file.utf8))
        #expect(kept["agentProxy"] == held["agentProxy"])
        #expect(kept["scratch"] == held["scratch"])
        #expect(kept["notifications"] == held["notifications"])
        settings.agentProxy?.mode = .custom
        #expect(try settingsFile.content(for: settings)["agentProxy"]?["mode"] == "custom")
    }

    @Test("A nested setting this version reads whole is written as this version writes it")
    func knownNestedSettings() throws {
        var settingsFile = try SettingsFile(data: Data(#"{"scratch": {"folder": "/s"}}"#.utf8))
        let written = try settingsFile.content(for: settingsFile.settings)
        #expect(written["scratch"]?["permissionMode"] != nil)
    }

    @Test("Data that is not an object fails")
    func notAnObject() {
        #expect(throws: DecodingError.self) { try decode("[1, 2]") }
    }
}
