#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// An agent's child workspaces, each with a skill of its own, in a repository that keeps `.claude/` out
/// of git.
///
/// While their parent is on a detached HEAD, form's `merge_workspace` is refused and main stays as it was.
/// cart, merged into the parent with a skill edit that conflicts with the parent's, stays listed and
/// merged once its agent stops, its row saying why: `merged · 1 file not carried`. The parent deleted and
/// gone for good, Merge into main… in Review takes form and then cart, the conflict with the gone parent
/// dropped, into main, each with its skill edit.
enum MergedChildScenario {
    static let skill = ".claude/skills/build/SKILL.md"
    // cart, form and main each change their own line of the skill, the parent cart's.
    static let agreed = "one\ntwo\nthree\nfour\nfive\nsix\n"
    static let parents = "one\nparent's\nthree\nfour\nfive\nsix\n"
    static let carts = "one\ncart's\nthree\nfour\nfive\nsix\n"
    static let forms = "one\ntwo\nthree\nform's\nfive\nsix\n"
    static let mains = "one\ntwo\nthree\nfour\nfive\nsix from main\n"
    static let formMerged = "one\ntwo\nthree\nform's\nfive\nsix from main\n"
    static let bothMerged = "one\ncart's\nthree\nform's\nfive\nsix from main\n"
    static let file = "form.txt"

    static let scenario = Scenario(
        block: .mcp,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals+MergedChildren.swift",
            "Sources/DrakkarState/Review/HostDeletes+MergedChildren.swift",
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals+Hold.swift",
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals.swift",
            "Sources/DrakkarState/Project/AgentCopies/AgentCopies+Files.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Create.swift",
            "Sources/DrakkarState/Agents/AgentWorkspaceBroker+Merge.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+AgentMerge.swift",
            "Sources/DrakkarState/Review/ReviewStore+Finish.swift",
            "Sources/DrakkarState/Review/Finish/ReviewFinish+Merge.swift",
            "Sources/DrakkarHost/Workspaces/EngineRemovals+Merge.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Checks.swift",
            "Sources/DrakkarHost/Workspaces/WorkspaceMerger+Run.swift",
            "Sources/DrakkarProtocol/Workspaces/WorkspaceMerge.swift",
            "Sources/DrakkarModel/Worktrees/WorkspaceMerge.swift",
            "Sources/DrakkarState/Review/MergeTarget.swift",
            "Sources/DrakkarState/Project/Removals/WorkspaceRemovals+Merged.swift",
            "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Children.swift",
            "Sources/DrakkarHost/Workspaces/AgentFilesSync.swift",
            "Sources/DrakkarHost/Workspaces/AgentFileTree.swift",
            "Sources/DrakkarProtocol/Workspaces/HostAgentFiles.swift",
            "Sources/DrakkarModel/Worktrees/AgentFilesSyncing.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentStatusScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "claude in a workspace makes the children form and cart with create_workspaces; with the parent on a "
            + "detached HEAD form's merge_workspace is refused, main untouched; cart merged into the parent with a "
            + "skill edit that conflicts with the parent's stays listed and merged after its claude stops, its row "
            + "saying merged · 1 file not carried; the "
            + "parent deleted and purged, Merge into main… takes form, then cart despite its conflict with the gone "
            + "parent, into main with their skill edits"
    ) { s in
        let repo = try await s.prepare("Make shop that keeps .claude out of git, with a skill in it") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": ".claude/\n"], in: repo)
            try s.disk.write(agreed, to: skill, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (parent, creator) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let place = Place(repo: repo, window: window, project: project, parent: parent)
        let form = try await makeChild("form", in: place, s: s)
        let cart = try await makeChild("cart", in: place, s: s)

        try await s.step("Click form's tab in the tab strip") {
            try s.user.press(try AgentStatusScenario.stripTab(form.tab, of: project, in: window, s: s))
        } expect: {
            try s.check(project.activeTab === form.tab, "form's tab in front", got: "another tab")
            try s.requireTyping(into: form.agent, in: window)
        }
        try await s.prepare("form's claude edits its skill and commits \(file)") {
            try s.disk.write(forms, to: skill, in: form.workspace.path)
            try await s.disk.commit("Add the form", writing: [file: "form\n"], in: form.workspace.path)
        }

        try await refusedWhileDetached(form, in: place, s: s)
        try await keptWithConflict(cart, in: place, s: s)
        try await deleteParent(creator: creator, in: place, s: s)
        try await mergeIntoMain(form.workspace, bringing: (file, "form\n"), skill: formMerged, in: place, s: s)
        try await mergeIntoMain(cart.workspace, bringing: ("cart.txt", "cart\n"), skill: bothMerged, in: place, s: s)
    }

    /// The project window and the parent workspace whose claude makes the children.
    struct Place {
        let repo: URL
        let window: NSWindow
        let project: ProjectStore
        let parent: WorkspaceModel
    }

    /// A child workspace with its tab and claude.
    struct Child {
        let workspace: WorkspaceModel
        let tab: TabModel
        let agent: PaneModel
    }

    /// The parent's claude calls `create_workspaces` for `name`: a child workspace with the skill as the
    /// parent has it and a tab of its own claude, laid out in the strip.
    static func makeChild(_ name: String, in place: Place, s: ScenarioContext) async throws -> Child {
        let (window, project) = (place.window, place.project)
        var made: Child?
        try await s.step("claude calls create_workspaces for \(name)", within: .seconds(30)) {
            let task = #"{"tasks":[{"task":"Do the \#(name)","name":"\#(name)","type":"feature"}]}"#
            s.user.type("mcp \(DrakkarMCPTools.createWorkspaces) \(task)\n", in: window)
        } expect: {
            let child = try s.found(
                project.workspaces.first { $0.name == name && $0.record.createdBy == .agent },
                "the child workspace \(name)"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: child.path), agreed, "\(name)'s skill")
            let tab = try s.found(project.tabs(for: child).first, "the tab of \(name)")
            let agent = try s.found(tab.agentPane, "\(name)'s claude")
            // The strip lays a new tab out on its next pass: a click comes once it has its place.
            let button = try AgentStatusScenario.stripTab(tab, of: project, in: window, s: s)
            try s.check(UIProbe.isOnScreen(button), "\(name)'s tab laid out in the strip", got: "not yet")
            made = Child(workspace: child, tab: tab, agent: agent)
        }
        return try s.found(made, "\(name), its tab and claude")
    }

    /// With the parent on a detached HEAD, form's claude calls `merge_workspace`: refused, as the merge
    /// would go into main, and main stays as it was.
    ///
    /// The parent back on its branch is form's target again.
    private static func refusedWhileDetached(_ child: Child, in place: Place, s: ScenarioContext) async throws {
        let (repo, project, parent) = (place.repo, place.project, place.parent)
        let name = child.workspace.name
        let branch = try s.found(parent.branch, "the parent's branch")
        let main = try await s.prepare("claude in the parent checks out a detached HEAD") {
            _ = try await s.disk.git(["checkout", "-q", "--detach"], in: parent.path)
            await project.refreshGit()
            return try await s.disk.hash(in: repo)
        }

        try await s.step("\(name)'s claude calls merge_workspace: refused, its parent detached", within: .seconds(30)) {
            s.user.type("mcp \(DrakkarMCPTools.mergeWorkspace) {}\n", in: place.window)
        } expect: {
            // The answer is long lines, wrapped by the terminal.
            let screen = try s.ui.screen(of: child.agent).replacingOccurrences(of: "\n", with: "")
            let refusal =
                "Not merged: \(name)'s parent workspace has no branch checked out, so the merge would go "
                + "into main instead. Try again once the parent is back on its branch."
            try s.check(screen.contains(refusal), "the merge refused", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), main, "main's HEAD")
            try s.check(!s.disk.exists(repo.appending(path: file)), "no \(file) in main", got: "merged")
            try s.check(!child.workspace.isMerged, "\(name) not merged", got: "marked merged")
        }
        await s.shot("refused-detached", of: place.window)

        try await s.prepare("claude in the parent checks out its branch again") {
            _ = try await s.disk.git(["checkout", "-q", branch], in: parent.path)
            await project.refreshGit()
        }
        try await s.step("Look at \(name)'s merge target") {
        } expect: {
            let target = project.mergeTarget(of: child.workspace)
            try s.check(target.isParent, "\(name) merges into its parent again", got: target.name)
        }
    }

    /// The parent and cart change the same line of the skill; the parent's claude merges cart's branch
    /// and cart's claude stops: cart stays listed and merged, its skill edit kept as a conflict, which its
    /// row names with the number of files and its tooltip with where they were not carried.
    private static func keptWithConflict(_ child: Child, in place: Place, s: ScenarioContext) async throws {
        let (window, project, parent) = (place.window, place.project, place.parent)
        let (workspace, agent) = (child.workspace, child.agent)
        let name = workspace.name
        try await s.prepare("The parent and \(name) change one line of the skill; the parent merges \(name)") {
            try s.disk.write(parents, to: skill, in: parent.path)
            try s.disk.write(carts, to: skill, in: workspace.path)
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: workspace.path)
            let branch = try s.found(workspace.branch, "\(name)'s branch")
            _ = try await s.disk.git(["merge", "--no-ff", "-q", "-m", "Merge \(name)", branch], in: parent.path)
            await project.refreshGit()
        }
        try await s.step("Look at \(name)'s row and the notice of its synced files", within: .seconds(30)) {
        } expect: {
            try s.check(workspace.isMerged, "\(name) marked merged", got: "not merged")
            _ = try s.ui.workspaceRow(name, in: window)
            try s.check(
                s.ui.labels("Synced files updated: 0", in: window).isEmpty,
                "no “Synced files updated: 0”",
                got: "it"
            )
            _ = try s.ui.label("Synced files not carried: 1", in: window)
        }

        try await s.prepare("\(name)'s claude ends its turn (Stop)") {
            s.app.store.handle(ClaudeHookEvent(name: .stop, sessionID: agent.sessionID ?? name, agentID: agent.agentID))
        }
        // Drakkar checks a merged child once its agent stops: kept a while past that check, it stays.
        var keptSince: ContinuousClock.Instant?
        try await s.step("Look at \(name)'s row after its claude stopped", within: .seconds(30)) {
        } expect: {
            let kept = project.workspaces.contains { $0 === workspace } && s.disk.exists(workspace.path)
            if !kept { keptSince = nil }
            try s.check(kept, "\(name) still listed, its folder there", got: "removed")
            let row = try s.ui.workspaceRow(name, in: window)
            try s.check(workspace.isMerged, "\(name) marked merged", got: "not merged")
            try s.check(!agent.displayStatus.isBusy, "\(name)'s claude stopped", got: "\(agent.displayStatus)")
            _ = try s.ui.label("merged · 1 file not carried", in: window, inside: row)
            try ScenarioCheckFailure.requireEqual(
                row.toolTip,
                "1 synced file not carried to \(parent.name)",
                "\(name)'s row tooltip"
            )
            try ScenarioCheckFailure.requireEqual(
                workspace.agentFileConflicts.map(\.path),
                [skill],
                "\(name)'s agent-file conflicts"
            )
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: workspace.path), carts, "its skill")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: parent.path), parents, "parent's skill")
            let since = keptSince ?? .now
            keptSince = since
            try s.check(.now - since >= .seconds(3), "\(name) kept for 3 s", got: "\(.now - since)")
        }
        await s.shot("kept-with-conflict", of: window)
    }

    /// Delete of the parent from its row, its work dropped; once Undo is over it is gone for good.
    private static func deleteParent(creator: PaneModel, in place: Place, s: ScenarioContext) async throws {
        let (repo, window, project, parent) = (place.repo, place.window, place.project, place.parent)
        let name = parent.name
        try await s.prepare("Undo of a Delete lasts 3 s; main changes another line of the skill") {
            s.app.store.trashUndoWindow = .seconds(3)
            try s.disk.write(mains, to: skill, in: repo)
        }
        try await s.step("Click the \(name) row") {
            try s.user.press(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(tab.agentPane === creator, "the tab of \(name) in front", got: "another")
        }
        try await s.step("Right-click the \(name) row") {
            try s.user.rightClick(try s.ui.workspaceRow(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            // Its own skill edit was never carried to main.
            let tick = try s.ui.checkbox("Delete this work too", in: window, inside: dialog)
            try s.check(!tick.isOn, "“Delete this work too” off", got: "on")
        }
        await s.shot("delete-parent", of: window)

        try await s.step("Tick Delete this work too and confirm", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
            // `Delete anyway` while a program runs in it.
            let run =
                try (try? s.ui.button("Delete workspace", in: window, inside: dialog))
                ?? s.ui.button("Delete anyway", in: window, inside: dialog)
            try s.user.press(run)
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(parent.path), "the parent's folder gone", got: "still there")
        }

        let worktrees = try await s.disk.commonDir(of: repo).appending(path: "worktrees", directoryHint: .isDirectory)
        try await s.step("Wait for Undo to end: the parent is purged", within: .seconds(30)) {
        } expect: {
            let entries =
                (try? FileManager.default.contentsOfDirectory(at: worktrees, includingPropertiesForKeys: nil)) ?? []
            let trashed = entries.filter { s.disk.exists($0.appending(path: TrashedWorktree.markFileName)) }
            try s.check(trashed.isEmpty, "nothing left in the trash", got: trashed.map(\.lastPathComponent).joined())
        }
    }

    /// Merge into main… of `child` in Review: its commit and its skill edit reach main, the lines main and
    /// earlier merges changed kept.
    private static func mergeIntoMain(
        _ child: WorkspaceModel,
        bringing commit: (path: String, text: String),
        skill expected: String,
        in place: Place,
        s: ScenarioContext
    ) async throws {
        let (repo, window, project) = (place.repo, place.window, place.project)
        let name = child.name
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .workspaces, "the mode")
            _ = try s.ui.workspaceRow(name, in: window)
        }
        try await s.step("Click the \(name) row") {
            try s.user.press(try s.ui.workspaceRow(name, in: window))
        } expect: {
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(project.workspace(of: tab) === child, "the tab of \(name) in front", got: "another")
        }
        try await s.step("Press ⌘4 (Review of \(name))", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.viewState.mode, .review, "the mode")
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            let merge = try s.ui.button("Merge", in: window, inside: dialog)
            try s.check(merge.isEnabled, "Merge enabled", got: s.ui.summary(of: window))
        }
        await s.shot("merge-into-main", of: window)

        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            if let conflict = s.ui.dialog("Can’t merge cleanly", in: window) {
                let texts = UIProbe.subtree(conflict).compactMap { ($0 as? NSTextField)?.stringValue }
                throw ScenarioCheckFailure(expected: "no Can’t merge cleanly", actual: texts.joined(separator: " | "))
            }
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge into closed", got: "still open")
            let brought = try s.disk.read(commit.path, in: repo)
            try ScenarioCheckFailure.requireEqual(brought, commit.text, "main's \(commit.path)")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: repo), expected, "main's skill")
            try s.check(child.isMerged, "\(name) marked merged", got: "not merged")
        }
        await s.shot("\(name)-merged-into-main", of: window)
    }
}
#endif
