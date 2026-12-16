import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

/// What Claude Code's skills run as they load, and so what flow lines wait for Allow, with the keys
/// approvals already kept in `flow-approvals.json` are stored under.
@Suite("Claude flow approvals")
struct ClaudeFlowApprovalTests {
    private static let dialect = ClaudeFlowDialect()

    private static let template = FlowSkillFile(path: "template.md", data: Data("a".utf8), digest: "aa")
    private static let script = FlowSkillFile(
        path: "scripts/collect.sh",
        data: Data("b".utf8),
        digest: "bb",
        executable: true
    )

    private static func skill(_ body: String, _ files: [FlowSkillFile] = [], id: String = "notes") -> FlowLine {
        FlowLine(id: id, title: id, kind: .skill(FlowSkill(name: id, when: "w", body: body, files: files)))
    }

    private static func key(_ line: FlowLine, loading: any FlowLoadCommands = dialect) -> String? {
        FlowApprovals.key(for: line, inFlow: "default", loading: loading)
    }

    @Test("A skill that runs !`cmd` or holds an executable file needs Allow; any change to its folder asks again")
    func skillFolders() {
        let template = Self.template
        let script = Self.script
        #expect(!Self.skill("Plain text.", [template]).needsApproval(loading: Self.dialect))
        #expect(Self.skill("Status: !`git status`").needsApproval(loading: Self.dialect))
        #expect(Self.skill("Run it.", [script, template]).needsApproval(loading: Self.dialect))
        #expect(
            FlowLine(id: "r", title: "R", kind: .ruleWhenFits(when: "w", text: "!`ls`"))
                .needsApproval(loading: Self.dialect)
        )

        let base = Self.key(Self.skill("Run it.", [script, template]))
        var changedTemplate = template
        changedTemplate.digest = "ab"
        var notExecutable = script
        notExecutable.executable = false
        let extra = FlowSkillFile(path: "more.md", data: Data(), digest: "cc")
        for files in [[script, changedTemplate], [script, template, extra], [script]] {
            #expect(Self.key(Self.skill("Run it.", files)) != base)
        }
        #expect(Self.key(Self.skill("Run it now.", [script, template])) != base)
        #expect(Self.key(Self.skill("Run it.", [notExecutable, template])) == nil)
    }

    @Test("Approvals kept on disk still match: the keys of representative lines are the ones stored before")
    func storedKeys() {
        let rule = FlowLine(id: "r", title: "R", kind: .ruleWhenFits(when: "w", text: "!`ls`"))
        let command = FlowLine(id: "tests", title: "Tests", kind: .messageCommand(FlowCommand(command: "swift test")))
        let keys: [(FlowLine, String)] = [
            (Self.skill("Status: !`git status`"), "4c96aa4a7e63171026eea7969f50c2c54b32119fe1a2f642aff9320735a38cdf"),
            (
                Self.skill("Run it.", [Self.script, Self.template]),
                "78dca49d4e23586363276cf0e644fea6717e3a31d2f137788693ad2a92bb0f04"
            ),
            (rule, "2e84c56d47b30a97c4f07c142b5970ac8055b4ed2d6aff2e8cd179570d4e4520"),
            (
                Self.skill("```!\nls\n```", id: "block"),
                "405b280006ace7a348141acd32ff2ed0dbabafcecda5bb2fb89d21ac1306f2d1"
            ),
            (Self.skill("Odd !`", id: "bare"), "30c972f4499d76d13a441a1c7f6cc46d4fab4d60fa47c664f3da4281ec42a46b"),
            (command, "d6756e0dc55b4c83b2084e3159b3227642486bd2e9c013d239897c549661aa9e"),
        ]
        for (line, stored) in keys {
            #expect(Self.key(line) == stored, "\(line.id)")
            // The adapters' reading, which the stores use, gives the same key.
            #expect(Self.key(line, loading: AgentDefinitions.known.flowLoadCommands) == stored, "\(line.id)")
        }
        for plain in ["Plain text.", "A `code` span and ! alone.", "``` not a !block"] {
            #expect(Self.key(Self.skill(plain)) == nil, "\(plain.debugDescription)")
        }
    }

    @Test("Load commands: every ```! block whole, then every !`cmd`; whatever runs is always listed")
    func loadCommands() {
        let body = "Log: !`git log -5`, then !`git status`.\n\n```!\nls -la\npwd\n```\nDone."
        #expect(Self.dialect.loadCommands(in: body) == ["```!\nls -la\npwd\n```", "!`git log -5`", "!`git status`"])
        #expect(Self.dialect.loadCommands(in: "Twice !`ls` and !`ls`") == ["!`ls`", "!`ls`"])
        #expect(Self.dialect.loadCommands(in: "Unclosed\n```!\nls") == ["```!\nls"])
        // A bare or blank `!`` still runs as Claude Code loads it, so it is listed as found.
        #expect(Self.dialect.loadCommands(in: "Odd !`") == ["!``"])
        #expect(Self.dialect.loadCommands(in: "Blank !`  `") == ["!`  `"])
        #expect(Self.dialect.loadCommands(in: "Plain text with `code` and ! marks.").isEmpty)
        #expect(Self.dialect.loadCommands(in: "``` not a !block").isEmpty)
        #expect(AgentDefinitions.known.flowLoadCommands.loadCommands(in: body) == Self.dialect.loadCommands(in: body))
    }

    @Test("A waiting skill shows its executable files, then what it runs as it loads")
    func runsByItself() {
        let line = Self.skill("Run !`git log --oneline -20` first.", [Self.script, Self.template])
        #expect(
            line.runsByItself(loading: Self.dialect)
                == ["scripts/collect.sh (executable)", "!`git log --oneline -20`"]
        )
        #expect(line.runsLoadCommand(loading: Self.dialect))
        #expect(!Self.skill("Run it.", [Self.script]).runsLoadCommand(loading: Self.dialect))
        #expect(Self.skill("Odd !`").runsByItself(loading: Self.dialect) == ["!``"])
    }
}
