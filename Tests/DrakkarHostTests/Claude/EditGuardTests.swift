import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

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
        func reply(_ tool: String = "Edit", path: String, cwd: String? = nil) -> [UInt8]? {
            let key = tool == "NotebookEdit" ? "notebook_path" : "file_path"
            let input: [String: Any] = [
                "hook_event_name": "PreToolUse", "session_id": EditGuardTests.session, "tool_name": tool,
                "tool_input": [key: path, "content": "x"], "cwd": cwd ?? WorkspaceEnvironment.path(of: workspace),
            ]
            let body = (try? JSONSerialization.data(withJSONObject: input)) ?? Data()
            return EditGuardTests.reply(to: body, scope: scope, writable: [])
        }
    }

    static let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"

    /// The host's answer to the hook `body` of an agent whose scope is `scope`: Claude Code's refusal, `nil` when the
    /// edit may go ahead.
    static func reply(to body: Data, scope: AgentEditScope, writable: [URL]) -> [UInt8]? {
        guard let hook = try? ClaudeHookReader.parse(hook: [UInt8](body), agentID: "pane-1"), let edit = hook.edit,
            let reason = EditScopeCheck.refusal(ofEditing: edit.path, cwd: edit.cwd, scope: scope, writable: writable)
        else { return nil }
        return ClaudeHookReader.editRefusal(reason)
    }

    private static func write(_ target: String) -> Data {
        Data(
            #"{"hook_event_name":"PreToolUse","session_id":"\#(session)","tool_name":"Write","tool_input":{"file_path":"\#(target)"}}"#
                .utf8
        )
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
        let json = try #require(try JSONSerialization.jsonObject(with: Data(reply)) as? [String: Any])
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
        let open = EditGuard.writable(in: ClaudeFolders(root: URL(filePath: "/drakkar-edit-guard-home/.claude")))
        let scratch = Self.write(layout.temp.url.appending(path: "scratch/notes.md").path(percentEncoded: false))
        #expect(Self.reply(to: scratch, scope: layout.scope, writable: open) == nil)
        #expect(Self.reply(to: scratch, scope: layout.scope, writable: []) != nil)
        let main = Self.write(layout.path(layout.main, "a.swift"))
        #expect(Self.reply(to: main, scope: layout.scope, writable: open) != nil)
        #expect(Self.reply(to: Self.write("/tmp/drakkar-edit-guard/a.txt"), scope: layout.scope, writable: open) == nil)
        let bash = Data(
            #"{"hook_event_name":"PreToolUse","session_id":"\#(Self.session)","tool_name":"Bash","tool_input":{"command":"rm x"}}"#
                .utf8
        )
        #expect(Self.reply(to: bash, scope: layout.scope, writable: []) == nil)
        #expect(Self.reply(to: Self.write(""), scope: layout.scope, writable: []) == nil)
        #expect(Self.reply(to: Data("{".utf8), scope: layout.scope, writable: []) == nil)
    }

    @Test("Claude Code's plans, memory and todos stay writable; its settings and CLAUDE.md do not")
    func claudeHome() throws {
        let layout = try Layout()
        let claude = ClaudeFolders(root: URL(filePath: "/drakkar-edit-guard-home/.claude", directoryHint: .isDirectory))
        let writable = EditGuard.writable(in: claude)
        func reply(_ file: String) -> [UInt8]? {
            let path = claude.root.appending(path: file).path(percentEncoded: false)
            return Self.reply(to: Self.write(path), scope: layout.scope, writable: writable)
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
        #expect(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "Edit").reply == .editCheck)
        #expect(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "NotebookEdit").reply == .editCheck)
        #expect(ClaudeHookEvent(name: .preToolUse, sessionID: "s", toolName: "Bash").reply == .empty)
        #expect(ClaudeHookEvent(name: .postToolUse, sessionID: "s", toolName: "Write").reply == .empty)
    }
}
