import DrakkarCore
import Foundation
import Testing

@testable import DrakkarState

@Suite("Why a flow line waits for Allow")
@MainActor
struct FlowWaitReasonTests {
    private static func skill(_ id: String, body: String, executable: Bool = false) -> FlowLine {
        let file = FlowSkillFile(path: "scripts/collect.sh", data: Data(), digest: "aa", executable: executable)
        return FlowLine(id: id, title: id, kind: .skill(FlowSkill(name: id, when: "Notes", body: body, files: [file])))
    }

    @Test("Imported, runs a command, runs a script, changed outside Drakkar, added by an agent")
    func labels() async throws {
        let store = FakeFlowStore([Flow(slug: "default", name: "Default")], tracksApprovals: true)
        let harness = Harness(flowStore: store)
        _ = await harness.open()
        let flows = harness.store.flows
        let imported = Self.skill("imported", body: "Fill it.", executable: true)
        try await flows.saveLine(imported, in: "default", approvedByUser: false, changedBy: .imported)
        try await flows.saveLine(Self.skill("found", body: "Log: !`git log`"), in: "default", approvedByUser: false)
        try await flows.saveLine(
            Self.skill("edited", body: "!`ls`"),
            in: "default",
            approvedByUser: false,
            changedBy: .outside
        )
        try await flows.saveLine(
            Self.skill("script", body: "Run it.", executable: true),
            in: "default",
            approvedByUser: false
        )
        let command = FlowLine(id: "tests", title: "Tests", kind: .messageCommand(FlowCommand(command: "swift test")))
        try await flows.saveLine(command, in: "default", approvedByUser: false)
        try await flows.saveLine(
            FlowLine(id: "say", title: "Say", kind: .messageCommand(FlowCommand(command: "echo hi"))),
            in: "default",
            approvedByUser: false,
            changedBy: .agent(.claude)
        )

        let texts = ["imported", "found", "script", "edited", "tests", "say"].map {
            FlowsPage.waitingText(flows.waitReason(of: $0, in: "default"))
        }
        #expect(
            texts == [
                "imported · waiting for Allow", "runs a command · waiting for Allow",
                "runs a script · waiting for Allow",
                "changed outside Drakkar · waiting for Allow", "changed outside Drakkar · waiting for Allow",
                "waiting for Allow",
            ]
        )
        #expect(FlowsPage.waitingSwitchHelp(.runsCommand) == "Allow it first: it runs a command")
        #expect(FlowsPage.waitingSwitchHelp(.added(.claude)) == "Allow it first")
    }

    @Test("A waiting skill shows every executable file and its command, never cut to a few")
    func runsText() {
        var line = Self.skill("notes", body: "Run !`git log --oneline -20` first.", executable: true)
        if case .skill(var skill) = line.kind {
            skill.files += (1...6).map { FlowSkillFile(path: "ref-\($0).md", data: Data(), digest: "\($0)") }
            skill.files.append(FlowSkillFile(path: "z/run.sh", data: Data(), digest: "z", executable: true))
            line.kind = .skill(skill)
        }
        #expect(
            FlowsPage.runsText(of: line)
                == "Runs: scripts/collect.sh (executable) · z/run.sh (executable) · !`git log --oneline -20`"
        )
        #expect(FlowsPage.runsText(of: Self.skill("plain", body: "Read it.")) == nil)
        // Two commands and a block: every one, the block whole.
        let body = "Log: !`git log -5`, then !`git status`.\n\n```!\nls -la\npwd\n```\nDone."
        #expect(
            FlowsPage.runsText(of: Self.skill("many", body: body))
                == "Runs: ```!\nls -la\npwd\n``` · !`git log -5` · !`git status`"
        )
        #expect(
            FlowsPage.runsText(of: FlowLine(id: "r", title: "R", kind: .ruleWhenFits(when: "w", text: "```!\nls\n```")))
                == "Runs: ```!\nls\n```"
        )
    }
}
