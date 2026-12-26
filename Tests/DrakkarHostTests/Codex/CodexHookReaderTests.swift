import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("Codex hook reader")
struct CodexHookReaderTests {
    private let told = CodexTold()

    private static func parse(_ sample: String) throws -> ParsedHook {
        try CodexHookReader.parse(hook: [UInt8](sample.utf8), agentID: "pane-1")
    }

    private static func toolHook(_ name: String, by subagent: String? = nil) -> String {
        let agent = subagent.map { #","agent_id":"\#($0)""# } ?? ""
        return #"{"hook_event_name":"\#(name)","session_id":"\#(CodexHookSamples.session)"\#(agent)}"#
    }

    /// Reads `samples` in order, as one host does.
    private func read(_ samples: String...) throws {
        var reader = CodexHookReader(told: told)
        for sample in samples { _ = reader.event(from: try Self.parse(sample), at: Date()) }
    }

    @Test("A starting session takes context, an edit is checked, the rest are only watched")
    func replies() throws {
        #expect(try Self.parse(CodexHookSamples.sessionStartStartup).reply == .context)
        #expect(try Self.parse(CodexHookSamples.sessionStartResume).reply == .context)
        #expect(try Self.parse(CodexHookSamples.preToolUsePatch).reply == .editCheck)
        for sample in [
            CodexHookSamples.sessionEnd, CodexHookSamples.userPromptSubmit, CodexHookSamples.preToolUseBash,
            CodexHookSamples.preToolUseMCP, CodexHookSamples.postToolUseBash, CodexHookSamples.postToolUsePatch,
            CodexHookSamples.permissionRequestPatch, CodexHookSamples.stop, CodexHookSamples.interrupt,
            CodexHookSamples.subagentStart, CodexHookSamples.subagentStop, CodexHookSamples.modelRequestFailed,
        ] {
            let hook = try Self.parse(sample)
            #expect(hook.reply == .empty, "\(sample)")
            #expect(hook.edits.isEmpty, "\(sample)")
        }
    }

    @Test("A question left in the window as the turn ends waits for the user, until they write or stop it")
    func questionPastTurn() throws {
        var reader = CodexHookReader(told: told)
        func kind(_ name: String, _ fields: String = "") throws -> AgentEvent.Kind? {
            let sample = #"{"hook_event_name":"\#(name)","session_id":"\#(CodexHookSamples.session)"\#(fields)}"#
            return reader.event(from: try Self.parse(sample), at: Date())?.kind
        }
        let question =
            #","tool_name":"request_user_input_async","tool_input":{"questions":[{"title":"Tea?"},{"title":"Now?"}]}"#
        let ask = AgentAsk.Draft(verb: .answer, subject: .text("Tea?"), moreQuestions: 1)
        for next in ["UserPromptSubmit", "Interrupt"] {
            _ = try kind("PreToolUse", question)
            _ = try kind("PostToolUse", question)
            #expect(try kind("Stop") == .needsUser(activity: nil, ask: ask))
            #expect(told.question(ofSession: CodexHookSamples.session) == ask)
            _ = try kind(next)
            #expect(try kind("Stop") == .turnEnded(lastMessage: nil, work: nil))
        }
    }

    @Test("Every file of a patch is checked, a relative one from the hook's folder")
    func edits() throws {
        let hook = try Self.parse(
            """
            {"hook_event_name":"PreToolUse","session_id":"\(CodexHookSamples.session)","cwd":"/tmp/project",\
            "tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch\\n*** Add File: a.txt\\n+a\\n\
            *** Update File: /tmp/other/b.txt\\n*** Move to: ../c.txt\\n@@\\n+b\\n*** End Patch"}}
            """
        )
        #expect(
            hook.edits == ["a.txt", "/tmp/other/b.txt", "../c.txt"].map { EditedFile(path: $0, cwd: "/tmp/project/") }
        )
    }

    @Test("A hook without a real session id is refused")
    func badSession() {
        #expect(throws: CodexHookEventError.invalidField("session_id")) {
            try Self.parse(#"{"hook_event_name":"Stop","session_id":"$(id)"}"#)
        }
    }

    @Test("Refusals and context come in the shape Codex reads")
    func outputs() {
        #expect(
            String(bytes: CodexHookReader.editRefusal(#"Not "here""#), encoding: .utf8)
                == #"{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","#
                + #""permissionDecisionReason":"Not \"here\""}}"#
        )
        let moments: [(AgentContextMoment, String)] = [
            (.sessionStart, "SessionStart"), (.subagentStart, "SubagentStart"), (.prompt, "UserPromptSubmit"),
        ]
        for (moment, name) in moments {
            #expect(
                String(bytes: CodexHookReader.contextOutput("a/b", at: moment), encoding: .utf8)
                    == #"{"hookSpecificOutput":{"additionalContext":"a/b","hookEventName":"\#(name)"}}"#
            )
        }
        #expect(CodexHookReader.noticeOutput("Hi") == nil)
    }

    @Test("An event is told with the time the host got it")
    func receivedAt() throws {
        var reader = CodexHookReader()
        let now = Date(timeIntervalSince1970: 100)
        let event = try #require(reader.event(from: try Self.parse(CodexHookSamples.stop), at: now))
        #expect(event.receivedAt == now)
        #expect(event.kind == .turnEnded(lastMessage: "MANGO-41", work: nil))
    }

    @Test("A permission request is no event, but its question is kept until the agent goes on")
    func ask() throws {
        var reader = CodexHookReader(told: told)
        let event = reader.event(from: try Self.parse(CodexHookSamples.permissionRequestBash), at: Date())
        #expect(event == nil)
        let ask = AgentAsk.Draft(verb: .run, subject: .command("touch made.txt"))
        for next in ["PreToolUse", "PostToolUse", "Stop", "UserPromptSubmit", "Interrupt"] {
            try read(CodexHookSamples.permissionRequestBash)
            #expect(told.ask(ofThread: CodexHookSamples.session) == ask)
            try read(Self.toolHook(next))
            #expect(told.ask(ofThread: CodexHookSamples.session) == nil, "\(next)")
        }
    }

    @Test("A subagent's question is its own thread's")
    func subagentAsk() throws {
        try read(CodexHookSamples.permissionRequestBash, CodexHookSamples.subagentPermissionRequest)
        #expect(
            told.ask(ofThread: CodexHookSamples.subagent)
                == AgentAsk.Draft(verb: .run, subject: .command("cat a.txt"))
        )
        try read(Self.toolHook("PostToolUse", by: CodexHookSamples.subagent))
        #expect(told.ask(ofThread: CodexHookSamples.subagent) == nil)
        #expect(told.ask(ofThread: CodexHookSamples.session) != nil)
    }

    @Test("The reason of a failed model request is kept until one completes or the user writes again")
    func failure() throws {
        let session = CodexHookSamples.session
        for next in [CodexHookSamples.modelRequestCompleted, CodexHookSamples.userPromptSubmit] {
            try read(CodexHookSamples.modelRequestFailed)
            #expect(told.failure(ofSession: session) == "You’ve hit your usage limit.")
            try read(
                CodexHookSamples.stop,
                CodexHookSamples.subagentModelRequestCompleted,
                CodexHookSamples.subagentPrompt
            )
            #expect(told.failure(ofSession: session) != nil)
            try read(next)
            #expect(told.failure(ofSession: session) == nil)
        }
    }

    @Test("A subagent's thread leads to its session while it runs")
    func parent() throws {
        try read(CodexHookSamples.subagentStart)
        #expect(told.parent(ofThread: CodexHookSamples.subagent) == CodexHookSamples.session)
        #expect(told.parent(ofThread: CodexHookSamples.session) == nil)
        try read(CodexHookSamples.subagentStop)
        #expect(told.parent(ofThread: CodexHookSamples.subagent) == nil)
    }

    @Test("A session that ended or was forgotten leaves nothing")
    func forgets() throws {
        let session = CodexHookSamples.session
        func fill() throws {
            try read(
                CodexHookSamples.subagentStart,
                CodexHookSamples.subagentPermissionRequest,
                CodexHookSamples.modelRequestFailed
            )
            #expect(told.model(ofSession: session) == "gpt-6-luna")
        }
        func expectNothing() {
            #expect(told.ask(ofThread: CodexHookSamples.subagent) == nil)
            #expect(told.parent(ofThread: CodexHookSamples.subagent) == nil)
            #expect(told.failure(ofSession: session) == nil)
            #expect(told.model(ofSession: session) == nil)
        }
        try fill()
        try read(CodexHookSamples.sessionEnd)
        expectNothing()
        try fill()
        var reader = CodexHookReader(told: told)
        reader.forget(session: session)
        expectNothing()
    }
}
