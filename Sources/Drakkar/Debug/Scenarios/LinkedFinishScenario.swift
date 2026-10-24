import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// Merge and Push of one worktree of a linked workspace, and a rename under a busy agent.
///
/// Merge into main… of the app worktree warns in yellow about what the backend worktree keeps: its commit
/// and its uncommitted files, which the merge leaves out. Push branch of the unnamed `ws-N` branch refuses
/// the rename while claude works there, in the red line under Name with Push disabled; once claude is idle
/// the line goes, Push renames and pushes, and the Pushed notice tells what the backend did not push.
/// Create pull request then warns in yellow under Branch that the backend's work is not in it.
///
/// A subagent's copy in backend, made by the real `worktree-create` hook from the backend worktree, edits
/// a skill through its link: the edit is the backend worktree's, and Delete… of the workspace lists it
/// under LOST WITH IT beside its own repository's.
enum LinkedFinishScenario {
    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Review/ReviewStore+LinkedFinish.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/ReviewTypes.swift",
            "Sources/DrakkarUI/Review/ReviewDialogs.swift",
            "Sources/DrakkarUI/Review/PushBranchDialog.swift",
            "Sources/DrakkarUI/Review/BranchNameField.swift",
            "Sources/DrakkarUI/Review/PullRequestDialog.swift",
            "Sources/DrakkarUI/Review/ReviewCoordinator.swift",
            "Sources/DrakkarUI/Components/NoticeView.swift",
            "Sources/DrakkarState/Project/ProjectStore+LinkedWorkspace.swift",
            "Sources/DrakkarState/Review/ReviewStore+LinkedDelete.swift",
        ).adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "A linked workspace in app and backend: Merge into main… of app warns that backend keeps a commit and "
            + "2 uncommitted files; Push branch refuses the rename while claude works, under Name with Push "
            + "disabled; once claude is idle Push renames and pushes, and the notice says what backend did not push; "
            + "Create pull request warns that backend's work is not in it; a subagent's copy in backend edits the "
            + "skill through its link, and Delete… lists that edit as the backend worktree's"
    ) { s in
        let (app, backend, remote) = try await s.prepare(
            "Make app with origin, and backend that keeps .claude out of git with a skill"
        ) {
            let app = try await s.disk.makeGitRepository("app")
            let remote = try await s.disk.addOrigin("app-origin.git", to: app)
            let backend = try await s.disk.makeGitRepository("backend")
            // Before the workspace: its backend worktree gets its own copy of the skill, which its agents'
            // copies link to; without the folder-only slash, so the pattern hides that link from git too.
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": ".claude\n"], in: backend)
            try s.disk.write("Build it.\n", to: skill, in: backend)
            return (app, backend, remote)
        }
        let window = try await s.openProject(app)
        let project = try s.ui.project(at: app)

        try await s.prepare("The user creates a workspace in app, Also in backend, in New workspace") {
            await project.newWorkspace(NewWorkspaceRequest(agent: .claude, alsoIn: [AlsoIn(projectRoot: backend)]))
        }
        try await s.step("Look at the window: the first New workspace asks first") {
        } expect: {
            _ = try s.ui.requireDialog("Set up workspaces for app?", in: window)
        }
        var made: (workspace: WorkspaceModel, pane: PaneModel)?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Set up workspaces for app?", in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let workspace = try s.found(project.workspaces.first, "a workspace", got: "none")
            _ = try s.found(s.app.store.link(of: workspace), "a linked workspace", got: "a plain one")
            made = (workspace, try s.runningClaude(in: project))
        }
        let (workspace, pane) = try s.found(made, "the linked workspace")
        let link = try s.found(s.app.store.link(of: workspace), "the link of \(workspace.name)")
        let other = try s.found(link.others(than: workspace.path).first, "the backend worktree").worktree
        let name = workspace.name

        try await s.prepare("claude commits in \(name) of app; in backend it commits once and leaves 2 files") {
            try await s.disk.commit("Invoice export", writing: ["export.txt": "csv\n"], in: workspace.path)
            try await s.disk.commit("Invoice API", writing: ["api.txt": "get\n"], in: other)
            try s.disk.write("draft\n", to: "handler.txt", in: other)
            try s.disk.write("draft\n", to: "schema.txt", in: other)
        }

        try await s.step("Press ⌘3 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("3", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }

        let mergeWarning = "\(name) in backend has 1 commit not in main and 2 uncommitted files; they are not merged."
        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.label(mergeWarning, in: window, inside: dialog)
            let merge = try s.ui.button("Merge", in: window, inside: dialog)
            try s.check(merge.isEnabled, "Merge enabled: the warning does not stop it", got: "disabled")
        }
        await s.shot("merge-linked-warning", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge into closed", got: "still open")
        }

        // claude has sent no hook yet: it counts as working.
        let refusal = "An agent in \(name) is working. Rename the branch when it stops."
        try await openPushBranch(window, s: s)
        try await s.step("Look under Name: the rename is refused while claude works") {
        } expect: {
            let dialog = try s.ui.requireDialog("Push branch", in: window)
            _ = try s.ui.label(refusal, in: window, inside: dialog)
            let push = try s.ui.button("Push", in: window, inside: dialog)
            try s.check(!push.isEnabled, "Push disabled", got: "enabled")
        }
        await s.shot("push-busy-refusal", of: window)

        try await s.prepare("claude starts its session and waits for a prompt") {
            s.app.store.handle(HookEvent(name: .sessionStart, sessionID: "linked", agentID: pane.agentID))
        }
        try await s.step("Look under Name again: the refusal is gone, Push is back") {
        } expect: {
            let dialog = try s.ui.requireDialog("Push branch", in: window)
            try s.check(s.ui.labels(refusal, in: window).isEmpty, "no refusal", got: "“\(refusal)”")
            let push = try s.ui.button("Push", in: window, inside: dialog)
            try s.check(push.isEnabled, "Push enabled", got: "disabled")
        }

        let branch = "feature/\(name)"
        let pushWarning = "\(name) in backend has 1 unpushed commit and 2 uncommitted files; they were not pushed."
        var warned = false
        try await s.step("Click Push", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Push branch", in: window)
            try s.user.press(try s.ui.button("Push", in: window, inside: dialog))
        } expect: {
            let notice = s.ui.views(in: window).compactMap { $0 as? NSTextField }
            if notice.contains(where: { $0.stringValue.contains(pushWarning) }) { warned = true }
            try s.check(s.ui.dialog("Push branch", in: window) == nil, "Push branch closed", got: "still open")
            let tip = try await s.disk.git(["rev-parse", branch], in: remote)
            try ScenarioCheckFailure.requireEqual(tip, try await s.disk.hash(in: workspace.path), "origin's \(branch)")
            try s.check(warned, "the Pushed notice with “\(pushWarning)”", got: "none")
        }

        let pullRequestWarning =
            "\(name) in backend has 1 commit not in main and 2 uncommitted files; they are not in this pull request."
        try await openMenuItem("Push and create PR…", window, s: s)
        try await s.step("Look under Branch: the yellow line on backend", within: .seconds(30)) {
        } expect: {
            let dialog = try s.ui.requireDialog("Create pull request", in: window)
            _ = try s.ui.label(pullRequestWarning, in: window, inside: dialog)
        }
        await s.shot("pull-request-linked-warning", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Create pull request", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(
                s.ui.dialog("Create pull request", in: window) == nil,
                "Create pull request closed",
                got: "still open"
            )
        }

        try await deleteListsOtherCopy(name: name, other: other, window: window, s: s)
    }

    static let skill = ".claude/skills/build/SKILL.md"
    static let copyName = "agent-b7"

    /// A subagent's copy in backend edits the skill through its link, so the edit is the backend worktree's:
    /// Delete… of the workspace lists it under that repository; Cancel keeps everything.
    private static func deleteListsOtherCopy(name: String, other: URL, window: NSWindow, s: ScenarioContext)
        async throws
    {
        let copy = try await s.prepare("claude in \(name) of backend has a subagent edit the skill in its copy") {
            let copy = try await AgentCopiesScenario.makeHookCopy(
                copyName,
                of: other,
                agentID: nil,
                session: UUID().uuidString.lowercased(),
                s: s
            )
            // A branch of its own: the automatic removal leaves the copy, to show it holds nothing.
            _ = try await s.disk.git(["switch", "--quiet", "-c", "mine-\(copyName)"], in: copy)
            try s.disk.write("Build it twice.\n", to: skill, in: copy)
            return copy
        }

        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            _ = try s.ui.workspaceRow(name, in: window)
        }

        try await s.step("Right-click \(name)") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }

        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            _ = try s.ui.label("1 synced file in backend not carried to main: \(skill)", in: window, inside: dialog)
            let copyRows = UIProbe.subtree(dialog).compactMap { ($0 as? NSTextField)?.stringValue }
                .filter { $0.contains(" in \(copyName) not carried") }
            try s.check(copyRows.isEmpty, "no agent files of \(copyName): it has none", got: "\(copyRows)")
            _ = try s.ui.button("Delete both", in: window, inside: dialog)
        }
        await s.shot("delete-linked-agent-files", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(s.disk.exists(copy), "the copy in backend kept", got: "removed")
            try ScenarioCheckFailure.requireEqual(
                try s.disk.read(skill, in: other),
                "Build it twice.\n",
                "the backend worktree's skill"
            )
        }
    }

    /// Opens Push branch from the ▾ beside Merge into main… in Review's footer.
    private static func openPushBranch(_ window: NSWindow, s: ScenarioContext) async throws {
        try await openMenuItem("Push branch", window, s: s)
        try await s.step("Look at the window: Push branch is open") {
        } expect: {
            _ = try s.ui.requireDialog("Push branch", in: window)
        }
    }

    /// Clicks `title` in the menu of the ▾ beside Merge into main… in Review's footer.
    private static func openMenuItem(_ title: String, _ window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click ▾ beside Merge into main…") {
            let merge = try s.ui.button("Merge into main…", in: window)
            let split = try s.found(merge.superview as? FooterSplitButton, "the split button of Merge")
            try s.user.press(split.more)
        } expect: {
            _ = try s.ui.menuItem(title, in: window)
        }
        try await s.step("Click \(title)") {
            try s.user.press(try s.ui.menuItem(title, in: window))
        } expect: {
            try s.check(s.ui.menuItems(in: window).isEmpty, "the menu closed", got: "still open")
        }
    }
}
