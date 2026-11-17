import DrakkarModel
import Foundation
import Testing

@Suite("An agent's settings folder: what in it the machines of a project may share")
struct AgentSettingsFolderTests {
    private let claude = ClaudeAgent.settingsFolder

    private func none(_: String) -> Bool { false }

    @Test("Claude's adapter names .claude, skills first; settings.local.json, worktrees and runtime state stay")
    func claudeDeclaresItsFolder() {
        #expect(claude.path == ".claude")
        #expect(claude.leading == ["skills", "agents", "commands"])
        for own in ["settings.local.json", "worktrees", "scheduled_tasks.json", "checkpoints", ".DS_Store"] {
            #expect(claude.machineOwn.contains(own), "\(own)")
        }
        #expect(!claude.machineOwn.contains("routines"))
        #expect(AgentRegistry([ClaudeAgent.profile]).settingsFolders == [claude])
    }

    @Test("Whatever any machine has directly in it is offered, with where it is: the leading names, folders, files")
    func choicesByMachine() {
        let found: [(machine: String, entries: [String: Bool])] = [
            ("This Mac", ["commands": true, "agents": true, "settings.json": false, "zeta": true]),
            ("HardBox", ["skills": true, "agents": true, "hooks": true]),
            ("dev-1", [:]),
        ]
        let choices = claude.choices(found: found, isShared: none)
        #expect(choices.map(\.shownName) == ["skills/", "agents/", "commands/", "hooks/", "zeta/", "settings.json"])
        #expect(choices.map(\.machines).prefix(3) == [["HardBox"], ["This Mac", "HardBox"], ["This Mac"]])
        #expect(choices.first?.path == ".claude/skills")
        #expect(claude.choices(found: [], isShared: none).isEmpty)
    }

    @Test("What each machine keeps its own and git's folder are never offered")
    func machineOwnStaysOut() {
        let found: [(machine: String, entries: [String: Bool])] = [
            (
                "This Mac",
                [
                    "worktrees": true, "settings.local.json": false, ".git": true, ".DS_Store": false,
                    "scheduled_tasks.json": false, "skills": true,
                ]
            )
        ]
        #expect(claude.choices(found: found, isShared: none).map(\.name) == ["skills"])
        #expect(claude.name(of: ".claude/worktrees/") == nil)
        #expect(claude.name(of: ".claude/skills/build") == nil)
        #expect(claude.name(of: "/.claude/hooks/") == "hooks")
    }

    @Test("What every machine shares already is offered as shared")
    func sharedAlready() {
        let found: [(machine: String, entries: [String: Bool])] = [("This Mac", ["skills": true, "agents": true])]
        let choices = claude.choices(found: found) { $0 == ".claude/skills" }
        #expect(choices.map(\.isShared) == [true, false])
    }
}
