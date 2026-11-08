import DrakkarModel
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

        init() throws {
            temp = try TempFolder()
            main = try temp.folder("repo")
            workspace = try temp.folder("worktrees/ws-3")
            scope = AgentEditScope(name: "login-form", folders: [workspace], readOnly: [main])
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

    @Test("Each file-editing tool's file is read from its own input key")
    func tools() throws {
        let layout = try Layout()
        for tool in ["Edit", "Write", "MultiEdit", "NotebookEdit"] {
            #expect(layout.reply(tool, path: layout.path(layout.workspace, "a.swift")) == nil)
            #expect(layout.reply(tool, path: layout.path(layout.main, "a.swift")) != nil)
        }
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
        #expect(reason == layout.scope.refusal(of: target))
    }

    @Test("A relative path is taken from the hook's cwd")
    func relative() throws {
        let layout = try Layout()
        let cwd = WorkspaceEnvironment.path(of: layout.workspace.appending(path: "Sources"))
        #expect(layout.reply(path: "a.swift", cwd: cwd) == nil)
        #expect(layout.reply(path: "../../../repo/a.swift", cwd: cwd) != nil)
    }

    @Test("The temporary folders stay open but for the read-only ones in them; other tools and broken input pass")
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
        #expect(EditGuard.output(for: write(""), scope: layout.scope, writable: []) == nil)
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

    @Test("Only a PreToolUse of a file-editing tool is checked")
    func checks() {
        #expect(EditGuard.checks(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "Edit")))
        #expect(EditGuard.checks(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "NotebookEdit")))
        #expect(!EditGuard.checks(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "Bash")))
        #expect(!EditGuard.checks(ClaudeHookEvent(name: .postToolUse, sessionID: "s", toolName: "Write")))
    }
}
