#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The Inbox of the site's tour: the morning's results of four automations of bookmarks, one of each kind the Inbox
/// has, the report of Test flakes open; in the film the user reads the report down to its tasks and answers README
/// check's question, and its agent goes on.
extension SiteShotsScenario {
    /// The report open in the picture.
    static let testFlakesTitle = "Test flakes: the suite takes 41 s, 2 tasks"
    /// README check's question, which the film answers.
    static let readmeQuestion = "Add the API's errors to the README?"
    /// The answer picked in the film.
    static let readmeAnswer = "Add them"

    /// The report of Test flakes: what it found in the tests of main, a fix and the tasks it suggests.
    static let testFlakesBody = #"""
        The suite on main passes, but one test takes nearly all its time and another depends on the tests run before it.

        ## Findings

        | File | Issue | Severity |
        |---|---|---|
        | `tests/test_large.py` | 800,000 adds take 41 s | high |
        | `tests/test_store.py` | Ids depend on the tests run before | normal |
        | `bookmarks/app.py` | No test of the `400` for a body without `url` | normal |

        `Store.add` inserts each bookmark at the front, so every add moves the whole list, and the ids come from one
        counter that all stores share.

        ## Suggested fix

        ```python
        def add(self, url: str, title: str = "") -> Bookmark:
            bookmark = Bookmark(url=url, title=title)
            self._items.append(bookmark)
            return bookmark

        def all(self) -> list[Bookmark]:
            return self._items[::-1]
        ```

        With it the large test takes a few seconds. The two tasks below are ready to start or to add to the Backlog.
        """#

    /// The results in the Inbox, oldest first: a digest already read, a question, a digest and the report.
    static func morningItems(_ readme: Automation) -> [InboxItem] {
        let project = projectPath
        // A time of yesterday would show its weekday and cut a row's title: soon after midnight the offsets shrink.
        let now = Date.now
        let sinceMidnight = now.timeIntervalSince(Calendar.current.startOfDay(for: now))
        let scale = min(1, sinceMidnight / (60 * 260))
        let minutesAgo = { (minutes: Double) in now.addingTimeInterval(-60 * minutes * scale) }
        return [
            InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Morning triage",
                projectPath: project,
                createdAt: minutesAgo(250),
                title: "Morning triage",
                body: "health-endpoint is done, validate-urls waits for your answer, and pagination is still at work.",
                kind: .digest,
                durationSeconds: 38,
                tokens: AutomationTokens(input: 12400, output: 900),
                isSeen: true
            ),
            InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Dependency check",
                projectPath: project,
                createdAt: minutesAgo(170),
                title: "Dependency check",
                body: "Nothing to update: bookmarks runs on the Python standard library alone.",
                kind: .digest,
                durationSeconds: 21,
                tokens: AutomationTokens(input: 8100, output: 400)
            ),
            InboxItem(
                id: UUID(),
                automationID: readme.id,
                automationName: readme.name,
                projectPath: project,
                // The session its agent goes on in once answered: the replayed claude takes any.
                sessionID: UUID().uuidString.lowercased(),
                createdAt: minutesAgo(95),
                title: readmeQuestion,
                body: "The README shows `POST` and `GET /bookmarks`, but not the `400` for a body without `url` or "
                    + "the `404` for any other path.",
                kind: .question(
                    options: [
                        InboxOption(label: readmeAnswer, outcome: "Write an Errors section under the curl examples"),
                        InboxOption(label: "Leave it", outcome: "Keep the README to the happy path"),
                    ],
                    answer: nil
                ),
                durationSeconds: 64,
                tokens: AutomationTokens(input: 15800, output: 1300)
            ),
            InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Test flakes",
                projectPath: project,
                createdAt: minutesAgo(25),
                title: testFlakesTitle,
                body: testFlakesBody,
                kind: .report(
                    plan: [
                        InboxPlanPoint(title: "Append in Store.add and reverse in all()"),
                        InboxPlanPoint(title: "Give each Store its own id counter"),
                    ],
                    startedTasks: []
                ),
                durationSeconds: 142,
                tokens: AutomationTokens(input: 28600, output: 3100)
            ),
        ]
    }

    /// ⌘8 with the morning's results and the report of Test flakes open.
    static func showMorningInbox(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let inbox = s.app.store.inbox
        let automations = s.app.store.automations
        try await showTab(of: .health, site, s: s)
        try await s.prepare("This morning's automations of bookmarks left their results") {
            let readme = try s.found(
                automations.entries.compactMap(\.automation).first { $0.name == SiteShotsScenario.automations[1].name },
                "README check"
            )
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            for item in morningItems(readme) { try folder.write(item) }
            await inbox.reload()
        }
        try await s.step("Press ⌘8 (Inbox)", within: .seconds(30)) {
            try s.user.press("8", .command, in: window)
        } expect: {
            try s.check(site.project.viewState.isInboxOpen, "the Inbox open", got: "closed")
            _ = try inboxRow(testFlakesTitle, in: window, s: s)
        }
        try await s.step("Click “\(testFlakesTitle)”") {
            try s.user.press(try inboxRow(testFlakesTitle, in: window, s: s))
        } expect: {
            try requireCardDrawn(in: window, s: s)
        }
        try await showPages(in: window, s: s)
    }

    /// Reads the report of Test flakes, as the user does: its title and summary, then a slow scroll down to its tasks.
    static func readTestFlakes(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await pause(1.2)
        let scroll = try s.found(
            s.ui.views(in: window).first { $0 is InboxCardView }?.enclosingScrollView,
            "the report's card"
        )
        let document = try s.found(scroll.documentView, "the report's document")
        let distance = document.frame.height - scroll.contentView.bounds.height - scroll.contentView.bounds.minY
        try s.check(distance > 20, "the report taller than the card", got: "\(distance) points more")
        try await s.step("Scroll down the report to its tasks") {
            let over = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            // Slow at the start and the end, as a hand moves: the sine's mean over the steps is 2/π.
            let mean = 0.3 + 1.4 * 2 / Double.pi
            let step = Double(distance) / Double(reportScrollSteps) / mean
            var moved = 0.0
            for index in 0..<reportScrollSteps {
                let pace = sin((Double(index) + 0.5) / Double(reportScrollSteps) * .pi)
                let target = moved + step * (0.3 + 1.4 * pace)
                let pixels = target.rounded() - moved.rounded()
                moved = target
                if pixels != 0 { try s.user.scroll(at: over, by: NSSize(width: 0, height: pixels), in: window) }
                try await pause(1.0 / 60)
            }
        } expect: {
            let left = document.frame.height - scroll.contentView.bounds.maxY
            try s.check(left < 12, "the report scrolled to its tasks", got: "\(left) points below")
        }
        try await pause(0.9)
    }

    /// Frames of the scroll down the report of Test flakes, one a frame.
    private static let reportScrollSteps = 60

    /// Opens README check's question and picks ``readmeAnswer``, as the user does: the answer goes to the background
    /// program, which resumes the question's session.
    static func answerReadmeQuestion(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let inbox = s.app.store.inbox
        try await selectInboxItem(readmeQuestion, site, s: s)
        try await pause(1.2)
        try await s.step("Point at “\(readmeAnswer)”") {
            try s.user.hover(try answerRow(in: window, s: s), entering: true)
        } expect: {
            let lit = UIProbe.subtree(try answerRow(in: window, s: s)).contains {
                ($0 as? NSTextField)?.stringValue == "↵" && !$0.isHiddenOrHasHiddenAncestor
            }
            try s.check(lit, "the answer lit, with ↵", got: "not lit")
        }
        try await pause(0.6)
        try await s.step("Click “\(readmeAnswer)”: the answer goes to the agent", within: .seconds(10)) {
            try s.user.press(try answerRow(in: window, s: s))
        } expect: {
            let item = try s.found(inbox.selectedItem, "the question")
            var sent = inbox.pendingAnswers[item.id]
            if case .question(_, let answer?) = item.kind { sent = answer }
            try ScenarioCheckFailure.requireEqual(sent, readmeAnswer, "the answer sent")
            _ = try s.ui.label("Sent to the agent", in: window)
            let word = (try inboxRow(readmeQuestion, in: window, s: s).accessibilityValue() as? String) ?? ""
            try s.check(word.hasPrefix("answered · "), "the row answered", got: word)
        }
    }

    /// Waits, once the film has ended, for the background program to take the answer and the agent of README check to
    /// finish in the question's session.
    static func waitForReadmeAgent(s: ScenarioContext) async throws {
        let inbox = s.app.store.inbox
        try await s.step("README check's agent goes on in its session and finishes", within: .seconds(90)) {
        } expect: {
            let item = try s.found(inbox.visibleItems.first { $0.title == readmeQuestion }, "the question")
            guard case .question(_, let answer) = item.kind else {
                throw ScenarioCheckFailure(expected: "the question", actual: "\(item.kind)")
            }
            try ScenarioCheckFailure.requireEqual(answer, readmeAnswer, "the answer the program took")
            let runs = await s.app.store.automations.runs(of: item.automationID)
            let resumed = runs.first { $0.sessionID == item.sessionID }
            try ScenarioCheckFailure.requireEqual(resumed?.status, .done, "the run that went on with the session")
        }
    }

    /// Archives the result README check's agent left once answered, from its row's menu as the user does: the Inbox
    /// of the docs' pictures holds the morning's results alone.
    static func archiveReadmeResult(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let inbox = s.app.store.inbox
        var found: InboxItem?
        try await s.step("Wait for the result of README check's answered run in the Inbox", within: .seconds(30)) {
        } expect: {
            let question = try s.found(inbox.visibleItems.first { $0.title == readmeQuestion }, "the question")
            let runs = await s.app.store.automations.runs(of: question.automationID)
            let run = try s.found(runs.first { $0.sessionID == question.sessionID }, "the run that went on")
            let result = try s.found(inbox.result(ofRun: run.id), "its result")
            _ = try inboxRow(result.title, in: window, s: s)
            found = result
        }
        let result = try s.found(found, "README check's result")
        try await s.step("Right-click “\(result.title)”") {
            try s.user.rightClick(try inboxRow(result.title, in: window, s: s))
        } expect: {
            _ = try s.ui.menuItem("Archive", in: window)
        }
        try await s.step("Click Archive") {
            try s.user.press(try s.ui.menuItem("Archive", in: window))
        } expect: {
            try s.check(inbox.item(result.id)?.archivedAt != nil, "the result in Archive", got: "in the Inbox")
        }
        try await waitForQuiet(window, s: s)
    }

    /// Clicks the item titled `title` in the Inbox's list, as the user does, and waits for its card.
    static func selectInboxItem(_ title: String, _ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        let inbox = s.app.store.inbox
        try await s.step("Click “\(title)”") {
            try s.user.press(try inboxRow(title, in: window, s: s))
        } expect: {
            try ScenarioCheckFailure.requireEqual(inbox.selectedItem?.title, title, "the selection")
            try requireCardDrawn(in: window, s: s)
            if title == readmeQuestion { _ = try answerRow(in: window, s: s) }
        }
    }

    /// Throws unless the card on show is laid out and each page of its Markdown drawn.
    private static func requireCardDrawn(in window: NSWindow, s: ScenarioContext) throws {
        let card = try s.found(s.ui.views(in: window).first { $0 is InboxCardView }, "the item's card")
        let pages = UIProbe.subtree(try s.found(card.enclosingScrollView?.documentView, "its document"))
            .compactMap { $0 as? MarkdownPreviewView }
        try s.check(!pages.isEmpty && pages.allSatisfy(\.isDrawn), "the card's text drawn", got: "loading")
        try s.check(card.enclosingScrollView?.documentView?.alphaValue == 1, "the card laid out", got: "fading in")
    }

    /// The row of ``readmeAnswer`` among the question's answers.
    private static func answerRow(in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.views(in: window).first {
            $0.accessibilityRole() == .button && $0.accessibilityLabel() == readmeAnswer && UIProbe.isOnScreen($0)
        }
        return try s.found(row, "the answer “\(readmeAnswer)”")
    }

    /// The row of the item titled `title` in the Inbox's list.
    private static func inboxRow(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> NSView {
        let row = s.ui.views(in: window).first {
            $0.isAccessibilityElement() && $0.accessibilityRole() == .button && $0.accessibilityLabel() == title
                && UIProbe.isOnScreen($0)
        }
        return try s.found(row, "the row “\(title)”")
    }
}
#endif
