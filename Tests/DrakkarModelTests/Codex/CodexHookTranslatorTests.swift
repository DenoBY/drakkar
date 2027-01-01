import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarModel

private let nextSession = "01a2afae-6b30-71c2-8a11-5d0c6f1e2b3a"
/// The command of the recorded calls of `Bash`.
private let command = "pwd && rg --files -g 'AGENTS.md' -g 'notes.txt' -g 'made.txt' -g '!node_modules' -g '!vendor'"

/// One translator for a whole test, as the hook server keeps one.
private final class Translator {
    private var translator = CodexHookTranslator()

    func translate(_ event: CodexHookEvent) -> AgentEvent? {
        translator.translate(event)
    }

    func forget(session: String) {
        translator.forget(session: session)
    }
}

@Suite("Codex hooks as agent events")
struct CodexHookTranslatorTests {
    private static func hook(_ sample: String, pane: String? = "pane-1") throws -> CodexHookEvent {
        try CodexHookEvent(json: Data(sample.utf8), agentID: pane)
    }

    private static func event(_ name: String, session: String = CodexHookSamples.session, _ fields: String = "") throws
        -> CodexHookEvent
    {
        let extra = fields.isEmpty ? "" : ",\(fields)"
        return try hook(#"{"hook_event_name":"\#(name)","session_id":"\#(session)","cwd":"/tmp/project"\#(extra)}"#)
    }

    private static func patch(_ name: String, files: [String]) throws -> CodexHookEvent {
        let headers = files.map { #"*** Update File: \#($0)\n@@\n+x\n"# }.joined()
        let text = #"*** Begin Patch\n\#(headers)*** End Patch"#
        return try event(name, #""tool_name":"apply_patch","tool_input":{"command":"\#(text)"}"#)
    }

    /// The kind of `event` as the first one a translator reads.
    private static func kind(_ event: CodexHookEvent) -> AgentEvent.Kind? {
        Translator().translate(event)?.kind
    }

    @Test(
        "Every recorded hook comes out as its agent event",
        arguments: [
            (CodexHookSamples.sessionStartStartup, .sessionStarted(reason: .startup, title: nil)),
            (CodexHookSamples.sessionStartResume, .sessionStarted(reason: .resume, title: nil)),
            (CodexHookSamples.sessionEnd, .sessionEnded(reason: .exit)),
            (
                CodexHookSamples.userPromptSubmit,
                .promptSubmitted(
                    by: .user,
                    title: nil,
                    line: "What is the project codeword? Answer with it, and also run the command: cat notes.txt"
                )
            ),
            (CodexHookSamples.preToolUseBash, .working(activity: command)),
            (CodexHookSamples.postToolUseBash, .working(activity: command)),
            (CodexHookSamples.preToolUsePatch, .working(activity: "Edit notes.txt")),
            (CodexHookSamples.postToolUsePatch, .working(activity: "Edit notes.txt")),
            (CodexHookSamples.preToolUseMCP, .working(activity: "drakkar › workspace_info")),
            (CodexHookSamples.postToolUseMCP, .working(activity: "drakkar › workspace_info")),
            (CodexHookSamples.stop, .turnEnded(lastMessage: "MANGO-41", work: nil)),
            (CodexHookSamples.stopActive, .turnEnded(lastMessage: "KIWI", work: nil)),
            (CodexHookSamples.subagentStart, .subagentStarted),
            (CodexHookSamples.subagentStop, .subagentEnded(work: nil, maybeInCopy: false)),
            (CodexHookSamples.permissionRequestBash, nil),
            (CodexHookSamples.permissionRequestPatch, nil),
            (CodexHookSamples.interrupt, nil),
            (CodexHookSamples.modelRequestCompleted, nil),
            (CodexHookSamples.modelRequestFailed, nil),
        ] as [(String, AgentEvent.Kind?)]
    )
    func kinds(sample: String, expected: AgentEvent.Kind?) throws {
        #expect(try Self.kind(Self.hook(sample)) == expected)
    }

    @Test("An event carries its pane, session, subagent, folder and time")
    func origin() throws {
        let translator = Translator()
        var hook = try Self.hook(CodexHookSamples.subagentPreToolUse)
        hook.receivedAt = Date(timeIntervalSince1970: 100)
        let event = try #require(translator.translate(hook))
        #expect(event.agent == .codex)
        #expect(event.paneID == "pane-1")
        #expect(event.sessionID == CodexHookSamples.session)
        #expect(event.subagentID == CodexHookSamples.subagent)
        #expect(event.cwd?.path(percentEncoded: false) == "/tmp/project/")
        #expect(event.receivedAt == Date(timeIntervalSince1970: 100))
    }

    @Test("A session's own reason to start is kept, an unknown one is a startup")
    func startReasons() throws {
        let reasons: [(String, SessionStartReason)] = [
            ("startup", .startup), ("resume", .resume), ("clear", .clear), ("compact", .compact), ("other", .startup),
        ]
        for (source, reason) in reasons {
            let event = try Self.event("SessionStart", #""source":"\#(source)""#)
            #expect(Self.kind(event) == .sessionStarted(reason: reason, title: nil), "\(source)")
        }
    }

    @Test("A new conversation in the same window goes on from the last one, though its hook says startup")
    func newConversation() throws {
        let translator = Translator()
        let next = try Self.event("SessionStart", session: nextSession, #""source":"startup""#)
        _ = try translator.translate(Self.hook(CodexHookSamples.sessionStartStartup))
        #expect(translator.translate(next)?.kind == .sessionStarted(reason: .clear, title: nil))
        // Late work of the conversation before does not bring it back to the window.
        _ = try translator.translate(Self.hook(CodexHookSamples.stop))
        #expect(translator.translate(next)?.kind == .sessionStarted(reason: .startup, title: nil))
    }

    @Test("A window known only by its later events tells a new conversation too")
    func newConversationAfterRestart() throws {
        let translator = Translator()
        _ = try translator.translate(Self.hook(CodexHookSamples.stop))
        let next = try Self.event("SessionStart", session: nextSession, #""source":"startup""#)
        #expect(translator.translate(next)?.kind == .sessionStarted(reason: .clear, title: nil))
    }

    @Test("A session after the window's last one ended, or in another pane, is a startup")
    func newWindow() throws {
        let translator = Translator()
        let start = #"{"hook_event_name":"SessionStart","session_id":"\#(nextSession)","source":"startup"}"#
        _ = try translator.translate(Self.hook(CodexHookSamples.sessionStartStartup))
        #expect(
            try translator.translate(Self.hook(start, pane: "pane-2"))?.kind
                == .sessionStarted(reason: .startup, title: nil)
        )
        _ = try translator.translate(Self.hook(CodexHookSamples.sessionEnd))
        #expect(try translator.translate(Self.hook(start))?.kind == .sessionStarted(reason: .startup, title: nil))
        translator.forget(session: nextSession)
        #expect(
            try translator.translate(Self.hook(CodexHookSamples.sessionStartStartup))?.kind
                == .sessionStarted(reason: .startup, title: nil)
        )
    }

    @Test("A patch of several files counts them, in what the agent does and in what it asks")
    func severalFiles() throws {
        let files = ["a.txt", "Sources/b.swift", "c.txt"]
        #expect(try Self.kind(Self.patch("PreToolUse", files: files)) == .working(activity: "Edit 3 files"))
        let ask = try Self.patch("PermissionRequest", files: files).ask
        #expect(ask == AgentAsk.Draft(verb: .edit, subject: .text("3 files")))
    }

    @Test("A permission request tells what it asks")
    func asks() throws {
        #expect(
            try Self.hook(CodexHookSamples.permissionRequestBash).ask
                == AgentAsk.Draft(verb: .run, subject: .command("touch made.txt"))
        )
        #expect(
            try Self.hook(CodexHookSamples.permissionRequestPatch).ask
                == AgentAsk.Draft(verb: .edit, subject: .path("/tmp/project/notes.txt"))
        )
        #expect(
            try Self.event("PermissionRequest", #""tool_name":"mcp__drakkar__workspace_info""#).ask
                == AgentAsk.Draft(verb: .use, subject: .text("drakkar › workspace_info"))
        )
        #expect(try Self.hook(CodexHookSamples.stop).ask == nil)
    }

    @Test("A worktree add is told before and after it runs")
    func worktreeAdd() throws {
        let translator = Translator()
        let fields = #""tool_name":"Bash","tool_input":{"command":"git worktree add ../copy"}"#
        #expect(try translator.translate(Self.event("PreToolUse", fields))?.worktreeAdd == .started)
        #expect(try translator.translate(Self.event("PostToolUse", fields))?.worktreeAdd == .ended)
        #expect(try translator.translate(Self.hook(CodexHookSamples.preToolUseBash))?.worktreeAdd == nil)
    }

    @Test func foldersOfPatchesAndCommandsAreTold() throws {
        let translator = Translator()
        let patch =
            #"*** Begin Patch\n*** Update File: /p/app-5/a.swift\n*** Add File: /p/app-5/b/c.swift\n*** End Patch"#
        let patched = #""tool_name":"apply_patch","tool_input":{"command":"\#(patch)"}"#
        #expect(
            try translator.translate(Self.event("PostToolUse", patched))?.workFolders == ["/p/app-5", "/p/app-5/b"]
        )
        let command = #""tool_name":"Bash","tool_input":{"command":"git -C /p/app-5 commit -am x"}"#
        #expect(try translator.translate(Self.event("PreToolUse", command))?.workFolders == ["/p/app-5"])
        #expect(try translator.translate(Self.event("PostToolUse", command))?.workFolders == nil)
    }

    @Test(
        "An unknown event tells nothing, and fields of another shape cost only themselves",
        arguments: [
            #""tool_input":"text","tool_response":[1]"#, #""tool_input":{"command":["ls"]},"tool_response":null"#,
            #""tool_input":7,"tool_response":{"a":{}}"#,
        ]
    )
    func oddShapes(fields: String) throws {
        #expect(try Self.kind(Self.event("PreCompact", fields)) == nil)
        #expect(
            try Self.kind(Self.event("PreToolUse", #""tool_name":"Bash","# + fields)) == .working(activity: "Bash")
        )
    }

    @Test("A hook without a real session id is refused")
    func badSession() {
        #expect(throws: CodexHookEventError.invalidField("session_id")) {
            try Self.event("Stop", session: "--last")
        }
        #expect(throws: CodexHookEventError.missingField("session_id")) {
            try Self.hook(#"{"hook_event_name":"Stop"}"#)
        }
        #expect(throws: CodexHookEventError.missingField("hook_event_name")) {
            try Self.hook(#"{"session_id":"\#(nextSession)"}"#)
        }
        #expect(throws: CodexHookEventError.invalidJSON) { try Self.hook("not json") }
    }
}
