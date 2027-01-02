import Foundation
import Testing

@testable import DrakkarModel

private let firstSession = "6d1e2f3a-4b5c-4d6e-8f70-81a2b3c4d5e6"
private let secondSession = "7e2f3a4b-5c6d-4e7f-9a81-92b3c4d5e6f7"

/// One translator for a whole test, as the hook server keeps one.
private final class Translator {
    private var translator = ClaudeHookTranslator()

    func translate(_ event: ClaudeHookEvent) -> AgentEvent? {
        translator.translate(event)
    }

    func forget(session: String) {
        translator.forget(session: session)
    }
}

@Suite("Claude hooks as agent events")
struct ClaudeHookTranslatorTests {
    private static func hook(_ name: String, session: String = firstSession, _ fields: String = "") throws
        -> ClaudeHookEvent
    {
        let extra = fields.isEmpty ? "" : ",\(fields)"
        let json = #"{"hook_event_name":"\#(name)","session_id":"\#(session)","cwd":"/tmp/repo"\#(extra)}"#
        return try ClaudeHookEvent(json: Data(json.utf8), agentID: "pane-1")
    }

    /// The `PostToolUse` of a `Bash` call run in the background as task `id`, by subagent `agent` or the agent.
    private static func backgroundShell(_ id: String, by agent: String? = nil, session: String = firstSession) throws
        -> ClaudeHookEvent
    {
        let owner = agent.map { #""agent_id":"\#($0)","# } ?? ""
        return try hook(
            "PostToolUse",
            session: session,
            owner + #""tool_name":"Bash","tool_response":{"backgroundTaskId":"\#(id)"}"#
        )
    }

    private static func shell(_ id: String) -> String {
        #"{"id":"\#(id)","type":"shell","status":"running","command":"make"}"#
    }

    private static func stop(_ tasks: [String], session: String = firstSession) throws -> ClaudeHookEvent {
        try hook("Stop", session: session, #""background_tasks":[\#(tasks.joined(separator: ","))]"#)
    }

    @Test(
        "What a tool does names its file, its command or what it looks for",
        arguments: [
            ("Edit", #""file_path":"/shop/src/CouponField.vue","old_string":"a""#, "Edit CouponField.vue"),
            ("MultiEdit", #""file_path":"/shop/a b.txt""#, "Edit a b.txt"),
            ("NotebookEdit", #""notebook_path":"/shop/run.ipynb""#, "Edit run.ipynb"),
            ("Write", #""file_path":"notes.txt""#, "Write notes.txt"),
            ("Read", #""file_path":"/shop/README.md""#, "Read README.md"),
            ("Bash", #""command":"swift test""#, "swift test"),
            ("Bash", #""command":"cd /tmp/repo && export A=b && \n npm  test\nnpm run lint""#, "npm test"),
            ("Bash", #""command":"cd /tmp && ls""#, "cd /tmp && ls"),
            ("Bash", #""command":"  ""#, "Bash"),
            ("Grep", #""pattern":"coupon\\w+","path":"/shop""#, #"Search coupon\w+"#),
            ("Glob", #""pattern":"**/*.vue""#, "Search **/*.vue"),
            ("WebSearch", #""query":"vat rounding""#, "Search vat rounding"),
            ("WebFetch", #""url":"https://example.com/a?key=1""#, "WebFetch"),
            ("Edit", #""file_path":7"#, "Edit"),
            ("mcp__drakkar__backlog_list", "", "drakkar › backlog_list"),
        ]
    )
    func activity(tool: String, input: String, told: String) throws {
        let translator = Translator()
        let fields = #""tool_name":"\#(tool)","tool_input":{\#(input)}"#
        #expect(try translator.translate(Self.hook("PreToolUse", fields))?.kind == .working(activity: told))
        guard case .needsUser(let asked, _)? = try translator.translate(Self.hook("PermissionRequest", fields))?.kind
        else {
            Issue.record("not asked")
            return
        }
        #expect(asked == told)
    }

    @Test("A long command is cut at a word")
    func longActivity() throws {
        let command = String(repeating: "word ", count: 100)
        let kind = try Translator().translate(
            Self.hook("PreToolUse", #""tool_name":"Bash","tool_input":{"command":"\#(command)"}"#)
        )?.kind
        guard case .working(let told?)? = kind else {
            Issue.record("not told")
            return
        }
        #expect(told.count <= AgentAsk.subjectLimit + 1 && told.hasSuffix("word…"))
    }

    @Test("Every hook Drakkar follows comes out as its agent event, with the pane, session and subagent")
    func kinds() throws {
        let translator = Translator()
        func kind(_ name: String, _ fields: String = "") throws -> AgentEvent.Kind? {
            try translator.translate(Self.hook(name, fields))?.kind
        }
        #expect(
            try kind("SessionStart", #""source":"compact","session_title":"Fix""#)
                == .sessionStarted(reason: .compact, title: "Fix")
        )
        #expect(try kind("SessionStart", #""source":"other""#) == .sessionStarted(reason: .startup, title: nil))
        #expect(try kind("SessionEnd", #""reason":"clear""#) == .sessionEnded(reason: .clear))
        #expect(try kind("SessionEnd", #""reason":"logout""#) == .sessionEnded(reason: .exit))
        #expect(try kind("UserPromptSubmit", #""prompt":"Hi""#) == .promptSubmitted(by: .user, title: nil, line: "Hi"))
        #expect(
            try kind("UserPromptSubmit", #""prompt":"<task-notification>x""#) == .promptSubmitted(by: .wake, title: nil)
        )
        #expect(try kind("PreToolUse", #""tool_name":"Bash""#) == .working(activity: "Bash"))
        #expect(try kind("PostToolUse", #""tool_name":"Bash""#) == .working(activity: nil))
        #expect(
            try kind("PermissionRequest", #""tool_name":"Read""#)
                == .needsUser(activity: "Read", ask: AgentAsk.Draft(verb: .use, subject: .text("Read")))
        )
        #expect(try kind("Elicitation") == .needsUser(activity: nil, ask: nil))
        #expect(
            try kind("StopFailure", #""error":"server_error","error_details":"500""#)
                == .turnFailed(error: "server_error", details: "500", lastMessage: nil, work: nil)
        )
        #expect(try kind("StopFailure", #""error":"rate_limit""#) == .limitReached(lastMessage: nil, work: nil))
        let signedOut = AgentEvent.Kind.turnFailed(
            error: "authentication_failed",
            details: nil,
            lastMessage: nil,
            work: nil,
            signedOut: true
        )
        #expect(try kind("StopFailure", #""error":"authentication_failed""#) == signedOut)
        // A failure told by a build without the field still reads.
        let older = #"{"turnFailed":{"error":"server_error"}}"#
        #expect(
            try JSONDecoder().decode(AgentEvent.Kind.self, from: Data(older.utf8))
                == .turnFailed(error: "server_error", details: nil, lastMessage: nil, work: nil)
        )
        #expect(try kind("Notification") == nil)
        let launched = #""tool_name":"Agent","tool_response":{"status":"async_launched","agentId":"a1"}"#
        #expect(try kind("PostToolUse", launched) == .helperLaunched(HelperLaunch(subagent: "a1", run: .background)))

        let event = try #require(translator.translate(Self.hook("SubagentStart", #""agent_id":"a1""#)))
        #expect(event.kind == .subagentStarted)
        #expect(event.agent == .claude)
        #expect(event.paneID == "pane-1")
        #expect(event.subagentID == "a1")
        #expect(event.cwd == URL(filePath: "/tmp/repo", directoryHint: .isDirectory))
    }

    @Test("A rate limit's StopFailure is the usage limit with its message and work, a subagent's too; others fail")
    func usageLimit() throws {
        let translator = Translator()
        let limited = try #require(
            translator.translate(
                Self.hook(
                    "StopFailure",
                    #""error":"rate_limit","error_details":"429","last_assistant_message":"Half done.","background_tasks":[]"#
                )
            )
        )
        #expect(limited.kind == .limitReached(lastMessage: "Half done.", work: BackgroundWork()))
        #expect(limited.status == .limit(resetsAt: nil))
        #expect(limited.endsTurn)

        let subagent = try #require(
            translator.translate(
                Self.hook("StopFailure", #""agent_id":"a1","error":"rate_limit","background_tasks":[]"#)
            )
        )
        #expect(subagent.subagentID == "a1")
        #expect(subagent.kind == .limitReached(lastMessage: nil, work: nil))

        let failed = try #require(translator.translate(Self.hook("StopFailure", #""error":"server_error""#)))
        #expect(failed.kind == .turnFailed(error: "server_error", details: nil, lastMessage: nil, work: nil))
        #expect(failed.status == .error)
    }

    @Test("A subagent's end in a folder named for its copy may be in its copy")
    func subagentInCopy() throws {
        let translator = Translator()
        let inCopy = try ClaudeHookEvent(
            json: Data(
                #"{"hook_event_name":"SubagentStop","session_id":"\#(firstSession)","agent_id":"a1","cwd":"/w/agent-a1/src"}"#
                    .utf8
            )
        )
        let elsewhere = try ClaudeHookEvent(
            json: Data(
                #"{"hook_event_name":"SubagentStop","session_id":"\#(firstSession)","agent_id":"a1","cwd":"/w/repo"}"#
                    .utf8
            )
        )
        #expect(translator.translate(inCopy)?.kind == .subagentEnded(work: nil, maybeInCopy: true))
        #expect(translator.translate(elsewhere)?.kind == .subagentEnded(work: nil, maybeInCopy: false))
    }

    @Test("A listed task a subagent started names it; once its call returned the answer, the task is the agent's")
    func taskOwners() throws {
        let translator = Translator()
        _ = try translator.translate(Self.backgroundShell("b1", by: "a1"))
        let work = try #require(translator.translate(Self.stop([Self.shell("b1")]))?.work)
        #expect(work.tasks == ["b1": RunningTask(kind: .shell, command: "make", owner: "a1")])
        #expect(work.agentsInFlight == ["a1"])

        let answered = #""tool_name":"Agent","tool_response":{"status":"completed","agentId":"a1"}"#
        #expect(
            try translator.translate(Self.hook("PostToolUse", answered))?.kind
                == .helperLaunched(HelperLaunch(subagent: "a1", run: .finished))
        )
        let after = try #require(translator.translate(Self.stop([Self.shell("b1")]))?.work)
        #expect(after.tasks["b1"]?.owner == nil)
        #expect(after.agentsInFlight.isEmpty)
    }

    @Test("A session's end forgets which tasks its subagents started; another session's are kept")
    func sessionEndForgetsOwners() throws {
        let translator = Translator()
        _ = try translator.translate(Self.backgroundShell("b1", by: "a1", session: firstSession))
        _ = try translator.translate(Self.backgroundShell("b2", by: "a2", session: secondSession))
        _ = try translator.translate(Self.hook("SessionEnd", session: firstSession, #""reason":"prompt_input_exit""#))
        #expect(
            try translator.translate(Self.stop([Self.shell("b1")], session: firstSession))?.work?.tasks["b1"]?.owner
                == nil
        )
        #expect(
            try translator.translate(Self.stop([Self.shell("b2")], session: secondSession))?.work?.tasks["b2"]?.owner
                == "a2"
        )
    }

    @Test("A session forgotten, or started anew by a new process, drops its tasks' owners, monitors and wakes")
    func forgottenSession() throws {
        let translator = Translator()
        _ = try translator.translate(Self.backgroundShell("b1", by: "a1"))
        _ = try translator.translate(
            Self.hook("PostToolUse", #""tool_name":"Monitor","tool_response":{"taskId":"m1"}"#)
        )
        _ = try translator.translate(Self.backgroundShell("b2"))
        _ = try translator.translate(Self.backgroundShell("b3", by: "a3", session: secondSession))
        translator.forget(session: firstSession)
        let work = try #require(translator.translate(Self.stop([Self.shell("b1"), Self.shell("m1")]))?.work)
        #expect(work.tasks["b1"]?.owner == nil)
        #expect(work.tasks["m1"]?.kind == .shell)
        #expect(!work.wakeExpected)
        #expect(
            try translator.translate(Self.stop([Self.shell("b3")], session: secondSession))?.work?.tasks["b3"]?.owner
                == "a3"
        )

        _ = try translator.translate(Self.backgroundShell("b4", by: "a4"))
        _ = try translator.translate(Self.backgroundShell("b5"))
        _ = try translator.translate(Self.hook("SessionStart", #""source":"compact""#))
        let compacted = try #require(translator.translate(Self.stop([Self.shell("b4")]))?.work)
        #expect(compacted.tasks["b4"]?.owner == "a4")
        #expect(compacted.wakeExpected)

        _ = try translator.translate(Self.backgroundShell("b6", by: "a6"))
        _ = try translator.translate(Self.backgroundShell("b7"))
        _ = try translator.translate(Self.hook("SessionStart", #""source":"resume""#))
        let resumed = try #require(translator.translate(Self.stop([Self.shell("b6")]))?.work)
        #expect(resumed.tasks["b6"]?.owner == nil)
        #expect(!resumed.wakeExpected)
    }

    @Test("A subagent that handed back its result and ended its turn is delivered until its next event")
    func handedBack() throws {
        let translator = Translator()
        let agent = #""tool_name":"Agent","tool_response":{"status":"async_launched","agentId":"a1"}"#
        _ = try translator.translate(Self.hook("PostToolUse", agent))
        _ = try translator.translate(Self.backgroundShell("b1", by: "a1"))
        let handback = #""agent_id":"a1","tool_name":"SubagentHandback","tool_response":{"success":true}"#
        _ = try translator.translate(Self.hook("PostToolUse", handback))
        let listed = #""agent_id":"a1","background_tasks":[\#(Self.shell("b1"))]"#
        let ended = try #require(translator.translate(Self.hook("SubagentStop", listed))?.work)
        #expect(ended.delivered == ["a1"])
        #expect(!ended.holds)
        let stop = try #require(translator.translate(Self.stop([Self.shell("b1")]))?.work)
        #expect(stop.delivered == ["a1"])
        #expect(stop.agentsInFlight == ["a1"])
        #expect(!stop.holds)

        _ = try translator.translate(Self.hook("SubagentStart", #""agent_id":"a1""#))
        let woke = try #require(translator.translate(Self.stop([Self.shell("b1")]))?.work)
        #expect(woke.delivered == nil)
        #expect(woke.holds)
    }

    @Test("A subagent that handed back its result holds until it ends that turn")
    func handedBackInTurn() throws {
        let translator = Translator()
        _ = try translator.translate(Self.backgroundShell("b1", by: "a1"))
        let handback = #""agent_id":"a1","tool_name":"SubagentHandback","tool_response":{"success":true}"#
        _ = try translator.translate(Self.hook("PostToolUse", handback))
        _ = try translator.translate(Self.hook("PreToolUse", #""agent_id":"a1","tool_name":"Bash""#))
        #expect(try translator.translate(Self.stop([Self.shell("b1")]))?.work?.delivered == nil)
    }

    @Test("Only the answer of a subagent's call makes the tasks that subagent started the agent's own")
    func otherToolKeepsOwners() throws {
        let translator = Translator()
        _ = try translator.translate(Self.backgroundShell("b1", by: "a1"))
        let other = #""tool_name":"Bash","tool_response":{"status":"completed","agentId":"a1"}"#
        _ = try translator.translate(Self.hook("PostToolUse", other))
        #expect(try translator.translate(Self.stop([Self.shell("b1")]))?.work?.tasks["b1"]?.owner == "a1")
    }

    @Test("The Monitor tool's task, listed as a shell, is a monitor")
    func monitor() throws {
        let translator = Translator()
        _ = try translator.translate(
            Self.hook("PostToolUse", #""tool_name":"Monitor","tool_response":{"taskId":"m1"}"#)
        )
        let work = try #require(translator.translate(Self.stop([Self.shell("m1"), Self.shell("b1")]))?.work)
        #expect(work.tasks["m1"]?.kind == .monitor)
        #expect(work.tasks["b1"]?.kind == .shell)
    }

    @Test("A Monitor call's time limit comes from the timeout Claude Code took, else the one asked for, capped")
    func monitorTimeLimit() throws {
        func limit(_ input: String, _ response: String) throws -> Duration? {
            let fields = #""tool_name":"Monitor","tool_input":{\#(input)},"tool_response":{\#(response)}"#
            return try Self.hook("PostToolUse", fields).startedTaskTimeLimit
        }
        #expect(try limit(#""timeout_ms":3600000"#, #""taskId":"m1","timeoutMs":1800000"#) == .seconds(1800))
        #expect(try limit(#""timeout_ms":600000"#, #""taskId":"m1""#) == .seconds(600))
        #expect(try limit(#""timeout_ms":3600000"#, #""taskId":"m1""#) == .seconds(1800))
        // A persistent monitor runs until it is stopped.
        #expect(try limit(#""persistent":true"#, #""taskId":"m1","timeoutMs":0,"persistent":true"#) == nil)
        #expect(try limit(#""command":"tail -f app.log""#, #""taskId":"m1""#) == nil)
        // A background shell has no time limit.
        let shell = #""tool_name":"Bash","tool_input":{"timeout_ms":60000},"tool_response":{"backgroundTaskId":"b1"}"#
        #expect(try Self.hook("PostToolUse", shell).startedTaskTimeLimit == nil)
    }

    @Test("A listed task with a time limit has its deadline a margin past it; one dropped from the list has none")
    func taskDeadline() throws {
        let translator = Translator()
        let start = Date(timeIntervalSince1970: 1_000_000)
        var monitor = try Self.hook(
            "PostToolUse",
            #""agent_id":"a1","tool_name":"Monitor","tool_input":{"timeout_ms":1800000},"#
                + #""tool_response":{"taskId":"m1","timeoutMs":1800000,"persistent":false}"#
        )
        monitor.receivedAt = start
        _ = translator.translate(monitor)
        _ = try translator.translate(Self.backgroundShell("b1"))
        let work = try #require(translator.translate(Self.stop([Self.shell("m1"), Self.shell("b1")]))?.work)
        let deadline = start + 1800 + ClaudeHookTranslator.deadlineMargin.timeInterval
        #expect(work.tasks["m1"] == RunningTask(kind: .monitor, command: "make", owner: "a1", deadline: deadline))
        #expect(work.tasks["b1"]?.deadline == nil)

        _ = try translator.translate(Self.stop([]))
        // The same id listed again is not the monitor that had the limit.
        #expect(try translator.translate(Self.stop([Self.shell("m1")]))?.work?.tasks["m1"]?.deadline == nil)
    }

    @Test("A task with a time limit started by an event without the time it was read has no deadline")
    func taskDeadlineWithoutReadTime() throws {
        let translator = Translator()
        let monitor = try Self.hook(
            "PostToolUse",
            #""agent_id":"a1","tool_name":"Monitor","tool_input":{"timeout_ms":1800000},"#
                + #""tool_response":{"taskId":"m1","timeoutMs":1800000,"persistent":false}"#
        )
        _ = translator.translate(monitor)
        let work = try #require(translator.translate(Self.stop([Self.shell("m1")]))?.work)
        #expect(work.tasks["m1"]?.deadline == nil)
    }

    @Test("A subagent that stopped after the agent's last tool result wakes it; one whose notice it got does not")
    func untoldSubagent() throws {
        let translator = Translator()
        let stopped = #""agent_id":"a1","background_tasks":[]"#
        let used = #""tool_name":"Read""#
        _ = try translator.translate(Self.hook("SubagentStop", stopped))
        _ = try translator.translate(Self.hook("PostToolUse", used))
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == false)

        _ = try translator.translate(Self.hook("PostToolUse", used))
        _ = try translator.translate(Self.hook("SubagentStop", stopped))
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == true)

        let notice = #""prompt":"<task-notification> <task-id>a1</task-id> </task-notification>""#
        _ = try translator.translate(Self.hook("UserPromptSubmit", notice))
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == false)
    }

    @Test("A subagent's result wakes the agent before its notice, which starts one more turn")
    func handbackBeforeNotice() throws {
        let translator = Translator()
        _ = try translator.translate(Self.hook("SubagentStop", #""agent_id":"a1","background_tasks":[]"#))
        _ = try translator.translate(
            Self.hook("UserPromptSubmit", #""source":"system","prompt":"<agent-message from=\"a1\"> Found it""#)
        )
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == true)
    }

    @Test("A shell the last Stop listed and this one does not wakes the agent, unless its notice woke it already")
    func untoldShell() throws {
        let translator = Translator()
        _ = try translator.translate(Self.stop([Self.shell("b1"), Self.shell("b2")]))
        let notice = #""prompt":"<task-notification> <task-id>b1</task-id> </task-notification>""#
        _ = try translator.translate(Self.hook("UserPromptSubmit", notice))
        #expect(try translator.translate(Self.stop([Self.shell("b2")]))?.work?.wakeExpected == false)
        _ = try translator.translate(
            Self.hook("UserPromptSubmit", #""prompt":"<task-notification> <task-id>b9</task-id> </task-notification>""#)
        )
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == true)
    }

    @Test("A task the agent started in its turn and missing from its Stop's list wakes it; a failed turn wakes nobody")
    func wakeExpected() throws {
        let translator = Translator()
        _ = try translator.translate(Self.backgroundShell("b1"))
        #expect(try translator.translate(Self.stop([Self.shell("b1")]))?.work?.wakeExpected == false)
        _ = try translator.translate(Self.backgroundShell("b2"))
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == true)
        // The next turn started nothing.
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == false)

        _ = try translator.translate(Self.backgroundShell("b3"))
        _ = try translator.translate(Self.hook("UserPromptSubmit", #""prompt":"Go on""#))
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == false)

        _ = try translator.translate(Self.backgroundShell("b4"))
        let failed = try Self.hook("StopFailure", #""error":"overloaded","background_tasks":[]"#)
        #expect(translator.translate(failed)?.work?.wakeExpected == false)
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == false)
        // A subagent's task wakes that subagent, not the agent.
        _ = try translator.translate(Self.backgroundShell("b5", by: "a1"))
        #expect(try translator.translate(Self.stop([]))?.work?.wakeExpected == false)
    }
}

@Suite("Session crons as background work")
struct SessionCronTranslatorTests {
    private static func hook(_ name: String, session: String = firstSession, _ fields: String = "") throws
        -> ClaudeHookEvent
    {
        let extra = fields.isEmpty ? "" : ",\(fields)"
        let json = #"{"hook_event_name":"\#(name)","session_id":"\#(session)","cwd":"/tmp/repo"\#(extra)}"#
        return try ClaudeHookEvent(json: Data(json.utf8), agentID: "pane-1")
    }

    /// A `Stop` with no background task whose `session_crons` is `crons`, or has none.
    private static func stop(crons: String?, session: String = firstSession) throws -> ClaudeHookEvent {
        let list = crons.map { #","session_crons":\#($0)"# } ?? ""
        return try hook("Stop", session: session, #""background_tasks":[]\#(list)"#)
    }

    private static func prompt(_ text: String, session: String = firstSession) throws -> ClaudeHookEvent {
        try hook("UserPromptSubmit", session: session, #""prompt":"\#(text)""#)
    }

    private static let crons = """
        [{"id":"8ef51338","schedule":"*/30 * * * *","recurring":true,"prompt":"say hi"},
        {"id":"8e6f07af","schedule":"59 22 5 11 *","recurring":false,"prompt":"say bye"}]
        """

    /// The kinds of the tasks the end of turn `event` lists.
    private static func tasks(_ event: AgentEvent?) -> [BackgroundTaskKind] {
        guard case .turnEnded(_, let work?) = event?.kind else { return [] }
        return work.tasks.values.map(\.kind)
    }

    @Test("session_crons gives each cron with its prompt; an empty list none, a missing one nil")
    func decoded() throws {
        let stop = try Self.stop(crons: Self.crons)
        let hi = ClaudeHookEvent.SessionCron(id: "8ef51338", prompt: "say hi")
        #expect(stop.sessionCrons == [hi, ClaudeHookEvent.SessionCron(id: "8e6f07af", prompt: "say bye")])
        #expect(try Self.stop(crons: "[]").sessionCrons == [])
        #expect(try Self.stop(crons: nil).sessionCrons == nil)
    }

    @Test("A Stop's crons are tasks of the agent's own until a Stop without them")
    func listedUntilDropped() throws {
        let translator = Translator()
        #expect(Self.tasks(translator.translate(try Self.stop(crons: Self.crons))) == [.cron, .cron])
        _ = translator.translate(try Self.prompt("go on"))
        let one = try Self.stop(crons: #"[{"id":"8ef51338","prompt":"say hi"}]"#)
        #expect(Self.tasks(translator.translate(one)) == [.cron])
        #expect(Self.tasks(translator.translate(try Self.stop(crons: "[]"))).isEmpty)
        _ = translator.translate(try Self.stop(crons: Self.crons))
        #expect(Self.tasks(translator.translate(try Self.stop(crons: nil))).isEmpty)
    }

    @Test("A subagent's end lists the crons too, and keeps them when it has no list of crons")
    func subagentEnd() throws {
        let translator = Translator()
        _ = translator.translate(try Self.stop(crons: Self.crons))
        let end = try Self.hook("SubagentStop", #""agent_id":"a1","background_tasks":[]"#)
        guard case .subagentEnded(let work?, _) = translator.translate(end)?.kind else {
            Issue.record("No work listed")
            return
        }
        #expect(work.tasks.values.map(\.kind) == [.cron, .cron])
        #expect(!work.wakeExpected)
    }

    @Test("A prompt that is a listed cron's wakes the agent; another prompt is the user's, and keeps the crons")
    func cronPromptWakes() throws {
        let translator = Translator()
        #expect(
            translator.translate(try Self.prompt("say bye"))?.kind
                == .promptSubmitted(by: .user, title: nil, line: "say bye")
        )
        _ = translator.translate(try Self.stop(crons: Self.crons))
        #expect(translator.translate(try Self.prompt("say hi"))?.kind == .promptSubmitted(by: .wake, title: nil))
        #expect(
            translator.translate(try Self.prompt("say hi there"))?.kind
                == .promptSubmitted(by: .user, title: nil, line: "say hi there")
        )
        #expect(translator.translate(try Self.prompt("say bye"))?.kind == .promptSubmitted(by: .wake, title: nil))
        // Another session's crons are not this one's.
        #expect(
            translator.translate(try Self.prompt("say bye", session: secondSession))?.kind
                == .promptSubmitted(by: .user, title: nil, line: "say bye")
        )
    }

    @Test("A long cron prompt, listed cut, still matches the prompt it fires")
    func longPrompt() throws {
        let cron = ClaudeHookEvent.SessionCron(id: "c1", prompt: "Check the deploy… [+42 chars]")
        #expect(cron.fired(as: "Check the deploy and tell me what failed in the last forty runs"))
        #expect(!cron.fired(as: "Check the build"))
        #expect(!ClaudeHookEvent.SessionCron(id: "c2").fired(as: "say hi"))
    }

    @Test("The session's end, a new process and a forgotten session drop its crons")
    func droppedWithSession() throws {
        let translator = Translator()
        for end in [
            { _ = translator.translate(try Self.hook("SessionEnd", #""reason":"other""#)) },
            { _ = translator.translate(try Self.hook("SessionStart", #""source":"resume""#)) },
            { translator.forget(session: firstSession) },
        ] as [() throws -> Void] {
            _ = translator.translate(try Self.stop(crons: Self.crons))
            try end()
            #expect(
                translator.translate(try Self.prompt("say hi"))?.kind
                    == .promptSubmitted(by: .user, title: nil, line: "say hi")
            )
            let subagentEnd = try Self.hook("SubagentStop", #""agent_id":"a1","background_tasks":[]"#)
            guard case .subagentEnded(let work?, _) = translator.translate(subagentEnd)?.kind else {
                Issue.record("No work listed")
                return
            }
            #expect(work.tasks.isEmpty)
        }
    }

    @Test("The user's prompt names the session as one line, without the files, pastes and images it starts with")
    func promptLine() throws {
        let translator = Translator()
        func line(_ prompt: String) throws -> String? {
            let json = try JSONEncoder().encode(["prompt": prompt])
            let fields = try #require(String(bytes: json.dropFirst().dropLast(), encoding: .utf8))
            guard
                case .promptSubmitted(.user, _, let line) = translator.translate(
                    try Self.hook("UserPromptSubmit", fields)
                )?.kind
            else { return nil }
            return line
        }
        #expect(
            try line("Write tests for the session index:\n  cover a renamed session")
                == "Write tests for the session index: cover a renamed session"
        )
        #expect(try line("@src/index.ts @README.md explain the index") == "explain the index")
        #expect(try line("[Pasted text #1 +20 lines] [Image #2] why does this fail?") == "why does this fail?")
        #expect(try line("@README.md [Image #1]") == nil)
        #expect(try line(String(repeating: "word ", count: 100))?.count == 200)
    }

    @Test("A Bash call that adds a worktree is told as it starts and ends, no other call or tool is")
    func worktreeAdds() throws {
        let translator = Translator()
        func told(_ name: String, _ tool: String, _ command: String) throws -> WorktreeAddCommand? {
            let fields = #""tool_name":"\#(tool)","tool_input":{"command":"\#(command)"}"#
            return try translator.translate(Self.hook(name, fields))?.worktreeAdd
        }
        let add = "cd web && git -C .. worktree   add -b fix ../fix main"
        #expect(try told("PreToolUse", "Bash", add) == .started)
        #expect(try told("PostToolUse", "Bash", add) == .ended)
        #expect(try told("PostToolUseFailure", "Bash", add) == .ended)
        #expect(try told("PermissionRequest", "Bash", add) == nil)
        #expect(try told("PreToolUse", "Bash", "git worktree list && git add .") == nil)
        #expect(try told("PreToolUse", "Monitor", add) == nil)
    }

    @Test func foldersOfEditsAndCommandsAreToldAndThoseOfReadsAreNot() throws {
        let translator = Translator()
        func told(_ name: String, _ tool: String, _ input: String) throws -> [String]? {
            let fields = #""tool_name":"\#(tool)","tool_input":{\#(input)}"#
            return try translator.translate(Self.hook(name, fields))?.workFolders
        }
        let file = #""file_path":"/p/app-5/Sources/a.swift""#
        #expect(try told("PostToolUse", "Edit", file) == ["/p/app-5/Sources"])
        #expect(try told("PostToolUse", "NotebookEdit", #""notebook_path":"/p/app-5/a.ipynb""#) == ["/p/app-5"])
        #expect(try told("PreToolUse", "Edit", file) == nil)
        #expect(try told("PostToolUse", "Read", file) == nil)
        #expect(try told("PreToolUse", "Bash", #""command":"cd /p/app-5 && make""#) == ["/p/app-5"])
        #expect(try told("PreToolUse", "Bash", #""command":"git -C /p/app-5 status""#) == nil)
    }
}
