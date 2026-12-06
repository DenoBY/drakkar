#if DEBUG
import AppKit
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The Inbox of the site's tour: the morning's results of four automations of bookmarks, one of each kind the Inbox
/// has, the report of Test flakes open.
extension SiteShotsScenario {
    /// The report open in the picture.
    static let testFlakesTitle = "Test flakes: the suite takes 41 s, 2 tasks"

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
        let minutesAgo = { (minutes: Double) in Date.now.addingTimeInterval(-60 * minutes) }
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
                createdAt: minutesAgo(95),
                title: "Add the API's errors to the README?",
                body: "The README shows `POST` and `GET /bookmarks`, but not the `400` for a body without `url` or "
                    + "the `404` for any other path.",
                kind: .question(
                    options: [
                        InboxOption(label: "Add them", outcome: "Write an Errors section under the curl examples"),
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
            try s.check(site.project.isInboxOpen, "the Inbox open", got: "closed")
            _ = try inboxRow(testFlakesTitle, in: window, s: s)
        }
        try await s.step("Click “\(testFlakesTitle)”") {
            try s.user.press(try inboxRow(testFlakesTitle, in: window, s: s))
        } expect: {
            let card = try s.found(s.ui.views(in: window).first { $0 is InboxCardView }, "the report's card")
            let pages = UIProbe.subtree(try s.found(card.enclosingScrollView?.documentView, "its document"))
                .compactMap { $0 as? MarkdownPreviewView }
            try s.check(!pages.isEmpty && pages.allSatisfy(\.isLoaded), "the report's text loaded", got: "loading")
            try s.check(card.enclosingScrollView?.documentView?.alphaValue == 1, "the card laid out", got: "fading in")
        }
        try await showPages(in: window, s: s)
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
