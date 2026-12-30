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
        #expect(ScratchSettings()[permissionModeOf: .codex] == .manual)
        let bad = try decode(#"{"scratch":{"folder":"~/Notes","permissionModes":{"claude":"bogus","codex":"plan"}}}"#)
        #expect(bad.scratch == ScratchSettings(folder: "~/Notes"))
        let own = try decode(#"{"scratch":{"folder":3,"permissionModes":{"claude":"plan","codex":"fullAccess"}}}"#)
        #expect(own.scratch[permissionModeOf: .claude] == ClaudePermissionMode.plan.id)
        #expect(own.scratch[permissionModeOf: .codex] == CodexPermissionMode.fullAccess.id)
        #expect(try decode(#"{"scratch":3}"#).scratch == ScratchSettings())
        var settings = Settings()
        settings.scratch = ScratchSettings(
            folder: "/tmp/notes",
            permissionModes: [.claude: ClaudePermissionMode.bypassPermissions.id]
        )
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data).scratch == settings.scratch)
    }

    @Test("Settings of a version without On battery too keep the Mac awake there as before; its value is saved")
    func keepAwakeOnBattery() throws {
        #expect(try decode(#"{"keepAwakeWhileWorking":true}"#).keepAwake == KeepAwake(enabled: true, onBattery: true))
        var off = try decode(#"{"keepAwakeWhileWorking":false,"keepAwakeOnBattery":false}"#)
        #expect(off.keepAwake == KeepAwake(enabled: false, onBattery: false))
        off.keepAwakeWhileWorking = true
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(off)) == off)
        #expect(!off.keepAwake.onBattery)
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

    @Test("The main agent is Claude until one is picked; a shell or a name this version does not know is no choice")
    func mainAgent() throws {
        #expect(try decode("{}").mainAgent == .claude)
        #expect(try decode(#"{"mainAgent": "shell"}"#).chosenMainAgent == nil)
        #expect(try decode(#"{"mainAgent": "nobody"}"#).chosenMainAgent == nil)
        let picked = try decode(#"{"mainAgent": "claude"}"#)
        #expect(picked.chosenMainAgent == .claude)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(picked)) as? [String: Any]
        #expect(object?["mainAgent"] as? String == "claude")
        let unpicked = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Settings())) as? [String: Any]
        #expect(unpicked?["mainAgent"] == nil)
    }

    @Test("A server starts the main agent when it has it, else its first one; this Mac the main one")
    func mainAgentOfAServer() {
        var settings = Settings()
        settings.chosenMainAgent = .codex
        #expect(settings.mainAgent(among: nil) == .codex)
        #expect(settings.mainAgent(among: [.claude, .codex]) == .codex)
        #expect(settings.mainAgent(among: [.claude]) == .claude)
        #expect(settings.mainAgent(among: []) == .claude)
        settings.chosenMainAgent = .claude
        #expect(settings.mainAgent(among: [.codex]) == .codex)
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

    @Test("A relative workspaces folder stays in the repository; an absolute one is the root")
    func worktreesFolderMapping() throws {
        let home = URL(filePath: "/Users/me", directoryHint: .isDirectory)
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

    @Test("Interface font size is 13 unless the file says otherwise")
    func interfaceFontSizeDefault() throws {
        #expect(try decode("{}").interfaceFontSize == 13)
        #expect(try decode(#"{"interfaceFontSize": 15}"#).interfaceFontSize == 15)
    }

    @Test("The closing switches each keep what the user chose, and the file says they are apart")
    func closingSwitches() throws {
        let paneOff = try decode(#"{"askBeforeClosingRunningPane": false, "askBeforeClosingWorkingAgent": true}"#)
        #expect(!paneOff.askBeforeClosingRunningPane)
        #expect(paneOff.askBeforeClosingWorkingAgent)
        let brokenTab = try decode(#"{"askBeforeClosingRunningPane": false, "askBeforeClosingWorkingAgent": 3}"#)
        #expect(!brokenTab.askBeforeClosingRunningPane)
        #expect(brokenTab.askBeforeClosingWorkingAgent)
    }

    @Test("Ask's last model is each agent's own; a value that cannot be read leaves the default")
    func askModels() throws {
        var settings = Settings()
        settings.askModels = [.claude: "haiku", .codex: "gpt-6-luna"]
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(Settings.self, from: data).askModels == settings.askModels)
        #expect(try decode(#"{"askModels":{"claude":"opus","unknown":"x"}}"#).askModels == [.claude: "opus"])
        #expect(try decode(#"{"askModels":"opus"}"#).askModels.isEmpty)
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
                {"name": "dev-1", "address": "a@b", "port": 22, "setUpAgents": {}, "syncConnections": false,
                 "setupFinished": true, "proxy": {"mode": "later"}}
                """#.utf8
            )
        )
        #expect(server.proxy == ServerProxySetting())
    }

    @Test("A nested setting this version reads whole is written as this version writes it")
    func knownNestedSettings() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"scratch": {"folder": "/s"}}"#.utf8))
        let written = try JSONValue(encoding: settings)
        #expect(written["scratch"]?["permissionModes"] != nil)
    }

    @Test("Data that is not an object fails")
    func notAnObject() {
        #expect(throws: DecodingError.self) { try decode("[1, 2]") }
    }
}
