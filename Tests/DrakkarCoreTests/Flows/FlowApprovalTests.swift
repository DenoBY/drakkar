import DrakkarCore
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

    @Test("The approval text changes with the command, trigger, line or flow, not with title, switch or limit")
    func approvalText() {
        let base = Self.command.approvalText(inFlow: "default")
        var cosmetic = Self.command
        cosmetic.title = "Renamed"
        cosmetic.enabled = false
        cosmetic.kind = .finishCheck(
            FlowFinishCheck(condition: .filesChanged, action: .command("swift test"), timeLimit: .seconds(9))
        )
        #expect(cosmetic.approvalText(inFlow: "default") == base)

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

    @Test("An approval written into a line file is an unknown key")
    func noApprovalInFiles() {
        #expect {
            try FlowFile.parseLine("---\nkind: message-command\npending-approval: false\n---\nls\n", id: "a")
        } throws: { error in
            (error as? FlowFileError)?.problem == .unknownKey(key: "pending-approval", kind: "message-command")
        }
    }
}
