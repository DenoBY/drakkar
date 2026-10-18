import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// With one claude tab the context meter reads `▬ 53%` on YOUR BRANCH; with a second tab it moves to the
/// row of its own tab, and an agent's copy that tab's claude asked for stands under that tab's row, one
/// step in, while a copy no tab asked for stays under YOUR BRANCH after the tabs.
///
/// The boards: `SettingsUpdates.dc.html` (the context meter of a sidebar row), `Main.dc.html`
/// ("Worktrees", copies under their tab). The copies are made as the `worktree-create` hook makes them,
/// the marker naming the pane (`DRAKKAR_AGENT_ID`) and the session of the claude that asked.
enum TabRowsScenario {
    static let owned = "agent-b2c3d4e"
    static let unowned = "agent-c3d4e5f"
    static let session = "6e1d3f8a-4c2b-4d0a-9f7e-3b8c0a2d5e41"
    static let meterHint = "Context 53% full"

    static let scenario = Scenario(
        summary:
            "The context meter and an agent's copies stand under the tab they belong to once there are two tabs; "
            + "with one tab, under YOUR BRANCH"
    ) { s in
        let repo = try await s.prepare("Make shop") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab") {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let first = try s.found(claude, "the first claude pane")
        try await s.prepare("That claude reports 53% of its context in use") {
            let status = ClaudeStatusLine(
                model: "Opus 5.5",
                context: .init(usedTokens: 530_000, windowSize: 1_000_000, percent: 53)
            )
            _ = s.app.store.statusLine(status, fromAgent: first.agentID)
        }
        var mainHeight: CGFloat = 0
        try await s.step("Look at YOUR BRANCH with one tab") {
        } expect: {
            let meter = try meterView(in: window, s: s)
            let main = try mainRow(in: window, s: s)
            try s.check(meter.isDescendant(of: main), "the meter on YOUR BRANCH", got: "\(type(of: meter.superview))")
            try s.check(
                (try? s.ui.label("context 53%", in: window)) == nil,
                "no word “context”: the meter reads “53%”",
                got: "“context 53%”"
            )
            mainHeight = main.frame.height
        }
        await s.shot("one-tab", of: window)

        claude = nil
        try await s.step("Choose File › New Claude Tab again") {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            let pane = try s.runningClaude(in: project)
            try s.check(pane !== first, "a second claude", got: "the first one")
            claude = pane
        }
        let second = try s.found(claude, "the second claude pane")
        try await s.step("Look at the sidebar with two tabs") {
        } expect: {
            let meter = try meterView(in: window, s: s)
            let main = try mainRow(in: window, s: s)
            let rows = tabRows(in: window, s: s)
            try s.check(rows.count == 2, "two tab rows", got: "\(rows.count)")
            try s.check(meter.isDescendant(of: rows[0]), "the meter on the first tab's row", got: "elsewhere")
            try s.check(
                main.frame.height < mainHeight,
                "YOUR BRANCH back to its usual height",
                got: "\(main.frame.height) against \(mainHeight) with the meter"
            )
        }

        try await s.prepare("The second claude asks for a copy, and a copy nobody in Drakkar asked for appears") {
            s.app.store.handle(HookEvent(name: .sessionStart, sessionID: session, agentID: second.agentID))
            try await makeCopy(owned, of: repo, pane: second.agentID, session: session, s: s)
            try await makeCopy(unowned, of: repo, pane: nil, session: UUID().uuidString.lowercased(), s: s)
            await project.refreshGit()
        }
        try await s.step("Look at the copies under the tabs") {
        } expect: {
            let rows = tabRows(in: window, s: s)
            let groups = groupRows("1 agent worktree", in: window, s: s)
            try s.check(
                rows.count == 2 && groups.count == 2,
                "two tab rows and two ⑂ rows",
                got: "\(rows.count), \(groups.count)"
            )
            let secondTab = frame(of: rows[1])
            let underTab = frame(of: groups[0])
            let underMain = frame(of: groups[1])
            try s.check(
                abs(underTab.maxY - secondTab.minY) < 1,
                "the copy's ⑂ row right under the second tab's row",
                got: "\(underTab) under \(secondTab)"
            )
            try s.check(
                underMain.maxY <= underTab.minY,
                "the other ⑂ row after it, under YOUR BRANCH",
                got: "\(underMain)"
            )
        }
        await s.shot("copies-under-tab", of: window)

        try await s.step("Click the ⑂ row under the second tab") {
            try s.user.press(groupRows("1 agent worktree", in: window, s: s)[0])
        } expect: {
            let copy = frame(of: try s.ui.sidebarButton(owned, in: window))
            let group = frame(of: groupRows("1 agent worktree", in: window, s: s)[0])
            try s.check(
                abs(copy.maxY - group.minY) < 1,
                "\(owned) right under its ⑂ row",
                got: "\(copy) under \(group)"
            )
            try s.check(
                (try? s.ui.sidebarButton(unowned, in: window)) == nil,
                "the other row still closed",
                got: "\(unowned) listed"
            )
        }
        await s.shot("tab-copy-open", of: window)
    }

    /// Makes a copy as the `worktree-create` hook does, then commits a file in it so nothing removes it.
    private static func makeCopy(
        _ name: String,
        of repo: URL,
        pane: String?,
        session: String,
        s: ScenarioContext
    ) async throws {
        let copy = repo.appending(path: ".claude/worktrees/\(name)", directoryHint: .isDirectory)
        let branch = "drakkar/\(name)"
        _ = try await s.disk.git(
            ["worktree", "add", "-q", "-b", branch, copy.path(percentEncoded: false), "HEAD"],
            in: repo
        )
        let gitDir = try await s.disk.git(["rev-parse", "--path-format=absolute", "--git-dir"], in: copy)
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: repo.path(percentEncoded: false),
            name: name,
            branch: branch,
            base: try await s.disk.hash(in: repo),
            createdBy: .subagent,
            agentName: name,
            sessionID: session,
            paneID: pane
        )
        try marker.encoded().write(to: URL(filePath: gitDir).appending(path: DrakkarWorktreeMarker.fileName))
        try await s.disk.commit("Work of \(name)", writing: ["\(name).txt": "\(name)\n"], in: copy)
    }

    private static func meterView(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        let found = sidebarViews(in: window, s: s).first {
            $0.isAccessibilityElement() && $0.accessibilityLabel() == meterHint
        }
        return try s.found(found, "the context meter “\(meterHint)”")
    }

    private static func mainRow(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        let found = sidebarViews(in: window, s: s).first {
            $0.accessibilityIdentifier() == WorkspacesSidebar.mainRowIdentifier
        }
        return try s.found(found, "the YOUR BRANCH row")
    }

    /// The tab rows under YOUR BRANCH, top to bottom.
    private static func tabRows(in window: NSWindow, s: ScenarioContext) -> [NSView] {
        sidebarViews(in: window, s: s).filter { $0 is TabRowView }.sorted { frame(of: $0).maxY > frame(of: $1).maxY }
    }

    /// The `⑂` rows VoiceOver names starting with `label`, top to bottom.
    private static func groupRows(_ label: String, in window: NSWindow, s: ScenarioContext) -> [NSView] {
        sidebarViews(in: window, s: s)
            .filter {
                $0.isAccessibilityElement() && $0.accessibilityRole() == .button
                    && $0.accessibilityLabel().map { $0 == label || $0.hasPrefix(label + ", ") } == true
            }
            .sorted { frame(of: $0).maxY > frame(of: $1).maxY }
    }

    private static func sidebarViews(in window: NSWindow, s: ScenarioContext) -> [NSView] {
        s.ui.views(in: window).compactMap { $0 as? WorkspacesSidebar }.flatMap(UIProbe.subtree).filter(
            UIProbe.isOnScreen
        )
    }

    /// The view's frame in window coordinates, where y grows upwards.
    private static func frame(of view: NSView) -> NSRect {
        view.convert(view.bounds, to: nil)
    }
}
