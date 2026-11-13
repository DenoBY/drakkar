import DrakkarModel
import Foundation
import Testing

@Suite("Workspace command runs")
struct WorkspaceCommandRunTests {
    private func run(output: String, result: WorkspaceCommandRun.Result = .succeeded) -> WorkspaceCommandRun {
        WorkspaceCommandRun(command: "make", started: Date(), duration: 1, result: result, output: output)
    }

    @Test("A short output is kept whole, without its surrounding newlines")
    func shortOutput() {
        let kept = run(output: "\none\ntwo\n\n")
        #expect(kept.output == "one\ntwo")
        #expect(!kept.isOutputCut)
    }

    @Test("Only the last 60 lines are kept")
    func lines() {
        let output = (1...100).map { "line \($0)" }.joined(separator: "\n")
        let kept = run(output: output)
        #expect(kept.output.split(separator: "\n").count == WorkspaceCommandRun.outputLines)
        #expect(kept.output.hasPrefix("line 41\n") && kept.output.hasSuffix("line 100"))
        #expect(kept.isOutputCut)
    }

    @Test("Long lines are cut to the last 8 KB on a whole character")
    func bytes() {
        let output = String(repeating: "é", count: 5000) + "end"
        let kept = run(output: output)
        #expect(kept.output.utf8.count <= WorkspaceCommandRun.outputBytes)
        #expect(kept.output.utf8.count >= WorkspaceCommandRun.outputBytes - 1)
        #expect(kept.output.hasSuffix("end") && kept.output.allSatisfy { $0 == "é" || "end".contains($0) })
        #expect(kept.isOutputCut)
    }

    @Test("The summary says how it ended in a few words")
    func summary() {
        #expect(run(output: "").summary == "succeeded")
        #expect(run(output: "", result: .failed(status: 2)).summary == "failed with exit status 2")
        #expect(run(output: "", result: .notApproved).summary == "not run: waiting for the user's Allow")
        #expect(
            run(output: "", result: .keptChanges(path: ".drakkar/workspace/setup.sh")).summary
                == "not run: .drakkar/workspace/setup.sh was changed in this workspace and is not committed (kept changes)"
        )
    }

    @Test("The setup request is the guide's opening and its rules")
    func guide() {
        #expect(
            WorkspaceSetupGuide.request(agents: TestAgents.registry).hasSuffix(
                "\n\n" + WorkspaceSetupGuide.rules(agents: TestAgents.registry)
            )
        )
        #expect(
            WorkspaceSetupGuide.request(agents: TestAgents.registry).hasPrefix(
                "Set up Drakkar workspaces for this project."
            )
        )
        #expect(
            WorkspaceSetupGuide.rules(agents: TestAgents.registry).hasPrefix(
                "Copy\n- Each entry of \"copy\" has a mode."
            )
        )
    }
}
