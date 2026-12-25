import DrakkarModel
import Foundation
import Testing

@testable import DrakkarState

@Suite("Why a flow line waits for Allow")
@MainActor
struct FlowWaitReasonTests {
    @Test("Runs something nobody was asked about, changed outside Drakkar, added by an agent")
    func labels() async throws {
        let store = FakeFlowStore([Flow(slug: "default", name: "Default")], tracksApprovals: true)
        let harness = Harness(flowStore: store)
        _ = await harness.open()
        let flows = harness.store.flows
        let found = FlowLine.skill("found", "Log: !`git log`")
        let edited = FlowLine.skill("edited", "!`ls`")
        let tests = FlowLine.hook("tests", "swift test")
        let say = FlowLine.hook("say", "echo hi")
        try await flows.saveLine(found, in: "default", approvedByUser: false)
        try await flows.saveLine(edited, in: "default", approvedByUser: false, changedBy: .outside)
        try await flows.saveLine(tests, in: "default", approvedByUser: false)
        try await flows.saveLine(say, in: "default", approvedByUser: false, changedBy: .agent(.claude))

        #expect([found, edited, tests, say].allSatisfy { flows.isAwaitingApproval($0.id, in: "default") })
        let reasons = [found, edited, tests, say].map { flows.waitReason(of: $0.id, in: "default") }
        #expect(reasons == [.runs, .outside, .runs, .added(.claude)])
        #expect(FlowsPage.waitingSwitchHelp(.runs) == "Allow it first: it runs something")
        #expect(FlowsPage.waitingSwitchHelp(.outside) == "Allow it first: it was changed outside Drakkar")
        #expect(FlowsPage.waitingSwitchHelp(.added(.claude)) == "Allow it first")
    }

    private func added(_ line: FlowLine) -> [AllowRow] {
        FlowsPage.allowRows(of: line, loading: flowDialect)
    }

    @Test("A waiting skill shows every executable file and command, never cut to a few; a subagent what it allows")
    func whatRuns() {
        let files =
            [FlowLineFile.text("scripts/collect.sh", executable: true)]
            + (1...6).map { FlowLineFile.text("ref-\($0).md") }
            + [FlowLineFile.text("z/run.sh", executable: true)]
        let skill = FlowLine.skill("notes", "Run !`git log --oneline -20` first.", files: files)
        let runs = "Runs: scripts/collect.sh (executable) · z/run.sh (executable) · !`git log --oneline -20`"
        #expect(added(skill) == [AllowRow(runs, in: .added)])
        // Two commands and a block: every one, the block whole.
        let body = "Log: !`git log -5`, then !`git status`.\n\n```!\nls -la\npwd\n```\nDone."
        #expect(
            added(.skill("many", body))
                == [AllowRow("Runs: ```!\nls -la\npwd\n``` · !`git log -5` · !`git status`", in: .added)]
        )
        let subagent = FlowLine.subagent("free", header: "description: x\npermissionMode: bypassPermissions", "Do it.")
        #expect(added(subagent) == [AllowRow("Runs: permissionMode in its header", in: .added)])
    }

    @Test("Allow of a hook shows every file whole, so a script it calls and a path out of its folder are seen")
    func hookFiles() {
        let gate = FlowLine.hook(
            "gate",
            "sh ~/elsewhere.sh",
            files: [
                .text("check.sh", "#!/bin/sh\nexit 2\n"), .text("words.txt", "a\n"),
                FlowLineFile(path: "z.bin", data: Data([0x41, 0])),
            ]
        )
        let rows = added(gate)
        #expect(rows.allSatisfy { $0.group == .added })
        #expect(
            rows.map(\.text).prefix(3) == [
                "hook.json\n" + gate.text, "check.sh (executable)\n#!/bin/sh\nexit 2\n", "words.txt\na\n",
            ]
        )
        #expect(rows.count == 4 && rows[3].text.hasPrefix("z.bin\n2 bytes, not text: "))
        #expect(rows[0].text.contains("~/elsewhere.sh"))
    }
}
