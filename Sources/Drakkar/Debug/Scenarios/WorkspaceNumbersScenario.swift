#if DEBUG
import AppKit
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A deleted workspace's `ws-N` is never handed out again, so nothing Drakkar keeps by its folder passes to a new one.
///
/// shop's ws-1 is renamed login-fix; a Backlog task and a report's point are taken there, Claude Code wrote a session
/// in it and Review keeps a note on it. Deleted and purged, the next ⌘N makes ws-2: its own name in the sidebar, no
/// task, point, session or note of login-fix's.
enum WorkspaceNumbersScenario {
    static let renamed = "login-fix"
    static let task = "Fix the login"
    static let point = "Login fails after a password change"
    static let prompt = "Fix the login form"
    static let note = "Check the redirect"

    static let covers = ScenarioPaths(
        "Sources/DrakkarHost/Workspaces/WorkspaceNumbers.swift",
        "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker.swift",
        "Sources/DrakkarHost/Workspaces/DiskWorkspaceMaker+Groups.swift",
        "Sources/DrakkarHost/Move/WorkspaceMover+Target.swift",
        "Sources/DrakkarModel/Worktrees/WorkspaceEnvironment.swift",
        "Sources/DrakkarState/Project/Setup/WorkspaceSetups+Run.swift",
        "Sources/DrakkarState/Project/Setup/WorkspaceSetups.swift",
        "Sources/DrakkarState/Project/Creation/WorkspaceCreation+Workspaces.swift",
        "Sources/DrakkarState/Project/Creation/GroupWorkspaceForm.swift",
    )

    static let scenario = Scenario(
        block: .workspaces,
        covers: covers.adding(Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "⌘N makes ws-1, renamed \(renamed), with a Backlog task, a report's point, a Claude Code session and a "
            + "Review note of its own; deleted and purged, the next ⌘N makes ws-2, which goes by ws-2 and has none "
            + "of them"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        try await s.prepare("shop's workspaces are set up; Undo lasts 3 s") {
            project.settings.markWorkspaceSetupAnswered()
            s.app.store.trashUndoWindow = .seconds(3)
        }

        let first = try await newWorkspace(project: project, window: window, s: s)
        try s.check(first.folderName == "ws-1", "the first folder ws-1", got: first.folderName)
        try await WorkspaceNameReuseScenario.rename(first, to: renamed, window: window, s: s)
        let review = try s.found(s.app.store.reviews?.store(for: project), "the project's review")
        let report = try await keep(for: first, repo: repo, project: project, review: review, s: s)
        try await s.step("Choose View › Workspaces") {
            try s.user.choose("View", "Workspaces", in: window)
        } expect: {
            _ = try s.ui.workspaceRow(renamed, in: window)
        }
        try await openSessions(window: window, s: s)
        try await filterSessions(by: renamed, window: window, s: s) {
            _ = try s.ui.label("1 of 1", in: window)
            _ = try s.ui.drawnRow(prompt, inListLabeled: "Sessions", in: window)
        }
        try await s.step("Choose View › Workspaces") {
            try s.user.choose("View", "Workspaces", in: window)
        } expect: {
            _ = try s.ui.workspaceRow(renamed, in: window)
        }

        try await WorkspaceNameReuseScenario.delete(renamed, project: project, window: window, s: s)
        try await s.step("Wait for the trash to be purged", within: .seconds(40)) {
        } expect: {
            let branch = try await s.disk.git(["branch", "--list", "ws-1"], in: repo)
            try s.check(branch.isEmpty, "ws-1's branch gone with the purge", got: branch)
        }

        let second = try await newWorkspace(project: project, window: window, s: s)
        try await s.step("Look at the new workspace") {
        } expect: {
            try ScenarioCheckFailure.requireEqual(second.folderName, "ws-2", "the new folder")
            try ScenarioCheckFailure.requireEqual(second.name, "ws-2", "the new workspace's name")
            _ = try s.ui.workspaceRow("ws-2", in: window)
            try s.check((try? s.ui.workspaceRow(renamed, in: window)) == nil, "no row \(renamed)", got: "the row")
            let backlog = try s.found(project.rootBacklog, "shop's backlog")
            let taken = try s.found(backlog.task(1), "the task")
            try s.check(
                taken.status == .todo && taken.link == nil,
                "the task back in Todo, linked to nothing",
                got: "\(taken.status), \(String(describing: taken.link))"
            )
            let plan = try s.found(s.app.store.inbox.item(report)?.planPoints, "the report")
            let path = PathKey.normalized(second.path)
            let folders = plan.flatMap { [$0.taken, $0.released?.taken] }.compactMap { $0?.workspacePath }
            try s.check(
                !folders.contains { PathKey.normalized(URL(filePath: $0, directoryHint: .isDirectory)) == path },
                "no point of the report in ws-2",
                got: "\(plan.map(\.taken))"
            )
            try s.check(
                review.notebook.notes(of: second).isEmpty,
                "no Review note on ws-2",
                got: "\(review.notebook.notes(of: second))"
            )
        }
        await s.shot("ws-2", of: window)
        try await openSessions(window: window, s: s)
        try await filterSessions(by: "ws-2", window: window, s: s) {
            _ = try s.ui.label("0 of 1", in: window)
        }
    }

    private static func openSessions(window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Choose View › Sessions") {
            try s.user.choose("View", "Sessions", in: window)
        } expect: {
            let counts = s.ui.views(in: window).compactMap { ($0 as? NSTextField)?.stringValue }
            try s.check(counts.contains { $0.hasSuffix(" of 1") }, "the one session counted", got: "\(counts)")
        }
    }

    /// ⌘F, ⌘A and `text` typed in the filter of the Sessions list.
    private static func filterSessions(
        by text: String,
        window: NSWindow,
        s: ScenarioContext,
        expect: () throws -> Void
    ) async throws {
        try await s.step("Press ⌘F, ⌘A and type \(text)") {
            try s.user.press("f", .command, in: window)
            try s.user.press("a", .command, in: window)
            s.user.type(text, in: window)
        } expect: {
            let field = window.firstResponder as? NSTextView
            try ScenarioCheckFailure.requireEqual(field?.string, text, "the filter")
            try expect()
        }
    }

    /// ⌘N in shop, the new workspace made.
    private static func newWorkspace(project: ProjectStore, window: NSWindow, s: ScenarioContext) async throws
        -> WorkspaceModel
    {
        let before = Set(project.workspaces.map { ObjectIdentifier($0) })
        var made: WorkspaceModel?
        try await s.step("Press ⌘N (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
        } expect: {
            let workspace = try s.found(
                project.workspaces.first { !before.contains(ObjectIdentifier($0)) },
                "the new workspace",
                got: "\(project.workspaces.map(\.name))"
            )
            try s.check(!project.isPreparing(workspace), "the workspace set up", got: "still preparing")
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(workspace.name) row laid out", got: "not yet")
            made = workspace
        }
        return try s.found(made, "the new workspace")
    }

    /// Leaves what Drakkar keeps by the folder of `workspace`, as its agent and the user leave it.
    ///
    /// The backlog task its agent took, a report's point taken there, its Claude Code session and a Review note.
    ///
    /// - Returns: The report.
    private static func keep(
        for workspace: WorkspaceModel,
        repo: URL,
        project: ProjectStore,
        review: ReviewStore,
        s: ScenarioContext
    ) async throws -> UUID {
        let report = try await s.prepare(
            "The agent of \(renamed) took a backlog task and a report's point; Claude Code wrote its session"
        ) {
            let backlog = try s.found(project.rootBacklog, "shop's backlog")
            await backlog.load()
            try backlog.add(title: task)
            try backlog.take(1, link: project.backlogLink(of: workspace))
            let inbox = s.app.store.inbox
            let folder = InboxFolder(folder: try s.found(inbox.supportFolder, "the data folder").url)
            let taken = InboxPlanPoint.Taken(
                project: project.project.name,
                workspace: workspace.name,
                workspacePath: workspace.path.path(percentEncoded: false),
                projectPath: repo.path(percentEncoded: false)
            )
            let item = InboxItem(
                id: UUID(),
                automationID: UUID(),
                automationName: "Morning logs",
                projectPath: repo.path(percentEncoded: false),
                createdAt: Date(),
                title: "One problem",
                kind: .report(plan: [InboxPlanPoint(title: point, taken: taken)], startedTasks: [])
            )
            try folder.write(item)
            await inbox.reload()
            try writeSession(in: workspace.path, home: s.root.home)
            return item.id
        }
        try await s.prepare("A Review note on README.md of \(renamed)") {
            review.review(workspace)
            _ = try s.found(
                review.notebook.addNote(path: "README.md", line: 1, onRemovedLine: false, code: "# shop", text: note),
                "the note"
            )
        }
        try await s.step("Look at \(renamed)") {
        } expect: {
            let backlog = try s.found(project.rootBacklog, "shop's backlog")
            let link = project.backlogLink(of: workspace)
            try s.check(
                backlog.task(1)?.link == link,
                "the task in \(renamed)",
                got: "\(String(describing: backlog.task(1)))"
            )
            let taken = s.app.store.inbox.item(report)?.planPoints.first?.taken
            try s.check(
                taken?.workspace == workspace.name,
                "the point in \(renamed)",
                got: "\(String(describing: taken))"
            )
            try ScenarioCheckFailure.requireEqual(
                review.notebook.notes(of: workspace).count,
                1,
                "the notes on \(renamed)"
            )
        }
        return report
    }

    /// Writes an ended Claude Code session of ``prompt`` that ran in `folder`, without a branch: the Sessions list
    /// names it by the folder's workspace.
    private static func writeSession(in folder: URL, home: URL) throws {
        let path = PathKey.plain(folder)
        let sessions = home.appending(
            path: "claude/projects/\(ProjectFolderName.encode(path))",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let id = UUID().uuidString.lowercased()
        let started = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-600))
        let ended = ISO8601DateFormatter().string(from: Date.now.addingTimeInterval(-540))
        let records: [[String: Any]] = [
            [
                "type": "user", "uuid": "u-\(id)", "parentUuid": NSNull(), "sessionId": id, "timestamp": started,
                "cwd": path, "entrypoint": "cli", "message": ["role": "user", "content": prompt],
            ],
            [
                "type": "assistant", "uuid": "a-\(id)", "parentUuid": "u-\(id)", "sessionId": id, "timestamp": ended,
                "cwd": path,
                "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": "Fixed."]]],
            ],
        ]
        var file = Data()
        for record in records {
            file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            file.append(Data("\n".utf8))
        }
        try file.write(to: sessions.appending(path: "\(id).jsonl"))
    }
}
#endif
