#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import Observation

/// With one claude tab the context meter reads `▬ 53%` in YOUR BRANCH's right column, the row as high as ever and
/// without `1 tab`; with a second tab it moves to the
/// row of its own tab, and an agent's copy that tab's claude asked for stands under that tab's row, one
/// step in, while a copy no tab asked for stands right under YOUR BRANCH, before the tabs, with the hint
/// “Copies whose tab is closed”.
///
/// Once its subagent moves the copy onto a branch of its own, the row goes by that branch; the rows keep
/// the sidebar's grid.
///
/// A copy the real `worktree-create` hook makes for the second claude's subagent, which git lists a while before
/// its marker, stands only ever under the second tab, never under YOUR BRANCH first.
///
/// Once the second tab closes, every copy shares one row with no hint.
///
/// The rows go by their tabs' titles, `New session` and `New session 2`. A right click on a row opens its tab's menu;
/// its Rename tab… puts the name field in the row, and an empty name gives the automatic title back.
///
/// The other copies are made as the `worktree-create` hook makes them, the marker naming the pane
/// (`DRAKKAR_AGENT_ID`) and the session of the claude that asked.
enum TabRowsScenario {
    static let owned = "agent-b2c3d4e"
    static let unowned = "agent-c3d4e5f"
    static let meterHint = "Context 53% full"

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Workspaces/ContextMeterView.swift",
            "Sources/DrakkarUI/Workspaces/AgentWorktreeRows.swift",
            "Sources/DrakkarUI/Workspaces/WorkspacesSidebar+Worktrees.swift",
            "Sources/DrakkarState/Agents/AgentRuns+StatusLine.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Owners.swift",
            "Sources/DrakkarState/Project/AgentCopies/WorktreeAdds.swift",
            "Sources/DrakkarModel/Worktrees/WorktreeAddCommand.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Subagents.swift",
            "Sources/DrakkarState/Agents/AgentRuns+Subagents.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Clean.swift",
            "Sources/DrakkarModel/Worktrees/AgentCopyState.swift",
            "Sources/DrakkarState/Project/Worktrees/",
            "Sources/DrakkarHost/Claude/AgentFiles/WorktreeHooks.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentCopiesScenario.swift",
            "Sources/DrakkarUI/Workspaces/WorkspaceRows.swift",
            "Sources/DrakkarUI/Components/InlineRename.swift",
            "Sources/DrakkarState/Project/Tabs/ProjectTabs+Titles.swift",
        ).adding(Scenarios.tabs),
        summary:
            "The context meter and an agent's copies stand under the tab they belong to once there are two tabs; "
            + "a copy worktree-create makes stands under its tab from its first appearance, never under YOUR BRANCH "
            + "before its marker, and so does one its claude adds with git worktree add; with one tab, under YOUR BRANCH; a row's right click opens its tab's menu, whose "
            + "Rename tab… renames it in the row"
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
            let status = AgentUsage(
                model: "Opus 5.5",
                context: .init(usedTokens: 530_000, windowSize: 1_000_000, percent: 53)
            )
            s.app.store.playUsage(status, ofAgent: first.agentID)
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
            try s.check(
                abs(meter.frame.midY - main.bounds.midY) < 1,
                "the meter in the row's right column, level with its middle",
                got: "\(meter.frame) in \(main.bounds)"
            )
            let texts = main.subviews.compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }
            try s.check(!texts.contains { $0.contains("tab") }, "no “1 tab” under the name", got: "\(texts)")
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
                main.frame.height == mainHeight,
                "YOUR BRANCH as high as with its one tab and the meter",
                got: "\(main.frame.height) against \(mainHeight)"
            )
        }

        try await renameFromRow(project: project, window: window, s: s)

        try await s.prepare("The second claude asks for a copy, and a copy nobody in Drakkar asked for appears") {
            let session = try s.found(second.sessionID, "the session Drakkar started the second claude with")
            s.app.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: second.agentID))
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
            let main = frame(of: try mainRow(in: window, s: s))
            let firstTab = frame(of: rows[0])
            let secondTab = frame(of: rows[1])
            let unownedRow = try s.found(
                groups.first { frame(of: $0).minY >= firstTab.maxY },
                "a ⑂ row above the first tab"
            )
            let ownedRow = try ownedGroup(in: window, s: s)
            let underMain = frame(of: unownedRow)
            let underTab = frame(of: ownedRow)
            try s.check(
                abs(underMain.maxY - main.minY) < 1 && underMain.minY >= firstTab.maxY,
                "the other ⑂ row right under YOUR BRANCH, before its tabs",
                got: "\(underMain) under \(main), first tab \(firstTab)"
            )
            try s.check(
                abs(underTab.maxY - secondTab.minY) < 1,
                "the copy's ⑂ row right under the second tab's row",
                got: "\(underTab) under \(secondTab)"
            )
            try s.check(
                unownedRow.toolTip == closedTabHint,
                "“\(closedTabHint)” on the row under YOUR BRANCH",
                got: unownedRow.toolTip ?? "no hint"
            )
            try s.check(ownedRow.toolTip == nil, "no hint on the row under the tab", got: ownedRow.toolTip ?? "")
        }
        await s.shot("copies-under-tab", of: window)

        try await s.step("Click the ⑂ row under the second tab") {
            try s.user.press(try ownedGroup(in: window, s: s))
        } expect: {
            let copy = frame(of: try s.ui.sidebarButton(owned, in: window))
            let group = frame(of: try ownedGroup(in: window, s: s))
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

        try await s.prepare("The subagent moves its copy onto a branch of its own") {
            let copy = repo.appending(path: ".claude/worktrees/\(owned)", directoryHint: .isDirectory)
            _ = try await s.disk.git(["checkout", "-q", "-b", ownBranch], in: copy)
            await project.refreshGit()
        }
        try await s.step("Look at the sidebar's grid") {
        } expect: {
            // The copy goes by its branch now.
            let copy = try s.ui.sidebarButton(ownBranch, in: window)
            let rows = tabRows(in: window, s: s)
            try s.check(rows.count == 2, "two tab rows", got: "\(rows.count)")
            let group = try ownedGroup(in: window, s: s)
            // Under a tab the group is level 2 and its copy level 3: each `⑂` one level step right of the one above.
            let glyph = try s.found(
                UIProbe.subtree(rows[1]).first { ($0 as? NSTextField)?.stringValue == "✻" },
                "the second tab's ✻"
            )
            let groupIcon = try s.found(icons(in: group).last, "the group's ⑂")
            let copyIcon = try s.found(icons(in: copy).first, "the copy's ⑂")
            // Centres: the ✻ fills the icon column, a ⑂ keeps its own size in the middle of it.
            let steps = [
                frame(of: groupIcon).midX - frame(of: glyph).midX,
                frame(of: copyIcon).midX - frame(of: groupIcon).midX,
            ]
            try s.check(
                steps.allSatisfy { abs($0 - SidebarGridMetrics.levelStep) < 1 },
                "the ⑂ of the group and of its copy each \(SidebarGridMetrics.levelStep) further in",
                got: steps.map { "\($0)" }.joined(separator: ", ")
            )
            // The dots of the two tabs stand one under the other, ending the status column 10 from the edge.
            let dots = rows.compactMap { row in
                UIProbe.subtree(row).first { $0 is StatusDotView && !$0.isHidden }
                    .map { frame(of: $0).minX - frame(of: row).minX }
            }
            let column =
                (rows.first.map { $0.bounds.width } ?? 0) - SidebarGridMetrics.statusColumn
                - SidebarGridMetrics.rightPadding
            try s.check(
                dots.count == 2 && dots.allSatisfy { abs($0 - column) < 1 },
                "both tabs' dots at the status column, \(column)",
                got: dots.map { "\($0)" }.joined(separator: ", ")
            )
        }
        await s.shot("sidebar-grid", of: window)

        try await hookCopyUnderItsTab(repo: repo, window: window, project: project, second: second, s: s)
        try await commandCopyUnderItsTab(repo: repo, window: window, second: second, s: s)

        try await s.step("Right-click the second tab") {
            try s.user.rightClick(try s.ui.tabStrip(in: window).tabs[1])
        } expect: {
            _ = try s.ui.menuItem("Close tab", in: window)
        }
        try await s.step("Click Close tab") {
            try s.user.press(try s.ui.menuItem("Close tab", in: window))
        } expect: {
            try s.check(project.dialog == nil, "closed without a question", got: "\(project.dialog as Any)")
            try s.check(
                project.openTabs.count == 1,
                "one tab left",
                got: project.openTabs.map(project.tabState.title).joined(separator: ", ")
            )
            let rows = tabRows(in: window, s: s)
            try s.check(rows.isEmpty, "no tab rows with one tab", got: "\(rows.count)")
            let group = try s.found(
                groupRows("4 agent worktrees", in: window, s: s).first,
                "the ⑂ 4 agent worktrees row"
            )
            let main = frame(of: try mainRow(in: window, s: s))
            try s.check(
                abs(frame(of: group).maxY - main.minY) < 1,
                "every copy in one ⑂ row right under YOUR BRANCH",
                got: "\(frame(of: group)) under \(main)"
            )
            try s.check(group.toolTip == nil, "no hint on it", got: group.toolTip ?? "")
        }
        await s.shot("one-tab-copies", of: window)
    }

    // MARK: - Rename from a row

    /// The automatic titles of the two claude tabs, which nothing was sent to.
    static let automatic = ["New session", "New session 2"]
    static let rowName = "tests"

    /// A right click on the second tab's row opens its tab's menu; Rename tab… renames it in the row, and an empty name
    /// gives its automatic title back.
    private static func renameFromRow(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Look at the names of the tab rows") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(rowNames(in: window, s: s), automatic, "the tab rows")
        }
        for (name, typed) in [(automatic[1], "\(rowName)\n"), (rowName, "\u{7f}\n")] {
            try await s.step("Right-click the row \(name)") {
                try s.user.rightClick(try s.found(tabRows(in: window, s: s).dropFirst().first, "the second tab's row"))
            } expect: {
                for item in ["Rename tab…", "Split right", "Split down", "Close tab", "Close other tabs"] {
                    _ = try s.ui.menuItem(item, in: window)
                }
            }
            if name == automatic[1] { await s.shot("row-menu", of: window) }
            try await s.step("Click Rename tab…") {
                try s.user.press(try s.ui.menuItem("Rename tab…", in: window))
            } expect: {
                let row = try renameRow(in: window, s: s)
                let focused = (window.firstResponder as? NSView)?.isDescendant(of: row) == true
                try s.check(focused, "the field in the row focused", got: "\(window.firstResponder as Any)")
                try s.check(
                    (window.firstResponder as? NSTextView)?.selectedRange().length == name.utf16.count,
                    "\(name) selected",
                    got: "\((window.firstResponder as? NSTextView)?.selectedRange() as Any)"
                )
            }
            if name == automatic[1] { await s.shot("row-rename", of: window) }
            let back = name == rowName
            try await s.step(back ? "Delete the name and press Return" : "Type \(rowName) and press Return") {
                s.user.type(typed, in: window)
            } expect: {
                let names = back ? automatic : [automatic[0], rowName]
                try ScenarioCheckFailure.requireEqual(rowNames(in: window, s: s), names, "the tab rows")
                try ScenarioCheckFailure.requireEqual(project.openTabs.map(project.tabState.title), names, "the tabs")
                try s.check(
                    sidebarViews(in: window, s: s).allSatisfy { !($0 is TabRenameRow) },
                    "no name field in the sidebar",
                    got: "still one"
                )
            }
        }
    }

    /// The names the tab rows under YOUR BRANCH show, top to bottom: each the text its tooltip names.
    private static func rowNames(in window: NSWindow, s: ScenarioContext) -> [String] {
        tabRows(in: window, s: s).map { row in
            UIProbe.subtree(row).compactMap { $0 as? NSTextField }.first { $0.toolTip != nil }?.stringValue ?? ""
        }
    }

    /// The row of the tab being renamed.
    private static func renameRow(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        try s.found(sidebarViews(in: window, s: s).first { $0 is TabRenameRow }, "the name field in the sidebar")
    }

    // MARK: - A copy the hook makes

    static let hooked = "agent-d4e5f6a"

    /// The real `worktree-create` hook makes a copy for the second claude's subagent while shop's slow
    /// `post-checkout` keeps it without its marker for a while: its row is never under YOUR BRANCH, only under the
    /// second tab once the marker names it.
    private static func hookCopyUnderItsTab(
        repo: URL,
        window: NSWindow,
        project: ProjectStore,
        second: PaneModel,
        s: ScenarioContext
    ) async throws {
        try await s.prepare("shop's post-checkout hook takes 2 s: git lists a new worktree well before its marker") {
            let hooks = URL(
                filePath: try await s.disk.git(
                    ["rev-parse", "--path-format=absolute", "--git-path", "hooks"],
                    in: repo
                )
            )
            try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: true)
            let hook = hooks.appending(path: "post-checkout")
            try Data("#!/bin/sh\nsleep 2\n".utf8).write(to: hook)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: hook.path(percentEncoded: false)
            )
        }
        let tabs = project.tabs(for: project.main)
        let secondTab = try s.found(
            tabs.first { $0.orderedPanes.contains { $0 === second } },
            "the second claude's tab"
        )
        let session = try s.found(second.sessionID, "the session Drakkar started the second claude with")
        let run = HookRun()
        var places: CopyPlaces?
        // Each poll of the sidebar until the hook is done: a ⑂ row above the first tab that counts the new copy.
        var glimpses: [String] = []
        try await s.step(
            "The second claude starts a subagent with isolation: worktree: Claude Code runs worktree-create",
            within: .seconds(30)
        ) {
            places = CopyPlaces(of: hooked, in: project)
            Task {
                do {
                    run.result = try await AgentCopiesScenario.runWorktreeCreate(
                        for: second,
                        in: repo,
                        session: session,
                        name: hooked,
                        s: s
                    )
                } catch {
                    run.error = error
                }
            }
        } expect: {
            let rows = tabRows(in: window, s: s)
            if let firstTab = rows.first.map(frame(of:)) {
                let above = groupRows("2 agent worktrees", in: window, s: s).filter {
                    frame(of: $0).minY >= firstTab.maxY
                }
                if !above.isEmpty { glimpses.append(above.compactMap { $0.accessibilityLabel() }.joined()) }
            }
            if let error = run.error { throw error }
            let result = try s.found(run.result, "worktree-create done", got: "still running")
            try s.check(result.succeeded, "worktree-create to succeed", got: result.stderrText)
            let seen = try s.found(places, "the copy's places").places
            try s.check(
                seen.allSatisfy { $0 == secondTab.id } && !seen.isEmpty,
                "\(hooked) only ever under the second tab",
                got: seen.map { place in
                    place.map { id in id == secondTab.id ? "second tab" : "another tab" } ?? "YOUR BRANCH"
                }
                .joined(separator: ", ")
            )
            try s.check(glimpses.isEmpty, "no ⑂ row above the first tab counting \(hooked)", got: "\(glimpses)")
            let secondRow = frame(of: try s.found(rows.dropFirst().first, "the second tab's row"))
            let group = try s.found(
                groupRows("2 agent worktrees", in: window, s: s).first { abs(frame(of: $0).maxY - secondRow.minY) < 1 },
                "the ⑂ 2 agent worktrees row right under the second tab"
            )
            let copy = frame(of: try s.ui.sidebarButton(hooked, in: window))
            try s.check(
                copy.maxY <= frame(of: group).minY + 1,
                "\(hooked) in the open row under the second tab",
                got: "\(copy) under \(frame(of: group))"
            )
        }
        places?.stop()
        await s.shot("hook-copy-under-tab", of: window)

        try await s.prepare("The subagent commits its work; shop's post-checkout hook goes") {
            let hooks = URL(
                filePath: try await s.disk.git(
                    ["rev-parse", "--path-format=absolute", "--git-path", "hooks"],
                    in: repo
                )
            )
            try FileManager.default.removeItem(at: hooks.appending(path: "post-checkout"))
            let copy = try s.found(
                project.agentWorktrees(of: project.main).first { $0.folderName == hooked },
                "\(hooked) among main's agent worktrees"
            )
            try await s.disk.commit("Work of \(hooked)", writing: ["\(hooked).txt": "\(hooked)\n"], in: copy.path)
        }
    }

    /// The outcome of a `worktree-create` run in the background.
    @MainActor
    private final class HookRun {
        var result: ProcessResult?
        var error: (any Error)?
    }

    /// Each place in turn where the lists the sidebar draws put the copy `name`, from when it is made: the tab of
    /// YOUR BRANCH whose row it stands under, `nil` for YOUR BRANCH's own ⑂ row.
    @MainActor
    private final class CopyPlaces {
        private(set) var places: [UUID?] = []
        private let name: String
        private let project: ProjectStore
        private var isStopped = false

        init(of name: String, in project: ProjectStore) {
            self.name = name
            self.project = project
            follow()
        }

        func stop() {
            isStopped = true
        }

        /// Notes the copy's place, then again at each change of what it depends on.
        private func follow() {
            guard !isStopped else { return }
            let place = withObservationTracking {
                current()
            } onChange: { [weak self] in
                Task { @MainActor in self?.follow() }
            }
            if let place, places.last != place { places.append(place) }
        }

        /// The copy's place now; `nil` while no row lists it.
        private func current() -> UUID?? {
            let main = project.main.path
            let tabs: [UUID?] = [nil] + project.tabs(for: project.main).map(\.id)
            return tabs.first { tab in
                project.agentCopies.agentWorktrees(under: main, tab: tab).contains { $0.folderName == name }
            }
        }
    }

    /// The hint of the ⑂ row under YOUR BRANCH while its tabs are listed.
    static let closedTabHint = "Copies whose tab is closed"

    /// The `⑂ 1 agent worktree` row right under the second tab's row.
    private static func ownedGroup(in window: NSWindow, s: ScenarioContext) throws(ScenarioCheckFailure) -> NSView {
        let tabs = tabRows(in: window, s: s)
        let secondTab = try s.found(tabs.dropFirst().first, "the second tab's row")
        let found = groupRows("1 agent worktree", in: window, s: s).first {
            abs(frame(of: $0).maxY - frame(of: secondTab).minY) < 1
        }
        return try s.found(found, "the ⑂ row under the second tab")
    }

    /// The branch the subagent moves its copy onto, which names the copy's row.
    static let ownBranch = "fix/io"

    /// The icons of a sidebar row, left to right.
    private static func icons(in row: NSView) -> [NSView] {
        UIProbe.subtree(row).filter { $0 is IconView && !$0.isHidden }
            .sorted { frame(of: $0).minX < frame(of: $1).minX }
    }

    private static func commandCopyUnderItsTab(
        repo: URL,
        window: NSWindow,
        second: PaneModel,
        s: ScenarioContext
    ) async throws {
        let session = try s.found(second.sessionID, "the second claude's session")
        func tell(_ name: ClaudeHookEvent.Name) {
            s.app.store.handle(
                ClaudeHookEvent(
                    name: name,
                    sessionID: session,
                    agentID: second.agentID,
                    toolName: "Bash",
                    toolInput: .init(command: "git worktree add -b by-hand .claude/worktrees/by-hand")
                )
            )
        }
        try await s.prepare("The second claude runs git worktree add, which Drakkar's hook does not see") {
            tell(.preToolUse)
            let copy = repo.appending(path: ".claude/worktrees/by-hand", directoryHint: .isDirectory)
            _ = try await s.disk.git(
                ["worktree", "add", "-q", "-b", "by-hand", copy.path(percentEncoded: false), "HEAD"],
                in: repo
            )
            tell(.postToolUse)
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: session, agentID: second.agentID))
        }
        try await s.step("Look at the second tab") {
        } expect: {
            let row = frame(of: try s.found(tabRows(in: window, s: s).dropFirst().first, "the second tab's row"))
            let isUnderIt = groupRows("3 agent worktrees", in: window, s: s).contains {
                abs(frame(of: $0).maxY - row.minY) < 1
            }
            try s.check(isUnderIt, "the ⑂ 3 agent worktrees row right under the second tab", got: "not there")
            _ = try s.ui.sidebarButton("by-hand", in: window)
        }
        await s.shot("command-copy-under-tab", of: window)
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
#endif
