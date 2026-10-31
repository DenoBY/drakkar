import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Edit guard")
struct EditGuardTests {
    /// A main checkout and workspace `ws-3` side by side, in a temporary folder that is not writable
    /// by itself here.
    private struct Layout {
        let temp: TempFolder
        let main: URL
        let workspace: URL
        let scope: AgentEditScope

        init(extra: [URL] = []) throws {
            temp = try TempFolder()
            main = try temp.folder("repo")
            workspace = try temp.folder("worktrees/ws-3")
            scope = AgentEditScope(name: "login-form", folders: [workspace], extraFolders: extra, readOnly: [main])
        }

        func path(_ url: URL, _ file: String) -> String {
            url.appending(path: file).path(percentEncoded: false)
        }

        /// The guard's reply to `tool` on `path`, with no folder writable but the scope's.
        func reply(_ tool: String = "Edit", path: String, cwd: String? = nil) -> Data? {
            let key = tool == "NotebookEdit" ? "notebook_path" : "file_path"
            var input: [String: Any] = [
                "hook_event_name": "PreToolUse", "session_id": "s-1", "tool_name": tool,
                "tool_input": [key: path, "content": "x"],
            ]
            input["cwd"] = cwd ?? WorkspaceEnvironment.path(of: workspace)
            let body = (try? JSONSerialization.data(withJSONObject: input)) ?? Data()
            return EditGuard.output(for: body, scope: scope, writable: [])
        }
    }

    @Test("A file inside the workspace may be edited, a new one too")
    func inside() throws {
        let layout = try Layout()
        try layout.temp.write("a", to: "worktrees/ws-3/Sources/a.swift")
        #expect(layout.reply(path: layout.path(layout.workspace, "Sources/a.swift")) == nil)
        #expect(layout.reply("Write", path: layout.path(layout.workspace, "New/b.swift")) == nil)
        #expect(layout.reply("NotebookEdit", path: layout.path(layout.workspace, "n.ipynb")) == nil)
    }

    @Test("A file in the main checkout is refused with the documented deny output")
    func outside() throws {
        let layout = try Layout()
        let target = layout.path(layout.main, "Sources/a.swift")
        let reply = try #require(layout.reply("Write", path: target))
        let json = try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        let output = try #require(json["hookSpecificOutput"] as? [String: String])
        #expect(output["hookEventName"] == "PreToolUse")
        #expect(output["permissionDecision"] == "deny")
        let reason = try #require(output["permissionDecisionReason"])
        #expect(reason.contains(target))
        #expect(reason.contains("workspace login-form"))
        #expect(reason.contains("read-only"))
        #expect(layout.reply("NotebookEdit", path: layout.path(layout.main, "n.ipynb")) != nil)
    }

    @Test("A sibling folder whose name starts like the workspace's is outside it")
    func siblingPrefix() throws {
        let layout = try Layout()
        _ = try layout.temp.folder("worktrees/ws-30")
        #expect(layout.reply(path: layout.path(layout.workspace, "../ws-30/a.swift")) != nil)
        #expect(layout.reply(path: layout.temp.url.appending(path: "worktrees/ws-30/a.swift").path) != nil)
    }

    @Test("A link inside the workspace that points at the main checkout does not open it")
    func symlink() throws {
        let layout = try Layout()
        try layout.temp.write("a", to: "repo/a.swift")
        try FileManager.default.createSymbolicLink(
            at: layout.workspace.appending(path: "shared"),
            withDestinationURL: layout.main
        )
        #expect(layout.reply(path: layout.path(layout.workspace, "shared/a.swift")) != nil)
        #expect(layout.reply("Write", path: layout.path(layout.workspace, "shared/new.swift")) != nil)
        #expect(layout.reply(path: layout.path(layout.workspace, "shared/../a.swift")) != nil)
    }

    @Test("A link to the workspace from outside reaches files inside it")
    func linkToWorkspace() throws {
        let layout = try Layout()
        let alias = layout.temp.url.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: layout.workspace)
        #expect(layout.reply("Write", path: layout.path(alias, "a.swift")) == nil)
    }

    @Test("A relative path is taken from the hook's cwd; `..` cannot climb out")
    func relative() throws {
        let layout = try Layout()
        let cwd = WorkspaceEnvironment.path(of: layout.workspace.appending(path: "Sources"))
        #expect(layout.reply(path: "a.swift", cwd: cwd) == nil)
        #expect(layout.reply(path: "../Tests/a.swift", cwd: cwd) == nil)
        #expect(layout.reply(path: "../../../repo/a.swift", cwd: cwd) != nil)
        #expect(layout.reply(path: "missing/../../../../repo/a.swift", cwd: cwd) != nil)
    }

    @Test("Extra folders such as the subagents' copies are writable too")
    func extraFolders() throws {
        let temp = try TempFolder()
        let copies = try temp.folder("agents/ws-3")
        let layout = try Layout(extra: [copies])
        #expect(layout.reply(path: copies.appending(path: "agent-1/a.swift").path) == nil)
        #expect(layout.reply(path: temp.url.appending(path: "agents/main/agent-2/a.swift").path) != nil)
    }

    @Test("The always-writable folders stay open but for the read-only ones in them; other tools and broken input pass")
    func writableAndOthers() throws {
        let layout = try Layout()
        func write(_ target: String) -> Data {
            Data(#"{"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"\#(target)"}}"#.utf8)
        }
        let scratch = write(layout.temp.url.appending(path: "scratch/notes.md").path(percentEncoded: false))
        #expect(EditGuard.output(for: scratch, scope: layout.scope) == nil)
        #expect(EditGuard.output(for: scratch, scope: layout.scope, writable: []) != nil)
        let main = write(layout.path(layout.main, "a.swift"))
        #expect(EditGuard.output(for: main, scope: layout.scope) != nil)
        #expect(EditGuard.output(for: write("/tmp/drakkar-edit-guard/a.txt"), scope: layout.scope) == nil)
        let bash = Data(#"{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"rm x"}}"#.utf8)
        #expect(EditGuard.output(for: bash, scope: layout.scope, writable: []) == nil)
        #expect(EditGuard.output(for: Data("{".utf8), scope: layout.scope, writable: []) == nil)
    }

    @Test("Claude Code's plans, memory and todos stay writable; its settings and CLAUDE.md do not")
    func claudeHome() throws {
        let layout = try Layout()
        let home = ClaudeHome(root: URL(filePath: "/drakkar-edit-guard-home/.claude", directoryHint: .isDirectory))
        let writable = EditGuard.writable(in: home)
        func reply(_ file: String) -> Data? {
            let path = home.root.appending(path: file).path(percentEncoded: false)
            let body = Data(
                #"{"hook_event_name":"PreToolUse","tool_name":"Write","tool_input":{"file_path":"\#(path)"}}"#.utf8
            )
            return EditGuard.output(for: body, scope: layout.scope, writable: writable)
        }
        #expect(reply("plans/quiet-river.md") == nil)
        #expect(reply("projects/-repo/memory/MEMORY.md") == nil)
        #expect(reply("todos/s-1.json") == nil)
        #expect(reply("settings.json") != nil)
        #expect(reply("CLAUDE.md") != nil)
        #expect(reply("plans/../settings.json") != nil)
    }

    @Test("Lexical normalization drops `.`, `..` and empty components")
    func lexical() {
        #expect(EditGuard.lexical("/a/./b//c/../d") == "/a/b/d")
        #expect(EditGuard.lexical("/../a") == "/a")
        #expect(EditGuard.lexical("/") == "/")
    }

    @Test("Only a PreToolUse of a file-editing tool is checked")
    func checks() {
        #expect(EditGuard.checks(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "Edit")))
        #expect(EditGuard.checks(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "NotebookEdit")))
        #expect(!EditGuard.checks(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "Bash")))
        #expect(!EditGuard.checks(ClaudeHookEvent(name: .postToolUse, sessionID: "s", toolName: "Write")))
    }

    @Test(
        "In a workspace of several repositories its projects are open; a project left out, the root's files and another workspace are not"
    )
    func workspaceOfSeveral() throws {
        let temp = try TempFolder()
        let root = try temp.folder("ivroshe")
        try temp.write("a", to: "ivroshe/compose.yml")
        let docs = try temp.folder("ivroshe/docs")
        let apiMain = try temp.folder("ivroshe/api")
        let folder = try temp.folder("location/ivroshe-1/ws-1")
        let api = try temp.folder("location/ivroshe-1/ws-1/api")
        let other = try temp.folder("location/ivroshe-1/ws-2")
        try FileManager.default.createSymbolicLink(
            at: folder.appending(path: "compose.yml"),
            withDestinationURL: root.appending(path: "compose.yml")
        )
        let scope = AgentEditScope(
            name: "ws-1",
            folders: [folder, api],
            readOnly: [root, docs, other],
            projectsLeftOut: [docs],
            sharedRoot: SharedRoot(root: root, projects: [apiMain, docs])
        )
        func reply(_ path: URL) -> String? {
            let input: [String: Any] = [
                "hook_event_name": "PreToolUse", "session_id": "s-1", "tool_name": "Edit",
                "cwd": WorkspaceEnvironment.path(of: folder),
                "tool_input": ["file_path": path.path(percentEncoded: false), "content": "x"],
            ]
            let body = (try? JSONSerialization.data(withJSONObject: input)) ?? Data()
            guard let output = EditGuard.output(for: body, scope: scope, writable: []),
                let json = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
                let hook = json["hookSpecificOutput"] as? [String: String]
            else { return nil }
            return hook["permissionDecisionReason"]
        }
        #expect(reply(api.appending(path: "src/a.ts")) == nil)
        #expect(reply(folder.appending(path: "notes.md")) == nil)
        let leftOut = try #require(reply(docs.appending(path: "README.md")))
        #expect(leftOut.contains("is in project docs, which workspace ws-1 does not have"))
        #expect(leftOut.contains("add_workspace_project"))
        let throughLink = try #require(reply(folder.appending(path: "compose.yml")))
        #expect(throughLink.contains("is a file of the folder ivroshe itself"))
        #expect(throughLink.contains("changed in the main folder, \(WorkspaceEnvironment.path(of: root))"))
        #expect(!throughLink.contains("add_workspace_project"))
        let inPlace = try #require(reply(root.appending(path: "compose.yml")))
        #expect(inPlace.contains("is a file of the folder ivroshe itself"))
        // A project's own main checkout is not a file of the folder.
        let project = try #require(reply(apiMain.appending(path: "src/a.ts")))
        #expect(project.contains("outside workspace ws-1"))
        #expect(reply(other.appending(path: "api/a.ts")) != nil)
    }
}
