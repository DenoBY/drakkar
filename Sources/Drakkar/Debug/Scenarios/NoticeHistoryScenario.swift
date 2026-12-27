#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The history behind the bell when it is long: the bell turns orange while something went missed, the history opens
/// at its top with lines between the rows; the same row twice shows once with ×2; a child workspace merged and then
/// removed by Drakkar shows as one row, with the Undo of the removal, and Undo brings it back for good.
enum NoticeHistoryScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Window/TitleBarView.swift",
            "Sources/DrakkarUI/Window/BranchButton.swift",
            "Sources/DrakkarUI/Window/BranchMenu.swift",
            "Sources/DrakkarUI/Window/NotificationsBell.swift",
            "Sources/DrakkarUI/Window/ProjectTabButton.swift",
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals+MergedChildren.swift",
            "Sources/DrakkarState/Review/HostDeletes+MergedChildren.swift",
            "Sources/Drakkar/Debug/Scenarios/MergedChildScenario.swift",
        ).adding(Scenarios.notices),
        summary:
            "claude's child workspace form merges into its parent and Drakkar removes it after its claude stops; a "
            + "long history behind it: the bell is orange with the count in its tooltip, the history opens at its "
            + "top with a line between the rows; its button mutes Drakkar and crosses the bell out; Claude finished twice shows once with ×2; the merge and the removal "
            + "show as one row with Undo and View in Git log; Undo brings form back for good and the row says Undone"
    ) { s in
        let repo = try await s.prepare("Make shop that keeps .claude out of git, with the skill its children take") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": ".claude/\n"], in: repo)
            try s.disk.write(MergedChildScenario.agreed, to: MergedChildScenario.skill, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (parent, _) = try await MergeToolScenario.claudeInNewWorkspace(window: window, project: project, s: s)
        let place = MergedChildScenario.Place(repo: repo, window: window, project: project, parent: parent)
        let child = try await MergedChildScenario.makeChild("form", in: place, s: s)
        let merge = "Merged form into \(parent.name)"

        try await mergeAndRemove(child, in: place, s: s)
        try await s.prepare("A long history comes after it: builds of many tabs, Claude finished twice in one tab") {
            let center = s.app.store.noticeCenter
            var tab = project.noticeSource
            tab.tab = UUID()
            tab.tabTitle = "fix-reattach"
            let finished = AgentStateNotice(
                kind: .finished,
                agent: .claude,
                place: "shop · fix-reattach",
                body: "Finished"
            )
            for _ in 0..<2 { center.post(.agent(finished), category: .finished, from: tab, in: nil) }
            for number in 0..<12 {
                var build = project.noticeSource
                build.tab = UUID()
                let content = NoticeContent.terminal(title: "Build \(number)", body: "swift build")
                center.post(content, category: .terminal, from: build, in: nil)
            }
        }
        try await s.step("Leave the notices unanswered until they go", within: .seconds(20)) {
        } expect: {
            try s.check((try? s.notice(merge, in: window)) == nil, "the merge's notice gone", got: "still there")
            let bell = try NotificationsScenario.bell(in: window, s: s)
            try s.check(bell.title.isEmpty, "no number on the bell", got: bell.title)
            let missed = try NotificationsScenario.missed(in: window, s: s)
            try s.check(missed.hasSuffix(" missed"), "a missed count on the bell", got: missed)
            try s.check(bell.toolTip?.contains(missed) == true, "the count in the tooltip", got: bell.toolTip ?? "none")
            try ScenarioCheckFailure.requireEqual(bell.textColor, Theme.Color.accentText, "the bell's colour")
        }

        try await s.step("Click the bell") {
            try s.user.press(try NotificationsScenario.bell(in: window, s: s))
        } expect: {
            try requireRows(merge: merge, in: window, s: s)
        }
        await s.shot("long-history", of: window)
        try await muteAndUnmute(in: window, s: s)
        try await undo(merge: merge, child: child, in: window, s: s)
    }

    private static func muteAndUnmute(in window: NSWindow, s: ScenarioContext) async throws {
        for mutes in [true, false] {
            try await s.step(mutes ? "Click the crossed-out bell over the history" : "Click it again") {
                let button = s.ui.views(in: window).first {
                    $0.accessibilityIdentifier() == NotificationsBell.muteIdentifier
                }
                try s.user.press(try s.found(button, "the button that mutes"))
            } expect: {
                let bell = try NotificationsScenario.bell(in: window, s: s)
                try s.check(
                    bell.icon == (mutes ? .bellOff : .bell),
                    "the bell crossed out only while muted",
                    got: "not"
                )
                try ScenarioCheckFailure.requireEqual(s.app.store.noticeCenter.isMuted, mutes, "muted")
                try s.check(s.app.store.noticeCenter.isHistoryOpen, "the history still open", got: "closed")
            }
            if mutes { await s.shot("muted", of: window) }
        }
    }

    /// form's claude commits and calls `merge_workspace`, then stops: Drakkar removes form.
    private static func mergeAndRemove(
        _ child: MergedChildScenario.Child,
        in place: MergedChildScenario.Place,
        s: ScenarioContext
    ) async throws {
        let (window, project) = (place.window, place.project)
        let workspace = child.workspace
        try await s.step("Click form's tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(child.tab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === child.tab, "form's tab in front", got: "another tab")
            try s.requireTyping(into: child.agent, in: window)
        }
        try await s.prepare("form's claude commits form.txt") {
            try await s.disk.commit("Add the form", writing: ["form.txt": "form\n"], in: workspace.path)
        }
        try await s.step("form's claude calls merge_workspace", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.mergeWorkspace) {}\n", in: window)
        } expect: {
            try s.check(workspace.isMerged, "form marked merged", got: "not merged")
        }
        try await s.prepare("form's claude ends its turn (Stop)") {
            let session = child.agent.sessionID ?? "form"
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: session, agentID: child.agent.agentID))
        }
        try await s.step("Drakkar removes form", within: .seconds(30)) {
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "form's folder gone", got: "still there")
        }
    }

    /// The open history: at its top, its rows apart by lines, what repeats and what belongs together shown once.
    private static func requireRows(merge: String, in window: NSWindow, s: ScenarioContext) throws {
        let shown = NotificationsScenario.historyRows(in: window, s: s)
        let scroll = try s.found(shown.first?.enclosingScrollView, "the history's scroll view")
        let content = try s.found(scroll.documentView, "the history's rows")
        let rows = content.subviews.compactMap { $0 as? NoticeView }
        try s.check(content.frame.height > scroll.contentSize.height, "more rows than fit", got: "all fit")
        try ScenarioCheckFailure.requireEqual(scroll.contentView.bounds.minY, 0, "the scroll position")

        let lines = content.subviews.filter { $0 is Surface && !($0 is NoticeView) }
        try ScenarioCheckFailure.requireEqual(lines.count, rows.count - 1, "the lines between the rows")

        // form's claude finished too, in a tab of its own.
        let finished = rows.filter { $0.face.title == "Claude finished" && $0.face.tab == "fix-reattach" }
        try ScenarioCheckFailure.requireEqual(finished.count, 1, "the rows of Claude finished")
        try ScenarioCheckFailure.requireEqual(finished[0].face.count, 2, "its count")

        try s.check(
            !rows.contains { $0.face.title.hasSuffix("· removed") },
            "no row of its own for the removal",
            got: rows.map(\.face.title).joined(separator: ", ")
        )
        let row = try s.found(rows.first { $0.face.title == merge }, "the row “\(merge)”")
        try ScenarioCheckFailure.requireEqual(row.face.actions.map(\.title), ["Undo", "View in Git log"], "its links")
        let text = row.face.text ?? ""
        try s.check(text.hasSuffix("· workspace deleted"), "it says the workspace was deleted", got: text)
    }

    /// Undo in the merge's row, scrolled to: form comes back, the merge stays and the row says so.
    private static func undo(
        merge: String,
        child: MergedChildScenario.Child,
        in window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Scroll the history down to the row of the merge") {
            let rows = NotificationsScenario.historyRows(in: window, s: s)
            let content = try s.found(rows.first?.enclosingScrollView?.documentView, "the history's rows")
            let row = content.subviews.compactMap { $0 as? NoticeView }.first { $0.face.title == merge }
            _ = try s.found(row, "the row “\(merge)”").scrollToVisible(row?.bounds ?? .zero)
        } expect: {
            let row = try NotificationsScenario.historyRow(merge, in: window, s: s)
            _ = try s.ui.button("Undo", in: window, inside: row)
        }
        try await s.step("Click Undo in the row of the merge", within: .seconds(30)) {
            let row = try NotificationsScenario.historyRow(merge, in: window, s: s)
            try s.user.press(try s.ui.button("Undo", in: window, inside: row))
        } expect: {
            try s.check(s.disk.exists(child.workspace.path), "form's folder back", got: "still gone")
            let row = try NotificationsScenario.historyRow(merge, in: window, s: s)
            _ = try s.ui.label("Undone", in: window, inside: row)
            _ = try s.ui.button("View in Git log", in: window, inside: row)
            let text = row.face.text ?? ""
            try s.check(!text.contains("deleted"), "it no longer says deleted", got: text)
        }
        // Drakkar checks a merged child again when it is back: kept a while past that check, it stays.
        var keptSince: ContinuousClock.Instant?
        try await s.step("Look at the form row after Undo", within: .seconds(30)) {
        } expect: {
            let kept = s.disk.exists(child.workspace.path)
            if !kept { keptSince = nil }
            try s.check(kept, "form's folder still there", got: "removed again")
            _ = try s.ui.workspaceRow("form", in: window)
            let since = keptSince ?? .now
            keptSince = since
            try s.check(.now - since >= .seconds(3), "form kept for 3 s", got: "\(.now - since)")
        }
        await s.shot("merge-undone", of: window)
    }
}
#endif
