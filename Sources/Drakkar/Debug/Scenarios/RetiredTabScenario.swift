import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// The user deletes a workspace whose claude has answered: the row and the folder go, the claude's tab
/// stays with its last screen and a "deleted" strip; Resume carries the conversation on in main, in the
/// same tab and pane, its transcript left where it was.
enum RetiredTabScenario {
    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Project/ProjectStore+RetiredTabs.swift",
            "Sources/Drakkar/Debug/Scenarios/MergeToolScenario.swift",
            "Sources/Drakkar/Debug/Scenarios/AgentCopiesScenario.swift",
        ).adding(Scenarios.tabs, Scenarios.newWorkspace, Scenarios.deleteWorkspace),
        summary:
            "Delete a workspace from its row: claude's tab stays with its last screen and the deleted strip; "
            + "Resume goes on with the same session in main, in the same tab"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeGitRepository("shop")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        let (workspace, pane) = try await MergeToolScenario.claudeInNewWorkspace(
            window: window,
            project: project,
            s: s
        )
        let name = workspace.name
        let claude = ClaudeHome(root: s.root.home.appending(path: "claude", directoryHint: .isDirectory))
        let session = try s.found(pane.sessionID, "the session of the workspace's claude")

        try await s.prepare("claude answered: its turn is over and its transcript is on disk") {
            s.app.store.handle(HookEvent(name: .sessionStart, sessionID: session, agentID: pane.agentID))
            try writeTranscript(session, cwd: workspace.path, in: claude)
        }

        try await s.step("Right-click \(name)") {
            try s.user.rightClick(try s.ui.sidebarButton(name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Delete workspace…", in: window)
        }

        try await s.step("Click Delete workspace…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Delete workspace…", in: window))
        } expect: {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            _ = try s.ui.label("last screen stays", in: window, inside: dialog)
        }

        var kept: TabModel?
        try await s.step("Click Delete workspace", within: .seconds(30)) {
            let dialog = try s.ui.requireDialog("Delete workspace", in: window)
            try s.user.press(try s.ui.button("Delete workspace", in: window, inside: dialog))
        } expect: {
            try s.check(!s.disk.exists(workspace.path), "the workspace folder gone", got: "still there")
            try s.check(
                !project.workspaces.contains { $0 === workspace },
                "the workspace row gone",
                got: "still listed"
            )
            let tab = try s.found(project.tabs.first { $0.agentPane === pane }, "claude's tab kept")
            try s.check(tab.retirement != nil, "the tab retired", got: "live")
            try s.check(pane.exit != nil, "its claude ended", got: "still running")
            _ = try s.ui.label("\(name) deleted", in: window)
            _ = try s.ui.label("Its last answer is above.", in: window)
            _ = try s.ui.label("↵ resume", in: window)
            _ = try s.ui.button("Close tab", in: window)
            _ = try s.ui.button("Resume", in: window)
            try ScenarioCheckFailure.requireEqual(pane.statusWord, "deleted", "the word in the pane's header")
            kept = tab
        }
        await s.shot("retired", of: window)
        let tab = try s.found(kept, "the retired tab")
        let generation = pane.generation

        try await s.step("Click Resume", within: .seconds(30)) {
            try s.user.press(try s.ui.button("Resume", in: window))
        } expect: {
            try s.check(pane.retirement == nil, "the pane resumed", got: "still retired")
            try s.check(project.tabs.contains { $0 === tab }, "the same tab", got: "closed")
            try s.check(tab.agentPane === pane, "the same pane", got: "another one")
            try s.check(project.mainTabs.contains { $0 === tab }, "the tab in main", got: "elsewhere")
            try s.check(pane.generation > generation, "claude started again", got: "not started")
            try s.check(
                pane.command.map { same($0.directory, repo) } == true,
                "claude started in main",
                got: pane.command?.directory.path(percentEncoded: false) ?? "nothing"
            )
            try s.check(pane.command?.command?.contains("--resume \(session)") == true, "claude --resume", got: "")
            try s.check(
                claude.projectFolders(for: workspace.path).contains {
                    s.disk.exists($0.appending(path: "\(session).jsonl"))
                },
                "the transcript where it was: --resume finds it from any folder",
                got: "moved"
            )
            // The Delete notice keeps its own "\(name) deleted"; the strip's words go.
            try s.check(s.ui.labels("Its last answer is above.", in: window).isEmpty, "the strip gone", got: "shown")
        }
        await s.shot("resumed", of: window)
    }

    private static func same(_ one: URL, _ other: URL) -> Bool {
        one.standardizedFileURL.resolvingSymlinksInPath().path
            == other.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Writes the transcript of `session` as Claude Code does, a prompt and its answer, where sessions
    /// that ran in `cwd` go.
    private static func writeTranscript(_ session: String, cwd: URL, in claude: ClaudeHome) throws {
        var path = cwd.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let folder = claude.projects.appending(path: ProjectFolderName.encode(path), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let started = Date.now.addingTimeInterval(-120)
        let user: [String: Any] = [
            "type": "user", "uuid": "u-1", "parentUuid": NSNull(), "sessionId": session,
            "timestamp": stamp(started), "cwd": path, "entrypoint": "cli",
            "message": ["role": "user", "content": "update the README"],
        ]
        let assistant: [String: Any] = [
            "type": "assistant", "uuid": "a-1", "parentUuid": "u-1", "sessionId": session,
            "timestamp": stamp(started.addingTimeInterval(60)), "cwd": path,
            "message": ["role": "assistant", "type": "message", "content": [["type": "text", "text": "Done."]]],
        ]
        var file = Data()
        for record in [user, assistant] {
            file.append(try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]))
            file.append(Data("\n".utf8))
        }
        try file.write(to: folder.appending(path: "\(session).jsonl"))
    }

    private static func stamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }
}
