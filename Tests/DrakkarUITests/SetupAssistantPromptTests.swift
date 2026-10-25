import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("Ask claude to set up: the request")
struct SetupAssistantPromptTests {
    private static func settings(setup: String?, copy: [String]) -> WorkspaceSettingsSnapshot {
        WorkspaceSettingsSnapshot(
            source: .drakkar,
            setup: setup,
            teardown: nil,
            copy: copy,
            copyFromRepository: false,
            repositoryCommands: nil,
            isApproved: true,
            isSkipped: false
        )
    }

    private let prompt = SetupAssistant.prompt(current: Self.settings(setup: nil, copy: WorkspaceConfig.defaultCopy))

    @Test("The request saves through Drakkar's tool with the arguments it takes, not by writing a file")
    func savesThroughTool() {
        #expect(prompt.contains("Save them with Drakkar's \(WorkspaceSettingsMCPTools.saveWorkspaceSettings) tool"))
        #expect(prompt.contains("not by writing a file"))
        #expect(!prompt.contains("Write \(WorkspaceConfig.relativePath)"))
        for key in ["setup", "full_setup", "teardown", "copy"] {
            #expect(prompt.contains("\"\(key)\""), "missing key \(key)")
        }
    }

    @Test("The request puts dependency folders in copy: agent copies get it and never run setup")
    func dependenciesInCopy() {
        #expect(prompt.contains("Put dependency folders such as vendor/ and node_modules/ in \"copy\""))
        #expect(prompt.contains("agent copies (the folders subagents work in) get \"copy\" but never run setup"))
        #expect(prompt.contains("Setup may still run the install to catch up with the lock file."))
    }

    @Test("The request keeps .claude/settings.local.json copied: a synced .claude/ never brings it")
    func settingsLocalInCopy() {
        #expect(prompt.contains("Keep .claude/settings.local.json in \"copy\" in the mode copy"))
        #expect(prompt.contains("a synced .claude/ never brings it."))
        #expect(AgentFileSet.claude.neverCarried.contains(".claude/settings.local.json"))
    }

    @Test("The request says how to choose copied or synced, that only git-ignored paths sync, and leaves presets")
    func modes() {
        #expect(prompt.contains("Each entry of \"copy\" has a mode. Copy (a plain string, the default)"))
        #expect(prompt.contains(#"Sync ({"path": "notes/", "mode": "sync"})"#))
        #expect(prompt.contains("Only one path git ignores can be synced, not a pattern."))
        #expect(prompt.contains("CLAUDE.md, .claude/ and CLAUDE.local.md are synced already: leave them unless"))
    }

    @Test("The request ends with the settings the project has now, as JSON")
    func endsWithCurrentSettings() throws {
        let current = SetupAssistant.prompt(current: Self.settings(setup: "npm ci", copy: [".env*", "vendor/"]))
        let marker = "Current settings: "
        let range = try #require(current.range(of: marker, options: .backwards))
        let json = try #require(current[range.upperBound...].data(using: .utf8))
        let object = try #require(try JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(object["setup"] as? String == "npm ci")
        #expect(object["teardown"] is NSNull)
        #expect(object["full_setup"] is NSNull)
        #expect(object["copy"] as? [String] == [".env*", "vendor/"])

        var synced = Self.settings(setup: nil, copy: [".env*"])
        synced.sync = ["notes"]
        synced.fullSetup = "bash .drakkar/db-from-main.sh"
        let withSync = SetupAssistant.prompt(current: synced)
        let expected =
            #"{"copy":[".env*",{"mode":"sync","path":"notes"}],"full_setup":"bash .drakkar/db-from-main.sh","#
            + #""setup":null,"teardown":null}"#
        #expect(withSync.hasSuffix(expected))
    }

    @Test("The request shares the main checkout's services and gives each workspace its own data stores")
    func servicesAndDatabase() {
        #expect(prompt.contains("Reuse the services the main checkout already runs"))
        #expect(prompt.contains("do not start a second copy of the stack"))
        #expect(prompt.contains("For each data store the project uses (an SQL database, ClickHouse, a document store"))
        #expect(prompt.contains("give each workspace its own one on the shared server"))
        #expect(prompt.contains("create it in setup with that store's own tools"))
        #expect(prompt.contains("<app>_$\(WorkspaceEnvironment.key)"))
        #expect(prompt.contains("<app>_test_$\(WorkspaceEnvironment.key) for tests"))
        #expect(prompt.contains("Teardown drops only data stores whose names contain $\(WorkspaceEnvironment.key)"))
        #expect(!prompt.contains("create and fill them in setup"))
    }

    @Test("The request keeps setup light and puts real data and the whole stack in full_setup, a .drakkar/ script")
    func lightSetup() {
        #expect(prompt.contains("Keep setup light: the structure (copied from the main checkout when that is faster"))
        #expect(prompt.contains("e.g. a schema-only dump) and reference data only"))
        #expect(prompt.contains("the test store gets the structure only, no data."))
        #expect(
            prompt.contains("\"full_setup\" (heavy steps a ready workspace runs only when the user or an agent asks)")
        )
        #expect(prompt.contains("Heavy steps go to \"full_setup\" as a script in .drakkar/"))
        #expect(prompt.contains("a copy of the main checkout's real data, the whole stack for end-to-end tests."))
        #expect(prompt.contains("it also removes what full setup made, whether or not it ran."))
        #expect(!prompt.contains("separate script in .drakkar/"))
    }

    @Test("The request does the obvious and asks the user only at real forks, in one message, with a recommendation")
    func questionsAtForks() {
        #expect(prompt.contains("\nQuestions\n- Do what the project makes obvious without asking."))
        #expect(
            prompt.contains("Ask the user only at real forks, all in one message, each with the option you recommend")
        )
        for fork in [
            "whether workspaces need the main checkout's real data",
            "a separate stack when the shared one cannot be used",
            "whether a workspace runs background workers", "code or config changes to isolate workspaces",
        ] {
            #expect(prompt.contains(fork), "missing fork \(fork)")
        }
    }

    @Test("The request takes ports from the workspace's block, never from its index")
    func ports() {
        let block = PortBlockAllocator.standard.blockSize
        #expect(prompt.contains("$\(WorkspaceEnvironment.portCount) (\(block)) free ports"))
        #expect(prompt.contains("starting at $\(WorkspaceEnvironment.portBase)"))
        #expect(prompt.contains("$\(WorkspaceEnvironment.port) is the same first port"))
        #expect(prompt.contains("never compute ports from $\(WorkspaceEnvironment.index)"))
    }

    @Test("The request says teardown of a linked workspace gets no DRAKKAR_LINKED_ paths")
    func linkedTeardown() {
        #expect(prompt.contains("$\(WorkspaceEnvironment.linkedPrefix)<PROJECT>"))
        #expect(prompt.contains("teardown runs after the link is gone and does not"))
    }

    @Test("The request copies the main checkout's .env and only rewrites the workspace's own values")
    func copiesWorkingEnv() {
        #expect(prompt.contains("Put the main checkout's untracked env files (.env and the like) in \"copy\""))
        #expect(prompt.contains("it starts from the example only when the main checkout has no .env"))
        #expect(!prompt.contains(".env from its example"))
    }

    @Test("The request keeps background work off, asks for stores only the project uses, puts risks first")
    func backgroundWorkAndAnswer() {
        #expect(prompt.contains("Background work stays off in a workspace unless the user asks"))
        #expect(prompt.contains("For each data store the project uses"))
        #expect(!prompt.contains("If the project uses a database"))
        #expect(prompt.contains("\nYour answer\n- First what the user must do or watch out for"))
        #expect(prompt.contains("whether the main checkout's own tests can reach its development database"))
    }

    @Test("The request asks for a setup as simple and fast as the project allows")
    func simpleAndFast() {
        #expect(prompt.contains("Keep it as simple and fast as the project allows"))
        #expect(prompt.contains("prefer what \"copy\" clones over reinstalling"))
    }

    @Test("The request asks before editing code and puts helper scripts in .drakkar/, out of copy, Drakkar's to carry")
    func asksBeforeEditing() {
        #expect(prompt.contains("list the exact changes and ask before editing application code"))
        #expect(
            prompt.contains(
                "Put helper scripts in .drakkar/ and leave it out of \"copy\": Drakkar decides whether git sees it "
                    + "and brings it into every workspace and agent copy. Never edit .git/info/exclude."
            )
        )
        #expect(!prompt.contains("leave .git/info/exclude alone"))
        #expect(prompt.contains("idempotent"))
    }

    @Test("Every variable the request names is one Drakkar sets for a workspace")
    func variablesExist() throws {
        let known: Set<String> = [
            WorkspaceEnvironment.workspace, WorkspaceEnvironment.index, WorkspaceEnvironment.key,
            WorkspaceEnvironment.port, WorkspaceEnvironment.portBase, WorkspaceEnvironment.portCount,
            WorkspaceEnvironment.linkedPrefix,
        ]
        let named = Set(prompt.matches(of: /\$([A-Z_]+)/).map { String($0.output.1) })
        #expect(!named.isEmpty)
        #expect(named.subtracting(known).isEmpty, "unknown: \(named.subtracting(known).sorted())")
    }
}
