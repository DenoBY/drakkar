import DrakkarCore
import Foundation
import Testing

@Suite("Flow approvals")
struct FlowApprovalTests {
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
        ]
        for kind in running {
            #expect(FlowLine(id: "a", title: "A", kind: kind).needsApproval, "\(kind)")
        }
        for kind in quiet {
            #expect(!FlowLine(id: "a", title: "A", kind: kind).needsApproval, "\(kind)")
            #expect(FlowLine(id: "a", title: "A", kind: kind).approvalText(inFlow: "default") == nil)
        }
    }

    @Test(
        "The approval text changes with the command, trigger, line or flow, not with title, About, switch, set or limit"
    )
    func approvalText() {
        let base = Self.command.approvalText(inFlow: "default")
        var cosmetic = Self.command
        cosmetic.title = "Renamed"
        cosmetic.enabled = false
        cosmetic.kind = .finishCheck(
            FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(9))
        )
        #expect(cosmetic.approvalText(inFlow: "default") == base)
        var inSet = Self.command
        inSet.set = "review"
        #expect(inSet.approvalText(inFlow: "default") == base)
        var withAbout = Self.command
        withAbout.about = "Runs the tests"
        #expect(withAbout.approvalText(inFlow: "default") == base)

        var otherCommand = Self.command
        otherCommand.kind = .finishCheck(FlowFinishCheck(condition: .filesChanged, action: .command("swift test ")))
        var otherTrigger = Self.command
        otherTrigger.kind = .finishCheck(FlowFinishCheck(condition: .always, action: .command("swift test")))
        var otherID = Self.command
        otherID.id = "tests"
        for changed in [otherCommand, otherTrigger, otherID] {
            #expect(changed.approvalText(inFlow: "default") != base)
        }
        #expect(Self.command.approvalText(inFlow: "work") != base)
    }

    @Test("A skill that runs !`cmd` or holds an executable file needs Allow; any change to its folder asks again")
    func skillFolders() {
        func skill(_ body: String, _ files: [FlowSkillFile]) -> FlowLine {
            FlowLine(
                id: "notes",
                title: "Notes",
                kind: .skill(FlowSkill(name: "notes", when: "w", body: body, files: files))
            )
        }
        let template = FlowSkillFile(path: "template.md", data: Data("a".utf8), digest: "aa")
        let script = FlowSkillFile(path: "scripts/collect.sh", data: Data("b".utf8), digest: "bb", executable: true)
        #expect(!skill("Plain text.", [template]).needsApproval)
        #expect(skill("Status: !`git status`", []).needsApproval)
        #expect(skill("Run it.", [script, template]).needsApproval)
        #expect(FlowLine(id: "r", title: "R", kind: .ruleWhenFits(when: "w", text: "!`ls`")).needsApproval)

        let base = skill("Run it.", [script, template]).approvalText(inFlow: "default")
        var changedTemplate = template
        changedTemplate.digest = "ab"
        var notExecutable = script
        notExecutable.executable = false
        let extra = FlowSkillFile(path: "more.md", data: Data(), digest: "cc")
        for files in [[script, changedTemplate], [script, template, extra], [script]] {
            #expect(skill("Run it.", files).approvalText(inFlow: "default") != base)
        }
        #expect(skill("Run it now.", [script, template]).approvalText(inFlow: "default") != base)
        #expect(skill("Run it.", [notExecutable, template]).approvalText(inFlow: "default") == nil)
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
