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

    @Test("A failure's text is what it printed, or why it did not run when it printed nothing")
    func failureText() {
        #expect(run(output: "boom", result: .failed(status: 1)).failureText == "boom")
        #expect(run(output: "", result: .couldNotStart(reason: "no shell")).failureText == "no shell")
        #expect(
            run(output: "", result: .keptChanges(path: ".drakkar/workspace/setup.sh")).failureText
                == ".drakkar/workspace/setup.sh was changed in this workspace and is not committed; setup does not run over it."
        )
        #expect(run(output: "", result: .failed(status: 1)).failureText.isEmpty)
    }

    @Test("A group's failed setups keep the end of each project's, under its name when there are several")
    func groupFailuresKeepEveryProject() {
        let long = (1...40).map { "api \($0)" }.joined(separator: "\n")
        let failures: [(project: String, run: WorkspaceCommandRun?)] = [
            ("api", run(output: long, result: .failed(status: 1))),
            ("web", run(output: "", result: .couldNotStart(reason: "no shell"))),
            ("docs", nil),
        ]
        let text = WorkspaceToolFacts.setupFailures(failures)
        let api = (21...40).map { "api \($0)" }.joined(separator: "\n")
        #expect(text == "api:\n\(api)\n\nweb:\nno shell\n\ndocs:\n")
        #expect(WorkspaceToolFacts.setupFailures(failures, each: \.failureText).contains("api 1\n"))
        #expect(WorkspaceToolFacts.setupFailures([failures[1]]) == "no shell")
        #expect(WorkspaceToolFacts.setupFailures([]).isEmpty)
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
