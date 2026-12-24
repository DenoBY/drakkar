#if DEBUG
import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Ask about code under Changes, beside the diff of the health agent's app.py: the tour's film of a question about
/// two of its lines, answered and followed to store.py by a link, and the docs' picture of the answer with two other
/// lines selected for a follow-up typed in the field.
extension SiteShotsScenario {
    /// The question about the health agent's lines; its answer is `HEADLESS` of `Scripts/replay/site.py`.
    static let askQuestion = "Why count() and not len(store.all())?"
    /// The follow-up typed under the answer, not sent.
    static let askFollowUp = "Does the uptime start over when the server restarts?"
    /// The place in code of the answer its link goes to.
    static let askLink = (path: "bookmarks/store.py", line: 38)

    /// The tour's film: a question about selected lines, its answer and the place in code its link leads to.
    ///
    /// Lines 19–20 of app.py are selected, ⇧⌘A, the question typed and sent with ↵, the answer streamed, and its
    /// first link followed to that line of store.py's diff in the same preview tab; the picture is where it leads.
    /// Ask has the right column to itself, the Changes panel closed.
    static let askShot = Shot(id: "ask", seconds: 12) { site, s in
        try await closeSettings(s: s)
        try await showReview(site, s: s)
        try await setChangesPanel(shown: false, site, s: s)
        try await setAskPanel(shown: false, site, s: s)
    } play: { site, s in
        try await selectCountLines(site, s: s)
        try await pause(0.3)
        try await AskAboutCodeScenario.askFromCode(in: site.window, chip: "app.py:19–20", s: s)
        try await pause(0.3)
        try await typeInAsk(askQuestion, slowly: true, in: site.window, s: s)
        try await pause(0.3)
        try await sendAskQuestion(site, s: s)
        try await pause(0.6)
        try await followAskLink(site, s: s)
        try await pause(1)
    }
    .filmUntilPlayEnds()
    .pictureAfterFilm { _, _ in }
    .uncoveredForPicture()

    /// The docs' picture: the answer under Changes, beside app.py's diff, lines 8–9 selected and a follow-up typed
    /// about them.
    ///
    /// Without the film in the run, the question is asked first, as the film asks it.
    static let askStill = Shot.still("ask-review") { site, s in
        if !takes(askShot.id) {
            try await closeSettings(s: s)
            try await showReview(site, s: s)
            try await selectCountLines(site, s: s)
            try await AskAboutCodeScenario.askFromCode(in: site.window, chip: "app.py:19–20", s: s)
            try await typeInAsk(askQuestion, in: site.window, s: s)
            try await sendAskQuestion(site, s: s)
        }
        try await setChangesPanel(shown: true, site, s: s)
        try await showChangedFile("bookmarks/app.py", site, s: s)
        try await s.step("Wait for the diff of bookmarks/app.py") {
        } expect: {
            try s.check(!site.project.viewState.isChangesPanelCovered, "Changes above Ask", got: "Ask alone")
            let diff = try s.ui.diffView(in: site.window)
            try s.check(
                diff.rows.contains { $0.line?.text == "started = time.monotonic()" },
                "app.py's lines in the diff",
                got: "another file's"
            )
        }
        try await AskAboutCodeScenario.select(
            from: "store = Store()",
            to: "started = time.monotonic()",
            in: site.window,
            s: s,
            expecting: ("bookmarks/app.py", 8...9)
        )
        try await AskAboutCodeScenario.askFromCode(in: site.window, chip: "app.py:8–9", s: s)
        try await typeInAsk(askFollowUp, in: site.window, s: s)
    }
    .uncoveredForPicture()

    private static func setChangesPanel(shown: Bool, _ site: Site, s: ScenarioContext) async throws {
        guard site.project.viewState.isChangesPanelShown != shown else { return }
        try await s.step("Click Changes on the right rail") {
            try s.user.press(try s.ui.railButton("Changes", in: site.window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                site.project.viewState.isChangesPanelShown,
                shown,
                "the Changes panel shown"
            )
            if shown { _ = try s.ui.changedFileRow("bookmarks/app.py", in: site.window) }
        }
    }

    /// Shows or hides the Ask panel, as its button on the right rail does.
    private static func setAskPanel(shown: Bool, _ site: Site, s: ScenarioContext) async throws {
        guard site.project.viewState.isAskPanelShown != shown else { return }
        try await s.step("Click Ask on the right rail") {
            try s.user.press(try s.ui.accessibleButton("Ask", in: site.window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(site.project.viewState.isAskPanelShown, shown, "the Ask panel shown")
        }
    }

    /// Drags over lines 19–20 of app.py's diff: the uptime and the count of GET /health.
    private static func selectCountLines(_ site: Site, s: ScenarioContext) async throws {
        try await AskAboutCodeScenario.select(
            from: "                \"uptime_seconds\": int(time.monotonic() - started),",
            to: "                \"bookmarks\": store.count(),",
            in: site.window,
            s: s,
            expecting: ("bookmarks/app.py", 19...20)
        )
    }

    /// Types `text` in the Ask panel's field, a character at a time as a user types for a film.
    private static func typeInAsk(
        _ text: String,
        slowly: Bool = false,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Type “\(text)”") {
            guard slowly else { return s.user.type(text, in: window) }
            for character in text {
                s.user.type(String(character), in: window)
                try? await Task.sleep(for: .milliseconds(15))
            }
        } expect: {
            let field = try AskAboutCodeScenario.field(in: window, s: s)
            try ScenarioCheckFailure.requireEqual(field.string, text, "the field's text")
        }
    }

    /// Presses ↵ and waits for the replayed answer, its places in code linked.
    private static func sendAskQuestion(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.step("Press ↵", within: .seconds(60)) {
            s.user.type("\n", in: window)
        } expect: {
            let ask = site.project.ask
            let copy = try s.found(ask.copy, "the copy Ask is about")
            let open = try s.found(ask.openConversation(of: copy), "the conversation")
            try ScenarioCheckFailure.requireEqual(open.messages.last?.question, askQuestion, "the question")
            try ScenarioCheckFailure.requireEqual(ask.answerState(of: open.sessionID), .done, "the answer")
            try s.check(
                open.messages.last?.answer.contains("\(askLink.path):\(askLink.line)") == true,
                "the replayed answer",
                got: open.messages.last?.answer ?? "none"
            )
            let page = try AskAboutCodeScenario.answerPage(in: window, s: s)
            let links =
                await page.evaluate("return document.querySelectorAll('a[href]:not(.ask-chip)').length", [:]) as? Int
            try s.check((links ?? 0) >= 2, "the places in code linked", got: "\(links ?? 0) links")
        }
    }

    /// Clicks the answer's first link: the preview tab shows store.py's diff, the cursor on its line.
    private static func followAskLink(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await s.step("Click \(askLink.path):\(askLink.line) in the answer") {
            let page = try AskAboutCodeScenario.answerPage(in: window, s: s)
            let clicked = await page.evaluate(
                "const a = document.querySelector('a[href]:not(.ask-chip)'); if (!a) return false; a.click(); return true",
                [:]
            )
            try s.check(clicked as? Bool == true, "a link in the answer", got: "none")
        } expect: {
            let review = try s.found(s.app.store.reviews?.store(for: site.project), "the review")
            try ScenarioCheckFailure.requireEqual(review.selection?.file.path, askLink.path, "the file shown")
            let diff = try s.ui.diffView(in: window)
            try ScenarioCheckFailure.requireEqual(
                diff.pick?.rows.map(\.newNumber),
                [askLink.line] as [Int?],
                "the line the cursor is on"
            )
        }
    }
}
#endif
