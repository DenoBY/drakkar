#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// The docs' picture of Ask about code: Review of the health agent's app.py with the Ask panel beside the diff, a
/// question about two of its lines answered, and two other lines selected for the follow-up typed in the field.
extension SiteShotsScenario {
    /// The question about the health agent's lines; its answer is `HEADLESS` of `Scripts/replay/site.py`.
    static let askQuestion = "Why count() and not len(store.all())?"
    /// The follow-up typed under the answer, not sent.
    static let askFollowUp = "Does the uptime start over when the server restarts?"

    /// Closes Settings, opens Review of the health agent's app.py, asks about its count line with ⇧⌘A and ⌘↵, and
    /// types a follow-up about the lines of `started`, selected.
    static func showAsk(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await closeSettings(s: s)
        try await showReview(site, s: s)
        try await AskAboutCodeScenario.select(
            from: "                \"uptime_seconds\": int(time.monotonic() - started),",
            to: "                \"bookmarks\": store.count(),",
            in: window,
            s: s,
            expecting: ("bookmarks/app.py", 19...20)
        )
        try await AskAboutCodeScenario.askFromCode(in: window, chip: "app.py:19–20", s: s)
        try await typeInAsk(askQuestion, in: window, s: s)
        try await s.step("Press ⌘↵", within: .seconds(60)) {
            try s.user.press("\r", .command, in: window)
        } expect: {
            let ask = site.project.ask
            let copy = try s.found(ask.copy, "the copy Ask is about")
            let open = try s.found(ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.messages.last?.question, askQuestion, "the question")
            try ScenarioCheckFailure.requireEqual(ask.answerState(of: open.sessionID), .done, "the answer")
            try s.check(
                open.messages.last?.answer.contains("bookmarks/store.py:38") == true,
                "the replayed answer",
                got: open.messages.last?.answer ?? "none"
            )
            let page = try AskAboutCodeScenario.answerPage(in: window, s: s)
            let links =
                await page.evaluate("return document.querySelectorAll('a[href]:not(.ask-chip)').length", [:]) as? Int
            try s.check((links ?? 0) >= 2, "the places in code linked", got: "\(links ?? 0) links")
        }
        try await AskAboutCodeScenario.select(
            from: "store = Store()",
            to: "started = time.monotonic()",
            in: window,
            s: s,
            expecting: ("bookmarks/app.py", 8...9)
        )
        try await AskAboutCodeScenario.askFromCode(in: window, chip: "app.py:8–9", s: s)
        try await typeInAsk(askFollowUp, in: window, s: s)
    }

    /// Types `text` in the Ask panel's field.
    private static func typeInAsk(_ text: String, in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Type “\(text)”") {
            s.user.type(text, in: window)
        } expect: {
            let field = try AskAboutCodeScenario.field(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(field.string, text, "the field's text")
        }
    }
}
#endif
