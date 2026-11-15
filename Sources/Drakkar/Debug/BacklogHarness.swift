#if DEBUG
import AppKit
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI

/// The Backlog states of the window harness, on made-up tasks of `drakkar` and of the folder `ivroshe`:
/// backlog (the list, #31's card), backlog-wide (the card 560 wide), backlog-full (#31 over the whole area),
/// backlog-edit (#31's title and description edited in the card), backlog-full-edit (the same over the whole
/// area), backlog-progress (#18 in fix-reattach), backlog-main (#28 taken by the agent in main, Done open),
/// backlog-menu (the right-click menu of #26), backlog-many (#30, #29 and #27 selected), backlog-many-held (#29, #27
/// and #18, which fix-reattach holds), backlog-many-menu (the right-click menu of #29 inside #30, #29 and #27),
/// backlog-dialog (Add to Backlog over Workspaces),
/// backlog-filter (the bug filter, its chip's menu open: the labels with their counts, bug ticked),
/// backlog-empty (no tasks, no filter chips), backlog-loading (the backlog never read: Loading backlog…; with
/// `DRAKKAR_HARNESS_LOADING_FOR=<s>` it is read that many seconds after the start, the first task's card beside the list),
/// multi-backlog (the folder of several repositories, the Project chip beside Status and Label, #34's `+3` beside
/// the card) and multi-backlog-filter (the folder's Done and bug chips set, nothing shown: `0 of 11`).
@MainActor
enum BacklogHarness {
    /// The saved backlogs of the demo projects for `state`; `nil` for a state without the backlog.
    static func storage(for state: String) -> (any BacklogStorage)? {
        guard state.contains("backlog") else { return nil }
        let read: HarnessBacklogStorage.Read =
            switch (state, ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_LOADING_FOR"].flatMap(Double.init)) {
            case ("backlog-loading", nil): .never
            case ("backlog-loading", let seconds?): .at(.now + .seconds(seconds))
            default: .atOnce
            }
        return HarnessBacklogStorage(empty: state == "backlog-empty", read: read)
    }

    /// Shows the Backlog state `state` of `project` in `window`.
    static func show(_ state: String, project: ProjectStore, mode: BacklogMode, window: NSWindow) async {
        guard let backlog = project.rootBacklog else { return }
        if state == "backlog-loading" {
            // As at launch: the mode shows while the backlog is read.
            project.show(.backlog)
            return
        }
        await backlog.load()
        takeTasks(of: project, in: backlog)
        let screen = mode.screen(of: project)
        if state == "backlog-dialog" {
            BacklogAddDialog.show(
                for: project,
                in: window,
                screen: screen,
                draft: BacklogDraft(
                    title: "Sidebar width resets aftre relaunch",
                    body: "Drag the sidebar to 360, quit and open the project again: it comes back at 280.",
                    label: .bug
                )
            )
            return
        }
        project.show(.backlog)
        let look = looks[state] ?? Look(selected: nil)
        screen.status = look.status
        screen.label = look.label
        screen.selected = look.several.first ?? look.selected
        for number in look.several.dropFirst() { screen.toggle(number, in: backlog.tasks) }
        screen.opened = look.opened ? look.selected : nil
        screen.editing = look.edits ? look.selected : nil
        if look.unfolds { screen.folded = [] }
        if let width = look.cardWidth { project.resizeBacklogCard(to: width) }
        if look.menu, let number = look.selected {
            try? await Task.sleep(for: .seconds(1))
            showRowMenu(of: number, in: window)
        }
        if let chip = look.chipMenu {
            try? await Task.sleep(for: .seconds(1))
            showChipMenu(chip, in: window)
        }
    }

    /// How a state shows the backlog.
    private struct Look {
        /// The task selected, or `nil` for the first row, as on entering the Backlog; the row of ``menu``.
        var selected: Int?
        /// The tasks selected, when more than one is.
        var several: [Int] = []
        var opened = false
        var edits = false
        var unfolds = false
        var menu = false
        /// The filter chip whose menu opens, such as Label.
        var chipMenu: String?
        var cardWidth: Double?
        var status: BacklogStatus?
        var label: BacklogLabel?
    }

    private static let looks: [String: Look] = [
        "backlog": Look(selected: 31),
        "backlog-wide": Look(selected: 31, cardWidth: 560),
        "backlog-edit": Look(selected: 31, edits: true),
        "backlog-full": Look(selected: 31, opened: true),
        "backlog-full-edit": Look(selected: 31, opened: true, edits: true),
        "backlog-progress": Look(selected: 18),
        "backlog-main": Look(selected: 28, unfolds: true),
        "backlog-menu": Look(selected: 26, menu: true),
        "backlog-many": Look(several: [30, 29, 27]),
        "backlog-many-held": Look(several: [29, 27, 18]),
        "backlog-many-menu": Look(selected: 29, several: [30, 29, 27], menu: true),
        "backlog-filter": Look(selected: 31, chipMenu: "Label", label: .bug),
        "multi-backlog": Look(selected: 34),
        "multi-backlog-filter": Look(selected: nil, status: .done, label: .bug),
    ]

    /// Puts the tasks in progress where they are worked on: the demo workspaces, the agent's tab in main.
    private static func takeTasks(of project: ProjectStore, in backlog: BacklogStore) {
        let places: [Int: String] =
            project.repository.isMultiRepo
            ? [33: "payments-v2", 32: "infra-alerts", 30: "fix-login"]
            : [18: "fix-reattach", 21: "ring-buffer", 22: "docs-update"]
        for (number, name) in places {
            guard let workspace = project.workspaces.first(where: { $0.folderName == name }) else { continue }
            try? backlog.take(number, link: project.backlogLink(of: workspace))
        }
        if project.repository.isMultiRepo {
            let path = project.project.root.appending(path: "worktrees/checkout-v3").path(percentEncoded: false)
            try? backlog.take(
                34,
                link: .workspace(BacklogWorkspace(path: path, branch: "feature/checkout-v3"))
            )
        } else if let pane = project.mainTabs.lazy.compactMap(\.agentPane).first {
            try? backlog.take(28, link: project.backlogLink(of: pane))
            try? backlog.take(19, link: .mainSession(paneID: UUID(), sessionID: nil))
        }
    }

    /// Opens the right-click menu of the row of task `number`, as a right click on it does.
    private static func showRowMenu(of number: Int, in window: NSWindow) {
        guard let content = window.contentView else { return }
        let row = rows(in: content).first {
            ($0.accessibilityLabel() ?? "").hasPrefix("#\(number),") && !$0.isHiddenOrHasHiddenAncestor
        }
        _ = row?.accessibilityPerformShowMenu()
    }

    /// Opens the menu of the filter chip `name` over the list, as a click on it does.
    private static func showChipMenu(_ name: String, in window: NSWindow) {
        guard let content = window.contentView else { return }
        let chip = chips(in: content).first { $0.name == name && !$0.isHiddenOrHasHiddenAncestor }
        _ = chip?.accessibilityPerformPress()
    }

    private static func chips(in view: NSView) -> [FilterChip] {
        [view as? FilterChip].compactMap(\.self) + view.subviews.flatMap(chips(in:))
    }

    private static func rows(in view: NSView) -> [NSView] {
        (view.accessibilityRole() == .row ? [view] : []) + view.subviews.flatMap(rows(in:))
    }
}

/// The made-up backlogs of drakkar and ivroshe; any other project has none.
private final class HarnessBacklogStorage: BacklogStorage {
    private let isEmpty: Bool
    private let read: Read

    /// When a backlog is read.
    enum Read {
        case atOnce
        case at(ContinuousClock.Instant)
        case never
    }

    init(empty: Bool, read: Read) {
        isEmpty = empty
        self.read = read
    }

    func load(project: String) async -> Backlog? {
        switch read {
        case .atOnce: break
        case .at(let instant): try? await Task.sleep(until: instant)
        // A stream nothing ever yields to: the read waits until its task is cancelled.
        case .never: for await _ in AsyncStream(Void.self, { _ in }) {}
        }
        guard !isEmpty else { return Backlog() }
        let now = Date()
        if project.hasSuffix("/ivroshe") { return Self.folder(now: now) }
        if project.hasSuffix("/drakkar") { return Self.drakkar(now: now) }
        return Backlog()
    }

    func keep(_ backlog: Backlog, project: String, previous: Backlog) {}

    func flush() async {}

    private static let minute: TimeInterval = 60
    private static let hour: TimeInterval = 3600
    private static let day: TimeInterval = 86_400

    private static let gitLogBody = """
        `git checkout` inside a workspace leaves the Git log on the old branch until the panel is reopened.

        **Cause:** `GitLogModel` reloads on `.refsChanged`, and a checkout in a worktree never posts it.

        1. Watch the workspace HEAD in `Sources/DrakkarServices/Git/RefWatcher.swift:42`
        2. Post the notifcation when it moves
        3. Scenario: checkout in ws-2, the Git log follows

        ```swift
        func headDidChange(_ tree: URL) {
            // only this worktree moved
            post(.refsChanged, tree)
        }
        ```
        """

    private static func drakkar(now: Date) -> Backlog {
        func task(
            _ number: Int,
            _ label: BacklogLabel,
            _ title: String,
            body: String = "",
            ago: TimeInterval,
            status: BacklogStatus = .todo
        ) -> BacklogTask {
            BacklogTask(number: number, title: title, body: body, label: label, createdAt: now - ago)
        }
        func done(_ number: Int, _ label: BacklogLabel, _ title: String, branch: String, days: Double) -> BacklogTask {
            let path = "/demo/worktrees/\(BranchName.withoutType(branch))"
            return BacklogTask(
                number: number,
                title: title,
                label: label,
                status: .done,
                createdAt: now - (days + 2) * day,
                doneAt: now - days * day,
                link: .workspace(BacklogWorkspace(path: path, branch: branch)),
                commit: "9f3e2d1"
            )
        }
        let tasks = [
            task(
                31,
                .bug,
                "Git log keeps the old branch after checkout in a workspace",
                body: gitLogBody,
                ago: 12 * minute
            ),
            task(30, .idea, "Show the Todo count on the project tab", ago: 40 * minute),
            task(
                29,
                .chore,
                "Move the ghostty pin check into Scripts/check.sh",
                body: "Today it runs only by hand before a release.",
                ago: 1.2 * hour
            ),
            task(
                27,
                .feature,
                "Merge…: a shortcut for Resolve simple",
                body: "There is no key for it yet, but we apply it on every conflict.",
                ago: day
            ),
            task(
                26,
                .bug,
                "Status bar flickers while a pane is resized",
                body: "Seen on the external display only, 120 Hz.",
                ago: day + hour
            ),
            task(24, .chore, "Rename the hook server socket to drakkar-hooks.sock", ago: 5 * day),
            task(
                23,
                .idea,
                "A workspace from a GitHub issue",
                body: "Paste the issue link, its title and body become the first prompt.",
                ago: 5 * day + hour
            ),
            task(20, .feature, "Sessions: filter by agent once codex lands", ago: 9 * day),
            task(
                18,
                .bug,
                "Fix reattach after ssh drop",
                body: "test_reattach_replays_screen fails after the daemon refactor: find why and fix it.",
                ago: 3 * hour
            ),
            task(
                21,
                .feature,
                "Ring buffer for pane scrollback",
                body: "Keep the last 4 MB of output per session so a tab that reattaches replays its screen.",
                ago: 2 * hour
            ),
            task(22, .chore, "Update the README for the daemon protocol", ago: 4 * hour),
            task(
                28,
                .chore,
                "Bump swift-format and reformat Sources",
                body: "Taken by the agent in main through MCP; no workspace.",
                ago: 5 * hour
            ),
            task(
                19,
                .bug,
                "Sessions list loses the ★ after a rename",
                body: "Taken by the agent in main; its session was closed before it finished.",
                ago: day + 3 * hour
            ),
            done(5, .feature, "Port the session kitten from familiar", branch: "feature/port-session-kitten", days: 2),
            done(7, .chore, "Pin the Ghostty commit in CI", branch: "chore/pin-ghostty-commit", days: 3),
            done(
                9,
                .feature,
                "Commit dialog over the project window",
                branch: "feature/commit-dialog-project",
                days: 4
            ),
            BacklogTask(
                number: 16,
                title: "Pin swift-format in Package.swift",
                label: .chore,
                status: .done,
                createdAt: now - 7 * day,
                doneAt: now - 5 * day,
                link: .mainSession(paneID: UUID(), sessionID: nil),
                commit: "a1b2c3d"
            ),
            done(11, .idea, "Sidebar: one section at a time", branch: "feature/sidebar-one-section", days: 6),
            done(12, .feature, "Review: send notes to the agent at once", branch: "feature/review-send-notes", days: 7),
            done(14, .bug, "Scrollback limit for the daemon", branch: "fix/scrollback-limit-daemon", days: 9),
        ]
        return Backlog(tasks: tasks, nextNumber: 32)
    }

    private static func folder(now: Date) -> Backlog {
        func task(
            _ number: Int,
            _ label: BacklogLabel,
            _ projects: [String],
            _ title: String,
            body: String = "",
            ago: TimeInterval
        )
            -> BacklogTask
        {
            BacklogTask(
                number: number,
                title: title,
                body: body,
                label: label,
                projects: projects,
                createdAt: now - ago
            )
        }
        let tasks = [
            task(
                41,
                .bug,
                ["api"],
                "Refund webhook retries forever on 410",
                body: "The payment provider answers 410 for refunds older than 90 days; we retry every minute.",
                ago: 20 * minute
            ),
            task(
                40,
                .feature,
                ["api", "web"],
                "Promo codes: apply at checkout",
                body: "API validates the code, web shows the discount before payment.",
                ago: hour
            ),
            task(39, .idea, [], "One setup script for the whole folder", ago: day),
            task(37, .chore, ["infra"], "Bump the shared mysql image to 8.4", ago: 5 * day),
            task(36, .bug, ["admin"], "Orders table jumps on refresh", ago: 5 * day + hour),
            task(
                33,
                .feature,
                ["api", "docs"],
                "Payments v2: split captures",
                body: "Capture an order in parts; document the new endpoints.",
                ago: 3 * hour
            ),
            task(32, .chore, ["infra"], "Alerts for the shared redis", ago: 4 * hour),
            task(
                34,
                .feature,
                ["api", "web", "infra", "admin", "docs"],
                "Checkout v3 across every service",
                body: "One checkout flow: API, storefront, admin, infra and the docs.",
                ago: 5 * hour
            ),
            task(30, .bug, ["web"], "Login loops after the session expires", ago: 6 * hour),
            BacklogTask(
                number: 25,
                title: "Rate limits per API key",
                label: .feature,
                projects: ["api"],
                status: .done,
                createdAt: now - 9 * day,
                doneAt: now - 7 * day,
                link: .workspace(BacklogWorkspace(path: "/demo/rate-limits-api", branch: "feature/rate-limits-api")),
                commit: "4c5d6e7"
            ),
            BacklogTask(
                number: 22,
                title: "Dark mode for the admin",
                label: .idea,
                projects: ["web", "admin"],
                status: .done,
                createdAt: now - 13 * day,
                doneAt: now - 11 * day,
                link: .workspace(BacklogWorkspace(path: "/demo/dark-mode-admin", branch: "feature/dark-mode-admin")),
                commit: "8a9b0c1"
            ),
        ]
        return Backlog(tasks: tasks, nextNumber: 42)
    }
}
#endif
