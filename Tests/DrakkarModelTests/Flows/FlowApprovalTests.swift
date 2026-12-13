import DrakkarModel
import Foundation
import Testing

/// An agent that runs each line of a skill's text starting with `$ ` as it loads it.
private struct DollarLoad: FlowLoadCommands {
    var prefix = "$ "

    func loadCommands(in text: String) -> [String] {
        text.components(separatedBy: "\n").filter { $0.hasPrefix(prefix) }
    }
}

@Suite("Flow approvals")
struct FlowApprovalTests {
    private static let loading = DollarLoad()

    private static let command = FlowLine(
        id: "tests-pass",
        title: "Tests pass",
        kind: .finishCheck(FlowFinishCheck(condition: .filesChanged, action: .command("swift test")))
    )

    @Test("Only lines that run something need approval")
    func needsApproval() {
        let running: [FlowLine.Kind] = [
            .roleDone(FlowRoleDone(role: "reviewer", command: "make lint")),
            .messageCommand(FlowCommand(command: "git status")),
            .toolCheck(FlowToolCheck(timing: .after, tools: "Edit", action: .command("swift format"))),
            .finishCheck(FlowFinishCheck(action: .command("swift test"))),
            .rawHook(FlowRawHook(event: "Stop", handler: #"{"type": "prompt", "prompt": "x"}"#)),
        ]
        let quiet: [FlowLine.Kind] = [
            .rule(text: "x"), .ruleWhenFits(when: "y", text: "x"),
            .skill(FlowSkill(name: "a", when: "b", body: "c")), .role(FlowRole(callItFor: "a", instructions: "b")),
            .toolCheck(FlowToolCheck(timing: .before, tools: "Bash", action: .reminder("Careful"))),
            .finishCheck(FlowFinishCheck(action: .reminder("Summarize"))),
            .finishCheck(FlowFinishCheck(action: .handTo(role: "reviewer", message: "Review"))),
            .plugin(name: "superpowers"),
            // A rule's text never runs, whatever it says: only one the agent loads as a skill does.
            .rule(text: "$ ls"),
        ]
        for kind in running {
            #expect(FlowLine(id: "a", title: "A", kind: kind).needsApproval(loading: Self.loading), "\(kind)")
        }
        for kind in quiet {
            #expect(!FlowLine(id: "a", title: "A", kind: kind).needsApproval(loading: Self.loading), "\(kind)")
            #expect(
                FlowLine(id: "a", title: "A", kind: kind).approvalText(inFlow: "default", loading: Self.loading) == nil
            )
        }
    }

    @Test(
        "The approval text changes with the command, trigger, block once, line or flow, not with title, About, switch, set or limit"
    )
    func approvalText() {
        func text(_ line: FlowLine, _ flow: String = "default") -> String? {
            line.approvalText(inFlow: flow, loading: Self.loading)
        }
        let base = text(Self.command)
        var cosmetic = Self.command
        cosmetic.title = "Renamed"
        cosmetic.enabled = false
        cosmetic.kind = .finishCheck(
            FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(9))
        )
        #expect(text(cosmetic) == base)
        var inSet = Self.command
        inSet.set = "review"
        #expect(text(inSet) == base)
        var withAbout = Self.command
        withAbout.about = "Runs the tests"
        #expect(text(withAbout) == base)

        var otherCommand = Self.command
        otherCommand.kind = .finishCheck(FlowFinishCheck(condition: .filesChanged, action: .command("swift test ")))
        var otherTrigger = Self.command
        otherTrigger.kind = .finishCheck(FlowFinishCheck(condition: .always, action: .command("swift test")))
        var otherID = Self.command
        otherID.id = "tests"
        for changed in [otherCommand, otherTrigger, otherID] {
            #expect(text(changed) != base)
        }
        #expect(text(Self.command, "work") != base)
        var blockOnce = Self.command
        blockOnce.setBlocking(.once)
        #expect(text(blockOnce) != base)
        blockOnce.setBlocking(.always)
        #expect(text(blockOnce) == base)
        // What reads a skill's text never changes the text of a command line.
        #expect(Self.command.approvalText(inFlow: "default", loading: DollarLoad(prefix: "> ")) == base)
    }

    @Test(
        "A skill that runs a command as it loads or holds an executable file needs Allow; any change to its folder asks again"
    )
    func skillFolders() {
        func skill(_ body: String, _ files: [FlowSkillFile]) -> FlowLine {
            FlowLine(
                id: "notes",
                title: "Notes",
                kind: .skill(FlowSkill(name: "notes", when: "w", body: body, files: files))
            )
        }
        func text(_ line: FlowLine) -> String? {
            line.approvalText(inFlow: "default", loading: Self.loading)
        }
        let template = FlowSkillFile(path: "template.md", data: Data("a".utf8), digest: "aa")
        let script = FlowSkillFile(path: "scripts/collect.sh", data: Data("b".utf8), digest: "bb", executable: true)
        #expect(!skill("Plain text.", [template]).needsApproval(loading: Self.loading))
        #expect(skill("Status:\n$ git status", []).needsApproval(loading: Self.loading))
        #expect(skill("Run it.", [script, template]).needsApproval(loading: Self.loading))
        let rule = FlowLine(id: "r", title: "R", kind: .ruleWhenFits(when: "w", text: "$ ls"))
        #expect(rule.needsApproval(loading: Self.loading))
        // Another agent's reading decides for its own words only.
        #expect(!skill("Status:\n$ git status", []).needsApproval(loading: DollarLoad(prefix: "> ")))

        let base = text(skill("Run it.", [script, template]))
        var changedTemplate = template
        changedTemplate.digest = "ab"
        var notExecutable = script
        notExecutable.executable = false
        let extra = FlowSkillFile(path: "more.md", data: Data(), digest: "cc")
        for files in [[script, changedTemplate], [script, template, extra], [script]] {
            #expect(text(skill("Run it.", files)) != base)
        }
        #expect(text(skill("Run it now.", [script, template])) != base)
        #expect(text(skill("Run it.", [notExecutable, template])) == nil)
    }

    @Test("A waiting skill lists its executable files, then its load commands; a rule its load commands")
    func runsByItself() {
        let script = FlowSkillFile(path: "scripts/collect.sh", data: Data(), digest: "bb", executable: true)
        let skill = FlowLine(
            id: "notes",
            title: "Notes",
            kind: .skill(FlowSkill(name: "notes", when: "w", body: "$ git log\nRead.\n$ ls", files: [script]))
        )
        #expect(skill.runsByItself(loading: Self.loading) == ["scripts/collect.sh (executable)", "$ git log", "$ ls"])
        #expect(skill.runsLoadCommand(loading: Self.loading))
        let rule = FlowLine(id: "r", title: "R", kind: .ruleWhenFits(when: "w", text: "$ ls"))
        #expect(rule.runsByItself(loading: Self.loading) == ["$ ls"])
        let scriptOnly = FlowLine(
            id: "s",
            title: "S",
            kind: .skill(FlowSkill(name: "s", when: "w", body: "Run it.", files: [script]))
        )
        #expect(!scriptOnly.runsLoadCommand(loading: Self.loading))
        #expect(Self.command.runsByItself(loading: Self.loading).isEmpty)
    }

    @Test("Several agents: a text runs what any of them runs, each command once, in the agents' order")
    func anyAgent() {
        let both = AnyAgentLoadCommands([DollarLoad(), DollarLoad(prefix: "> ")])
        let text = "> date\n$ ls\n$ ls\nplain"
        // One agent's own repeats stay, as it lists them.
        #expect(AnyAgentLoadCommands([DollarLoad()]).loadCommands(in: text) == ["$ ls", "$ ls"])
        #expect(both.loadCommands(in: text) == ["$ ls", "$ ls", "> date"])
        #expect(AnyAgentLoadCommands([DollarLoad(), DollarLoad()]).loadCommands(in: text) == ["$ ls", "$ ls"])
        let skill = FlowLine(id: "a", title: "A", kind: .skill(FlowSkill(name: "a", when: "w", body: "> date")))
        #expect(!skill.needsApproval(loading: DollarLoad()))
        #expect(skill.needsApproval(loading: both))
        #expect(AnyAgentLoadCommands([]).loadCommands(in: text).isEmpty)
    }

    @Test("An approval written into a line file is an unknown key")
    func noApprovalInFiles() {
        #expect {
            try FlowFile.parseLine(
                "---\nkind: message-command\npending-approval: false\n---\nls\n",
                id: "a",
                reserved: reservedFlowNames
            )
        } throws: { error in
            (error as? FlowFileError)?.problem == .unknownKey(key: "pending-approval", kind: "message-command")
        }
    }
}
