#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

enum AskWaitingScenario {
    private static let question = "What does this script do?\nAnd when?"
    private static let next = "And who runs it?"
    private static let longAfterOpening = Duration.seconds(8)

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths("Sources/DrakkarUI/Ask/", "Sources/DrakkarState/Ask/"),
        summary: "Ask: a first question sent long after the panel opened shows at once with Thinking… under it, "
            + "⇧↵ breaks its line, and ↵ while the answer runs keeps the next one in the field"
    ) { s in
        try await run(s)
    }

    private static func run(_ s: ScenarioContext) async throws {
        let repo = try await s.prepare("Make shop") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Add the script", writing: ["build.sh": "echo built\n"], in: repo)
            return repo
        }
        try await s.prepare("The fake agent begins its session and says nothing") {
            let output = s.root.url.appending(path: "began.jsonl")
            try Data((#"{"type":"system","subtype":"init","session_id":"s"}"# + "\n").utf8).write(to: output)
            let program = try FakeClaude.program(
                at: s.root.url.appending(path: "silent-claude"),
                variables: ["FAKE_CLAUDE_OUTPUT": PathKey.plain(output), "FAKE_CLAUDE_HANG": "1"]
            )
            var settings = s.app.store.settings
            settings.agentPaths[.claude] = program
            await s.app.store.appSettings.save(settings)
        }
        let window = try await s.openProject(repo)
        try await s.step("Press ⇧⌘A") {
            try s.user.press("A", .command, in: window)
        } expect: {
            let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
            try s.check(panel.inputHasKeyboard, "the keyboard in the field", got: "\(s.ui.focus(in: window))")
        }
        try await s.prepare("Leave the panel open for a while") { try await Task.sleep(for: longAfterOpening) }
        try await s.step("Type the question in two lines, ⇧↵ between them") {
            for (index, line) in question.split(separator: "\n").enumerated() {
                if index > 0 { s.user.pressInFocus("\r", .shift, in: window) }
                s.user.type(String(line), in: window)
            }
        } expect: {
            let field = try AskAboutCodeScenario.field(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(field.string, question, "the field's text")
        }
        try await s.step("Press ↵", within: .seconds(3)) {
            s.user.type("\n", in: window)
        } expect: {
            let panel = try AskAboutCodeScenario.askPanel(in: window, s: s)
            let page = try AskAboutCodeScenario.answerPage(in: window, s: s)
            let asked = await page.evaluate("return document.querySelector('.ask-qt')?.innerText", [:]) as? String
            try ScenarioCheckFailure.requireEqual(asked, question, "the question on the page")
            try s.check(page.frame.height > 40, "the question on screen", got: "a page \(page.frame.height) tall")
            let live = UIProbe.subtree(panel).compactMap { $0 as? AskLiveLine }.first
            try s.check(live?.isHiddenOrHasHiddenAncestor == false, "the line of the answer under way", got: "none")
            _ = try s.ui.label("Thinking…", in: window)
        }
        await s.shot("thinking", of: window)
        try await s.step("Type the next question and press ↵ while the answer runs") {
            s.user.type(next + "\n", in: window)
        } expect: {
            let field = try AskAboutCodeScenario.field(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(field.string, next, "the field's text")
        }
    }
}
#endif
