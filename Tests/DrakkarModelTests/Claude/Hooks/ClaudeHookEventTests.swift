import Foundation
import Testing

@testable import DrakkarModel

private let testSession = "3a651bcb-7015-4a40-884c-756d61ef59d2"

private func event(_ name: String, _ fields: String = "") throws -> ClaudeHookEvent {
    let extra = fields.isEmpty ? "" : ",\(fields)"
    let json =
        #"{"session_id":"\#(testSession)","transcript_path":"/t.jsonl","cwd":"/p","hook_event_name":"\#(name)"\#(extra)}"#
    return try ClaudeHookEvent(json: Data(json.utf8))
}

@Suite("Hook events")
struct HookEventTests {
    @Test("Decodes the common fields and the tool of a PreToolUse")
    func preToolUse() throws {
        let json = #"""
            {"session_id":"5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10","prompt_id":"550e8400","transcript_path":"/Users/dev/.claude/projects/-p/5f0c2a8e.jsonl",
             "cwd":"/Users/dev/Projects/sundial","scratchpad_dir":"/tmp/claude/scratchpad","permission_mode":"default",
             "effort":{"level":"high"},"hook_event_name":"PreToolUse","tool_name":"Bash",
             "tool_input":{"command":"npm test","timeout":120000},"tool_use_id":"toolu_01"}
            """#
        let event = try ClaudeHookEvent(json: Data(json.utf8), agentID: "pane-7")
        #expect(event.name == .preToolUse)
        #expect(event.sessionID == "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10")
        #expect(event.agentID == "pane-7")
        #expect(event.subagentID == nil)
        #expect(event.cwd?.path == "/Users/dev/Projects/sundial")
        #expect(event.transcript?.lastPathComponent == "5f0c2a8e.jsonl")
        #expect(event.toolName == "Bash")
        #expect(event.agentStatus == .working)
    }

    @Test("Decodes the fields of notifications, failures, session starts and elicitations")
    func eventFields() throws {
        let notification = try event(
            "Notification",
            #""message":"Claude needs your permission","notification_type":"permission_prompt""#
        )
        #expect(notification.notificationType == "permission_prompt")
        #expect(notification.message == "Claude needs your permission")

        let failure = try event("StopFailure", #""error":"rate_limit","error_details":"429 Too Many Requests""#)
        #expect(failure.error == "rate_limit")
        #expect(failure.errorDetails == "429 Too Many Requests")

        let start = try event("SessionStart", #""source":"resume","session_title":"Login, take two","model":"x""#)
        #expect(start.source == "resume")
        #expect(start.sessionTitle == "Login, take two")

        let elicitation = try event("Elicitation", #""mcp_server_name":"jira","message":"Project key?","mode":"form""#)
        #expect(elicitation.mcpServerName == "jira")

        let end = try event("SessionEnd", #""reason":"prompt_input_exit""#)
        #expect(end.reason == "prompt_input_exit")

        let subagent = try event("PreToolUse", #""agent_id":"def456","agent_type":"Explore","tool_name":"Read""#)
        #expect(subagent.subagentID == "def456")
    }

    @Test("Stop and StopFailure carry the agent's last message of the turn (claude 2.1.310)")
    func lastAssistantMessage() throws {
        let stop = try event(
            "Stop",
            #""stop_hook_active":false,"last_assistant_message":"Cart added.\n\nAll 12 tests pass.","background_tasks":[]"#
        )
        #expect(stop.lastAssistantMessage == "Cart added.\n\nAll 12 tests pass.")
        let failure = try event("StopFailure", #""error":"rate_limit","last_assistant_message":"Half done.""#)
        #expect(failure.lastAssistantMessage == "Half done.")
        #expect(try event("Stop", #""stop_hook_active":false"#).lastAssistantMessage == nil)
        #expect(try event("Stop", #""last_assistant_message":{"text":"x"}"#).lastAssistantMessage == nil)
    }

    @Test(
        "Maps events to the agent status",
        arguments: [
            ("UserPromptSubmit", "", AgentStatus?.some(.working)),
            ("PreToolUse", #""tool_name":"Bash""#, .working),
            ("PreToolUse", #""tool_name":"AskUserQuestion""#, .needsYou),
            ("PostToolUse", #""tool_name":"AskUserQuestion""#, .working),
            ("PostToolUseFailure", #""tool_name":"Bash""#, .working),
            ("PermissionRequest", #""tool_name":"Bash""#, .needsYou),
            ("Elicitation", #""mcp_server_name":"jira""#, .needsYou),
            ("ElicitationResult", #""mcp_server_name":"jira""#, .working),
            ("Stop", #""stop_hook_active":false"#, .done),
            ("StopFailure", #""error":"overloaded""#, .error),
            ("Notification", #""notification_type":"idle_prompt""#, nil),
            ("Notification", #""notification_type":"permission_prompt""#, nil),
            ("SessionStart", #""source":"startup""#, nil),
            ("SubagentStop", "", nil),
            ("CwdChanged", "", nil),
        ]
    )
    func statusMapping(name: String, fields: String, expected: AgentStatus?) throws {
        #expect(try event(name, fields).agentStatus == expected)
    }

    @Test("PostToolUse of Agent carries the subagent's copy and id from tool_response (claude 2.1.301)")
    func agentToolResponse() throws {
        let decoded = try event(
            "PostToolUse",
            #""tool_name":"Agent","tool_input":{"isolation":"worktree"},"tool_response":{"status":"completed","#
                + #""agentId":"a69a147c9ee25803e","content":[{"type":"text","text":"done"}],"totalTokens":20245,"#
                + #""worktreePath":"\/Users\/me\/.drakkar\/worktrees\/r-1\/agents\/main\/agent-a69a147c9ee25803e"}"#
        )
        #expect(decoded.toolName == "Agent")
        #expect(decoded.toolAgentID == "a69a147c9ee25803e")
        #expect(decoded.toolStatus == "completed")
        #expect(
            decoded.toolWorktreePath?.path == "/Users/me/.drakkar/worktrees/r-1/agents/main/agent-a69a147c9ee25803e"
        )
        #expect(decoded.agentStatus == .working)
        // A tool_response that is not an object, as for most tools, only leaves the fields empty.
        let bash = try event("PostToolUse", #""tool_name":"Bash","tool_response":"ok""#)
        #expect(bash.toolWorktreePath == nil)
        #expect(bash.toolAgentID == nil)
    }

    @Test("PostToolUse of a background Bash or of Monitor names the task it started (claude 2.1.310)")
    func startedTask() throws {
        let shell = try event(
            "PostToolUse",
            #""agent_id":"a1","tool_name":"Bash","tool_input":{"command":"make","run_in_background":true},"#
                + #""tool_response":{"stdout":"","interrupted":false,"backgroundTaskId":"b1"}"#
        )
        #expect(shell.startedTaskID == "b1")
        #expect(shell.monitorTaskID == nil)
        let monitor = try event(
            "PostToolUse",
            #""tool_name":"Monitor","tool_input":{"command":"tail -f app.log"},"#
                + #""tool_response":{"taskId":"m1","timeoutMs":0,"persistent":true}"#
        )
        #expect(monitor.startedTaskID == "m1")
        #expect(monitor.monitorTaskID == "m1")
        // Another tool's `taskId` is not a task it started in the background.
        let other = try event("PostToolUse", #""tool_name":"TaskCreate","tool_response":{"taskId":"7"}"#)
        #expect(other.startedTaskID == nil)
        #expect(try event("PostToolUse", #""tool_name":"Bash","tool_response":{"stdout":"ok"}"#).startedTaskID == nil)
    }

    @Test("A Monitor's time limit past what Claude Code allows is read as its cap")
    func monitorTimeLimitCapped() throws {
        let monitor = try event(
            "PostToolUse",
            #""tool_name":"Monitor","tool_input":{"command":"tail -f app.log"},"#
                + #""tool_response":{"taskId":"m1","timeoutMs":1e300}"#
        )
        #expect(monitor.startedTaskTimeLimit == .seconds(1800))
    }

    @Test("SubagentStart and SubagentStop carry the subagent's id and say nothing about the status")
    func subagentEvents() throws {
        let start = try event("SubagentStart", #""agent_id":"a69a147c9ee25803e","agent_type":"general-purpose""#)
        #expect(start.name == .subagentStart)
        #expect(start.subagentID == "a69a147c9ee25803e")
        #expect(start.agentStatus == nil)
        let stop = try event("SubagentStop", #""agent_id":"a69a147c9ee25803e","stop_hook_active":false"#)
        #expect(stop.name == .subagentStop)
        #expect(stop.subagentID == "a69a147c9ee25803e")
        #expect(stop.agentStatus == nil)
    }

    @Test("Unknown events keep their name")
    func unknownEvent() throws {
        #expect(try event("TeammateIdle").name == .other("TeammateIdle"))
    }

    @Test("A field of an unexpected type is dropped, not the event")
    func lenientFields() throws {
        let decoded = try event("PreToolUse", #""tool_name":42,"source":null,"error":{"code":1}"#)
        #expect(decoded.toolName == nil)
        #expect(decoded.source == nil)
        #expect(decoded.error == nil)
        #expect(decoded.cwd?.path == "/p")
        #expect(decoded.agentStatus == .working)
    }

    @Test("Input that is not JSON or lacks the event name or session id is rejected")
    func invalidInput() {
        #expect(throws: ClaudeHookEventError.invalidJSON) { try ClaudeHookEvent(json: Data("not json".utf8)) }
        #expect(throws: ClaudeHookEventError.invalidJSON) { try ClaudeHookEvent(json: Data("[1]".utf8)) }
        #expect(throws: ClaudeHookEventError.missingField("hook_event_name")) {
            try ClaudeHookEvent(json: Data(#"{"session_id":"abc"}"#.utf8))
        }
        #expect(throws: ClaudeHookEventError.missingField("session_id")) {
            try ClaudeHookEvent(json: Data(#"{"hook_event_name":"Stop","session_id":""}"#.utf8))
        }
    }

    @Test("A session id that is not a UUID is rejected: it would reach `claude --resume` as an argument")
    func sessionIDMustBeUUID() throws {
        for id in ["--flag", "--settings=/tmp/x.json", "abc", "../5f0c2a8e", "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10 "] {
            let json = #"{"hook_event_name":"SessionStart","source":"startup","session_id":"\#(id)"}"#
            #expect(throws: ClaudeHookEventError.invalidField("session_id")) {
                try ClaudeHookEvent(json: Data(json.utf8))
            }
        }
        let json = #"{"hook_event_name":"Stop","session_id":"5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"}"#
        #expect(try ClaudeHookEvent(json: Data(json.utf8)).sessionID == "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10")
    }
}
