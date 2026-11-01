import AppKit
import DrakkarCore
import DrakkarState
import DrakkarUI
import Foundation

/// A workspace's own edit of an agent file git ignores (`CLAUDE.md`): Review lists it under SYNCED FILES,
/// apart from CHANGED FILES, and Carry synced files copies it into the main checkout with the notice
/// "Synced files updated: 1".
///
/// A new edit not carried waits for "Delete this work too" in Delete; a Merge with Delete of a workspace
/// whose agent files cannot be read keeps it, and its notice opens it in Review. A file merged in a
/// terminal with conflict markers still in stays out of main until they are settled. Merge of a branch that
/// adds `.claude` as a link, where main keeps its own out of git, is refused and leaves main's files. Delete
/// of a workspace whose agent files were made from another base lists its skill edit as lost. A Merge that
/// stops only on `CLAUDE.md` says Drakkar writes main's lines into it, and Ask claude to resolve does so and
/// hands the markers to the workspace's claude in its tab, main untouched.
enum AgentFilesScenario {
    static let file = "CLAUDE.md"
    static let original = "# Shop\n\n## Tests\n- Run the tests before you say done.\n"
    static let edited = "# Shop\n\n## Tests\n- Run the tests while you work.\n"

    static let scenario = Scenario(
        block: .review,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Review/",
            "Sources/DrakkarUI/Diff/",
            "Sources/DrakkarState/Review/",
            "Sources/DrakkarState/Agents/ProjectStore+AgentFiles.swift",
            "Sources/DrakkarState/Agents/ProjectStore+ParentHold.swift",
            "Sources/DrakkarCore/Git/GitParser+Tree.swift",
        ).adding(Scenarios.notices, Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "⌘N asks Set up workspaces for shop?, Nothing to set up makes it; the workspace edits its own CLAUDE.md: "
            + "Review lists it under SYNCED FILES, one closed row beside code until clicked; Carry synced files takes it "
            + "to main; "
            + "Delete of a new edit needs the tick; Merge with Delete keeps a workspace whose agent files cannot be read; "
            + "conflict markers merged in a terminal stay out of main until settled; an agent file claude cannot read "
            + "is marked can’t read and counted in red, and Merge carries the rest without touching main's copy; "
            + "a workspace whose agent files record is spoilt says could not be read and does not open; "
            + "Merge of a branch that adds .claude as a link says why and stays disabled, main's .claude kept; "
            + "Delete of a workspace whose agent files record names another base lists its skill edit as lost; "
            + "Merge stopped only by CLAUDE.md says Drakkar writes main's lines into it, Ask claude to resolve "
            + "puts them between markers in the workspace's CLAUDE.md and sends claude the task, main untouched"
    ) { s in
        let repo = try await s.prepare("Make shop that keeps \(file) out of git, with a \(file)") {
            let repo = try await s.disk.makeGitRepository("shop")
            try await s.disk.commit("Ignore agent files", writing: [".gitignore": "CLAUDE.md\n.claude/\n"], in: repo)
            try s.disk.write(original, to: file, in: repo)
            return repo
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)

        try await s.step("Press ⌘N (claude in a new workspace)") {
            try s.user.press("n", .command, in: window)
        } expect: {
            // Never set up: the first New workspace asks first. git ignores nothing new workspaces miss,
            // only the agent files, which they get.
            let dialog = try s.ui.requireDialog(question, in: window)
            let missing = s.ui.views(in: window).compactMap { $0 as? NSTextField }.filter {
                $0.isDescendant(of: dialog) && $0.stringValue.hasPrefix("Not copied yet")
            }
            try s.check(missing.isEmpty, "no “Not copied yet” line", got: missing.map(\.stringValue).joined())
        }

        var workspace: WorkspaceModel?
        try await s.step("Click Nothing to set up", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog(question, in: window)
            try s.user.press(try s.ui.button("Nothing to set up", in: window, inside: dialog))
        } expect: {
            let made = try s.found(project.workspaces.first, "a workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: made.path), original, "its \(file)")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")

        try await s.prepare("claude in the workspace edits its \(file)") {
            try s.disk.write(edited, to: file, in: made.path)
        }

        try await s.step("Press ⌘4 (Review of the workspace)") {
            try s.user.press("4", .command, in: window)
        } expect: {
            try s.check(project.mode == .review, "the Review mode", got: "\(project.mode)")
            _ = try s.ui.label("SYNCED FILES", in: window)
            _ = try s.ui.carrySyncedFiles(in: window)
            _ = try s.ui.changedFileRow(file, in: window)
            let diff = try s.ui.diffView(in: window)
            let shown = try s.found(diff.document, "a file in the diff")
            try ScenarioCheckFailure.requireEqual(shown.diff.change.path, file, "the file in the diff")
        }
        await s.shot("agent-files", of: window)
        try await foldBesideCode(made, window: window, s: s)

        var sawNotice = false
        try await s.step("Click Carry synced files") {
            try s.user.press(try s.ui.carrySyncedFiles(in: window))
        } expect: {
            if !s.ui.labels("Synced files updated: 1", in: window).isEmpty { sawNotice = true }
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), edited, "main's \(file)")
            try s.check(sawNotice, "the notice “Synced files updated: 1”", got: "none yet")
            try s.check(
                s.ui.labels("SYNCED FILES", in: window).isEmpty,
                "SYNCED FILES gone: nothing left to carry",
                got: "still shown"
            )
        }
        await s.shot("carried", of: window)

        try await deleteWithEdits(made, repo: repo, window: window, s: s)
        try await keptAfterMerge(repo: repo, window: window, project: project, s: s)
        try await markersStayOut(repo: repo, window: window, project: project, s: s)
        try await unreadableStaysOut(repo: repo, window: window, project: project, s: s)
        try await recordUnread(window: window, project: project, s: s)
        try await linkRefused(repo: repo, window: window, project: project, s: s)
        try await elsewhereLost(repo: repo, window: window, project: project, s: s)
        try await askToSettleSynced(repo: repo, window: window, project: project, s: s)
    }

    static let ignore = ".gitignore"
    static let ignored = "CLAUDE.md\n.claude/\n"

    /// Beside a code change SYNCED FILES is one closed row with Carry synced files; a click lists its files
    /// as a tree, `CLAUDE.md` among them.
    private static func foldBesideCode(_ made: WorkspaceModel, window: NSWindow, s: ScenarioContext) async throws {
        try await s.prepare("claude in the workspace also edits its \(ignore)") {
            try s.disk.write(ignored + "# Local notes\n", to: ignore, in: made.path)
        }

        try await s.step("Look at SYNCED FILES beside \(ignore)") {
        } expect: {
            _ = try s.ui.changedFileRow(ignore, in: window)
            let row = try s.ui.agentFilesRow(in: window)
            try ScenarioCheckFailure.requireEqual(row.accessibilityValue() as? String, "closed", "SYNCED FILES")
            _ = try s.ui.carrySyncedFiles(in: window)
            try s.check((try? s.ui.changedFileRow(file, in: window)) == nil, "no \(file) row", got: "listed")
        }
        await s.shot("agent-files-closed", of: window)

        try await s.step("Click SYNCED FILES") {
            try s.user.press(try s.ui.agentFilesRow(in: window))
        } expect: {
            let row = try s.ui.agentFilesRow(in: window)
            try ScenarioCheckFailure.requireEqual(row.accessibilityValue() as? String, "open", "SYNCED FILES")
            _ = try s.ui.changedFileRow(file, in: window)
            _ = try s.ui.changedFileRow(ignore, in: window)
        }
        await s.shot("agent-files-open", of: window)

        try await s.prepare("claude puts its \(ignore) back") {
            try s.disk.write(ignored, to: ignore, in: made.path)
        }
    }

    static let skill = ".claude/skills/build/SKILL.md"

    /// Merge with Delete of a workspace whose agent files cannot be read: the merge goes through, the
    /// workspace stays, and Open in Review on "Merged; ws-2 kept" shows it in Review.
    private static func keptAfterMerge(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.prepare("shop keeps a skill in .claude") {
            try FileManager.default.createDirectory(
                at: repo.appending(path: skill).deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try s.disk.write("Build it.\n", to: skill, in: repo)
        }
        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            // The deleted one may still be listed until the next refresh: the new one has a folder.
            let fresh = project.workspaces.first { s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        let skills = made.path.appending(path: skill).deletingLastPathComponent()
        try await s.prepare("claude commits its work; its skills folder becomes unreadable") {
            try await s.disk.commit("Add the cart", writing: ["cart.txt": "cart\n"], in: made.path)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0],
                ofItemAtPath: skills.path(percentEncoded: false)
            )
        }
        // The scenario's root is emptied after the run: the folder gets its permissions back either way.
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: skills.path(percentEncoded: false)
            )
        }

        try await s.step("Press ⌘4 (Review of the workspace)") {
            try s.user.press("4", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }

        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Merge into", in: window)
        }

        try await s.step("Tick Delete workspace after merge and click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.checkbox("Delete workspace after merge", in: window, inside: dialog))
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            let notice = try s.notice("Merged; \(made.name) kept", in: window)
            try s.check(
                s.noticeTells("Synced files could not be read.", in: window),
                "why: Synced files could not be read.",
                got: s.ui.summary(of: window)
            )
            _ = try s.ui.button("Open in Review", in: window, inside: notice)
            try s.check(s.disk.exists(made.path), "the workspace kept", got: "deleted")
            try s.check(s.disk.exists(repo.appending(path: "cart.txt")), "the merge in main", got: "not merged")
        }
        await s.shot("kept-after-merge", of: window)

        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
            _ = try s.ui.button("Open in Review", in: window)
        }

        try await s.step("Click Open in Review on the notice") {
            try s.user.press(try s.ui.button("Open in Review", in: window))
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
        }
    }

    static let mains = "# Shop\n\n## Tests\n- Run the tests in CI.\n"
    static let workspaces = "# Shop\n\n## Tests\n- Run the tests on save.\n"
    static let settled = "# Shop\n\n## Tests\n- Run the tests on save and in CI.\n"

    /// A workspace merged into main with git in a terminal while main's lines still sit between conflict
    /// markers in its `CLAUDE.md`: main keeps its own, Review says why without Update project, and once
    /// claude settles the markers Carry synced files takes the file.
    private static func markersStayOut(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        let known = Set(project.workspaces.map(\.path))
        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        let main = try await s.disk.currentBranch(of: repo)
        try await s.prepare("main and claude in \(made.name) change one line of \(file); main merged in a terminal") {
            try s.disk.write(mains, to: file, in: repo)
            try s.disk.write(workspaces, to: file, in: made.path)
            try await s.disk.commit("Add the checkout", writing: ["checkout.txt": "checkout\n"], in: made.path)
            try await s.disk.commit("Main moves on", writing: ["main.txt": "main\n"], in: repo)
            _ = try await s.disk.git(["merge", "--quiet", "--no-edit", main], in: made.path)
            await project.refreshGit()
        }

        try await s.step("Look at \(file) in \(made.name)", within: .seconds(30)) {
        } expect: {
            let joined = try s.disk.read(file, in: made.path)
            try s.check(ConflictMarkers.wholeConflict(in: joined), "main's lines between markers", got: joined)
        }

        try await s.prepare("\(made.name) merged into main with git in a terminal, the markers still in") {
            let branch = try s.found(made.branch, "the workspace's branch")
            _ = try await s.disk.git(["merge", "--quiet", "--no-edit", branch], in: repo)
            await project.refreshGit()
        }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("4", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            _ = try s.ui.label("Not carried: \(file) still has conflict markers", in: window)
            try s.check((try? s.ui.button("Update project", in: window)) == nil, "no Update project", got: "shown")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), mains, "main's \(file)")
        }
        await s.shot("markers-not-carried", of: window)

        try await s.prepare("claude in \(made.name) settles the markers") {
            try s.disk.write(settled, to: file, in: made.path)
        }

        var sawNotice = false
        try await s.step("Click Carry synced files") {
            try s.user.press(try s.ui.carrySyncedFiles(in: window))
        } expect: {
            if !s.ui.labels("Synced files updated: 1", in: window).isEmpty { sawNotice = true }
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), settled, "main's \(file)")
            try s.check(sawNotice, "the notice “Synced files updated: 1”", got: "none yet")
        }
    }

    static let reviewer = ".claude/agents/reviewer.md"
    static let reviews = "Review the diff.\n"
    static let reviewsHarder = "Review the diff twice.\n"
    static let carriedPast = "# Shop\n\n## Tests\n- Run the tests before each commit.\n"

    /// A workspace whose `.claude/agents/reviewer.md` cannot be read: Review marks it `can’t read` and
    /// counts it in red on the closed SYNCED FILES row; Merge carries the rest and leaves main's copy of it
    /// as it was.
    private static func unreadableStaysOut(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        try await s.prepare("shop keeps a reviewer agent in .claude/agents") {
            try s.disk.write(reviews, to: reviewer, in: repo)
        }
        let known = Set(project.workspaces.map(\.path))
        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(reviewer, in: made.path), reviews, "its reviewer")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        let locked = made.path.appending(path: reviewer).path(percentEncoded: false)
        try await s.prepare("claude in \(made.name) commits, edits \(file) and \(reviewer); the reviewer is unreadable")
        {
            try await s.disk.commit("Add the payment", writing: ["payment.txt": "payment\n"], in: made.path)
            try s.disk.write(carriedPast, to: file, in: made.path)
            try s.disk.write(reviewsHarder, to: reviewer, in: made.path)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        }
        // Back to readable whether the steps pass or fail: the workspace outlives them.
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("4", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            let row = try s.ui.agentFilesRow(in: window)
            try ScenarioCheckFailure.requireEqual(row.accessibilityValue() as? String, "closed", "SYNCED FILES")
            // Two files changed; the red number past them counts the one not read.
            _ = try s.ui.label("2", in: window, inside: row)
            _ = try s.ui.label("1", in: window, inside: row)
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }
        await s.shot("unreadable-closed", of: window)

        try await s.step("Click SYNCED FILES") {
            try s.user.press(try s.ui.agentFilesRow(in: window))
        } expect: {
            let row = try s.ui.agentFilesRow(in: window)
            try ScenarioCheckFailure.requireEqual(row.accessibilityValue() as? String, "open", "SYNCED FILES")
            let unread = try s.ui.changedFileRow(reviewer, in: window)
            try ScenarioCheckFailure.requireEqual(unread.name, "\(reviewer) · can’t read", "its row")
            _ = try s.ui.changedFileRow(file, in: window)
        }
        await s.shot("unreadable-open", of: window)

        try await s.step("Click Merge into main…") {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Merge into", in: window)
        }

        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            try s.check(s.disk.exists(repo.appending(path: "payment.txt")), "the merge in main", got: "not merged")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), carriedPast, "main's \(file)")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(reviewer, in: repo), reviews, "main's reviewer")
        }
    }

    /// A workspace whose agent files record cannot be read: the SYNCED FILES row says `could not be read`
    /// and a click does not open it.
    private static func recordUnread(window: NSWindow, project: ProjectStore, s: ScenarioContext) async throws {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        let known = Set(project.workspaces.map(\.path))
        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        try await s.prepare("claude in \(made.name) edits \(file); its agent files record gets spoilt") {
            try s.disk.write(editedAgain, to: file, in: made.path)
            let gitdir = try await s.disk.git(["rev-parse", "--absolute-git-dir"], in: made.path)
            let record = URL(filePath: gitdir)
                .appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
            try Data("garbage".utf8).write(to: record)
        }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("4", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            let row = try s.ui.agentFilesRow(in: window)
            try ScenarioCheckFailure.requireEqual(
                row.accessibilityLabel(),
                "Synced files could not be read",
                "the SYNCED FILES row"
            )
            _ = try s.ui.label("could not be read", in: window, inside: row)
        }
        await s.shot("record-unread", of: window)

        var pressed: Bool?
        try await s.step("Click SYNCED FILES") {
            pressed = try s.ui.agentFilesRow(in: window).accessibilityPerformPress()
        } expect: {
            try ScenarioCheckFailure.requireEqual(pressed, false, "the row taking the click")
            let row = try s.ui.agentFilesRow(in: window)
            try s.check(row.accessibilityValue() as? String != "open", "SYNCED FILES closed", got: "open")
            try s.check((try? s.ui.changedFileRow(file, in: window)) == nil, "no \(file) row", got: "listed")
        }
    }

    static let editedAgain = "# Shop\n\n## Tests\n- Run the tests twice.\n"

    /// A workspace whose branch adds `.claude` as a link, where main keeps its own `.claude/` out of git:
    /// Merge into main… says why it would lose main's files and does not run.
    private static func linkRefused(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        let known = Set(project.workspaces.map(\.path))
        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        let main = try await s.disk.currentBranch(of: repo)
        try await s.prepare("claude in \(made.name) puts a link to main's .claude in place of its own and commits it") {
            let link = made.path.appending(path: ".claude", directoryHint: .notDirectory)
            try FileManager.default.removeItem(at: link)
            try FileManager.default.createSymbolicLink(
                at: link,
                withDestinationURL: repo.appending(path: ".claude", directoryHint: .isDirectory)
            )
            _ = try await s.disk.git(["add", "--force", ".claude"], in: made.path)
            _ = try await s.disk.git(["commit", "-q", "-m", "Link the agent files"], in: made.path)
        }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("4", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into main…", in: window)
            try s.check(merge.isEnabled, "Merge into main… enabled", got: "disabled")
        }

        let refusal =
            "The branch adds .claude as a link — merging it would replace \(main)'s own .claude and lose its files. "
            + "Remove the link from the branch first."
        try await s.step("Click Merge into main…", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Merge into main…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            _ = try s.ui.label(refusal, in: window, inside: dialog)
            let merge = try s.ui.button("Merge", in: window, inside: dialog)
            try s.check(!merge.isEnabled, "Merge disabled", got: "enabled")
        }
        await s.shot("merge-link-refused", of: window)

        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Merge into", in: window) == nil, "Merge into closed", got: "still open")
            let link = try? FileManager.default.destinationOfSymbolicLink(
                atPath: repo.appending(path: ".claude", directoryHint: .notDirectory).path(percentEncoded: false)
            )
            try s.check(link == nil, "main's .claude a folder of its own, not a link", got: link ?? "")
            try ScenarioCheckFailure.requireEqual(try s.disk.read(skill, in: repo), "Build it.\n", "main's skill")
            try s.check(s.disk.exists(repo.appending(path: reviewer)), "main's reviewer kept", got: "gone")
        }
    }

    /// Delete of a workspace whose agent files were made from another base than main: its skill edit goes
    /// nowhere else, so LOST WITH IT lists it.
    private static func elsewhereLost(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        let known = Set(project.workspaces.map(\.path))
        var workspace: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            let row = try s.ui.workspaceRow(made.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(made.name) row laid out", got: "not yet")
            workspace = made
        }
        let made = try s.found(workspace, "the new workspace")
        try await s.prepare("claude in \(made.name) edits the skill; its agent files record names another base") {
            try s.disk.write("Build it twice.\n", to: skill, in: made.path)
            let other = repo.deletingLastPathComponent().appending(path: "other-parent", directoryHint: .isDirectory)
            try s.disk.write("Build it.\n", to: skill, in: other)
            let gitdir = try await s.disk.git(["rev-parse", "--absolute-git-dir"], in: made.path)
            let file = URL(filePath: gitdir.trimmingCharacters(in: .whitespacesAndNewlines))
                .appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
            var record = try JSONDecoder().decode(AgentFilesRecord.self, from: Data(contentsOf: file))
            record.base = other.path(percentEncoded: false)
            try JSONEncoder().encode(record).write(to: file)
        }

        try await s.step("Right-click \(made.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(made.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }
        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            _ = try s.ui.label("1 synced file not carried to main: \(skill)", in: window, inside: dialog)
            let run = try s.ui.button("Delete workspace", in: window, inside: dialog)
            try s.check(!run.isEnabled, "Delete workspace off until the tick", got: "enabled")
        }
        await s.shot("delete-elsewhere", of: window)
        try await s.step("Click Cancel") {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Cancel", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(s.disk.exists(made.path), "the workspace kept", got: "deleted")
        }
    }

    /// Delete of the workspace after its agent edited `CLAUDE.md` again: the edit is not carried, so LOST
    /// WITH IT lists it and Delete waits for "Delete this work too".
    private static func deleteWithEdits(_ made: WorkspaceModel, repo: URL, window: NSWindow, s: ScenarioContext)
        async throws
    {
        try await s.prepare("claude in the workspace edits its \(file) again") {
            try s.disk.write(editedAgain, to: file, in: made.path)
        }

        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            _ = try s.ui.workspaceRow(made.name, in: window)
        }

        try await s.step("Right-click \(made.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(made.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }

        try await s.step("Click Delete workspace…") {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("LOST WITH IT", in: window, inside: dialog)
            _ = try s.ui.label("1 synced file not carried to main: \(file)", in: window, inside: dialog)
            let tick = try s.ui.checkbox("Delete this work too", in: window, inside: dialog)
            try s.check(!tick.isOn, "“Delete this work too” off", got: "on")
            let run = try s.ui.button("Delete workspace", in: window, inside: dialog)
            try s.check(!run.isEnabled, "Delete workspace off until the tick", got: "enabled")
        }
        await s.shot("delete-agent-files", of: window)

        try await s.step("Tick Delete this work too and confirm", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.checkbox("Delete this work too", in: window, inside: dialog))
            try s.user.press(try s.ui.button("Delete workspace", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Delete workspace", in: window) == nil, "the dialog closed", got: "still open")
            try s.check(!s.disk.exists(made.path), "the workspace folder gone", got: "it is still there")
            // Not carried: main keeps the version it took before.
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), edited, "main's \(file)")
        }
    }

    static let mainsRule = "# Shop\n\n## Tests\n- Run the tests nightly.\n"
    static let workspacesRule = "# Shop\n\n## Tests\n- Run the tests on every push.\n"

    /// A Merge that stops only on `CLAUDE.md`, changed in the same line in main and the workspace: Can't
    /// merge cleanly says Drakkar writes main's lines into it; Ask claude to resolve does, between conflict
    /// markers in the workspace's file, and types the task to the workspace's claude in its tab.
    private static func askToSettleSynced(repo: URL, window: NSWindow, project: ProjectStore, s: ScenarioContext)
        async throws
    {
        try await s.step("Press ⌘1 (Workspaces)") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .workspaces, "the mode")
        }
        let known = Set(project.workspaces.map(\.path))
        var started: (workspace: WorkspaceModel, pane: PaneModel)?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let fresh = project.workspaces.first { !known.contains($0.path) && s.disk.exists($0.path) }
            let made = try s.found(fresh, "a new workspace", got: "none")
            try s.check(made.syncsAgentFiles, "its own agent files, synced", got: "not synced yet")
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(project.workspace(of: tab) === made, "the workspace's tab in front", got: "another tab")
            started = (made, try s.runningClaude(in: project))
        }
        let (made, pane) = try s.found(started, "the new workspace and its claude")
        let main = try await s.disk.currentBranch(of: repo)
        let head = try await s.prepare("main and claude in \(made.name) change one line of \(file); claude commits") {
            try s.disk.write(mainsRule, to: file, in: repo)
            try s.disk.write(workspacesRule, to: file, in: made.path)
            try await s.disk.commit("Add the wishlist", writing: ["wishlist.txt": "wishlist\n"], in: made.path)
            return try await s.disk.hash(in: repo)
        }

        try await s.step("Press ⌘4 (Review of the workspace)", within: .seconds(30)) {
            try s.user.press("4", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.mode, .review, "the mode")
            // On once Review has read the commit the workspace is ahead with.
            let merge = try s.ui.button("Merge into \(main)…", in: window)
            try s.check(merge.isEnabled, "Merge into \(main)… enabled", got: "disabled")
        }

        try await s.step("Click Merge into \(main)…") {
            try s.user.press(try s.ui.button("Merge into \(main)…", in: window))
        } expect: {
            _ = try s.ui.requireDialog("Merge into", in: window)
        }

        try await s.step("Click Merge", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Merge into", in: window)
            try s.user.press(try s.ui.button("Merge", in: window, inside: dialog))
        } expect: {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            let lead =
                "\(main) and \(made.name) changed the same lines in 1 file. Nothing was merged: \(main) is untouched."
            _ = try s.ui.label(lead, in: window, inside: dialog)
            _ = try s.ui.label("synced file", in: window, inside: dialog)
            let note =
                "Ask ✻ claude: Drakkar writes \(main)’s lines into the synced files between conflict markers for it "
                + "to settle. Resolve myself: Drakkar opens Conflicts, file by file. Either way \(main) stays "
                + "untouched until Merge into \(main)."
            _ = try s.ui.label(note, in: window, inside: dialog)
            let ask = try s.ui.button("Ask ✻ claude to resolve", in: window, inside: dialog)
            try s.check(ask.isEnabled, "Ask claude to resolve enabled", got: "disabled")
        }
        await s.shot("synced-conflict", of: window)

        try await s.step("Click Ask ✻ claude to resolve", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Can’t merge cleanly", in: window)
            try s.user.press(try s.ui.button("Ask ✻ claude to resolve", in: window, inside: dialog))
        } expect: {
            try s.check(s.ui.dialog("Can’t merge cleanly", in: window) == nil, "the dialog closed", got: "still open")
            let joined = try s.disk.read(file, in: made.path)
            try s.check(
                ConflictMarkers.wholeConflict(in: joined) && joined.contains("nightly")
                    && joined.contains("every push"),
                "\(main)'s and the workspace's lines between markers in its \(file)",
                got: joined
            )
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(
                tab.agentPane === pane,
                "the tab of \(made.name)'s claude in front",
                got: project.title(of: tab)
            )
            let screen = try s.ui.screen(of: pane).replacingOccurrences(of: "\n", with: "")
            let task =
                "Merging \(made.branch ?? made.name) into \(main) stops on conflicts in the synced files \(file)."
            try s.check(screen.contains(task), "the task typed to claude", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(try s.disk.read(file, in: repo), mainsRule, "main's \(file)")
            try ScenarioCheckFailure.requireEqual(try await s.disk.hash(in: repo), head, "main's HEAD")
        }
        await s.shot("synced-asked-claude", of: window)
    }

    /// The question before the first workspace of a project never set up.
    private static let question = "Set up workspaces for shop?"
}
