import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite("What the server of a Codex tab tells")
struct CodexTabFollowerTests {
    private static let session = CodexHookSamples.session
    private static let other = "01a2afad-3f0d-7a90-8d7e-c0c5ab575e6a"
    private static let title = "01a2afab-6f3b-7d21-bbd6-65a5df91173b"

    @Test("The conversation the window opens is the pane's session before its first prompt, with its model and effort")
    func opens() {
        var tab = Tab()
        let news = tab.notify("thread/started", Self.started(Self.session))
        #expect(news.events.map(\.kind) == [.sessionStarted(reason: .startup, title: nil)])
        #expect(news.events.first?.sessionID == Self.session)
        #expect(news.events.first?.paneID == "pane-1")
        #expect(news.usages.last?.model == "gpt-6-luna")
        #expect(news.usages.last?.effort == "low")
    }

    @Test("The model shows by the name Codex gives it, found on any page of its list, and by its id without one")
    func modelName() {
        var tab = Tab(showing: Self.session)
        let first = tab.answer(to: .models(after: nil), #"{"data":[{"model":"m","displayName":"M"}],"nextCursor":"1"}"#)
        #expect(first.asked == [.models(after: "1")])
        let last = #"{"data":[{"model":"gpt-6-luna","displayName":"GPT-6-Luna"}],"nextCursor":null}"#
        #expect(tab.answer(to: .models(after: "1"), last).usages.last?.model == "GPT-6-Luna")
        #expect(tab.notify("thread/started", Self.started(Self.other)).usages.last?.model == "GPT-6-Luna")

        var silent = Tab(showing: Self.session)
        #expect(silent.answer(to: .models(after: nil), #"{"data":[]}"#).usages.last?.model == "gpt-6-luna")
    }

    @Test("A model given from elsewhere shows once the conversation is read again")
    func modelChanged() {
        #expect(CodexTabFollower(pane: "pane-1", told: CodexTold()).readSessionAgain().isEmpty)
        var tab = Tab(showing: Self.session)
        #expect(tab.readAgain().asked == [.thread(Self.session)])
        let read = #"{"thread":\#(Self.thread(Self.session).replacing("gpt-6-luna", with: "gpt-6-sol"))}"#
        #expect(tab.answer(to: .thread(Self.session), read).usages.last?.model == "gpt-6-sol")
    }

    @Test("A resumed conversation gets the permissions its tab started with, once; without any it keeps its own")
    func rights() throws {
        func resumed(_ options: [String]) throws -> [CodexRequest] {
            var follower = CodexTabFollower(pane: "pane-1", told: CodexTold())
            _ = follower.connect(to: CodexTabFollower.Tab(processID: 42, options: options))
            var asked: [CodexRequest] = []
            for id in [Self.session, Self.other] {
                let json = Data(#"{"thread":\#(Self.thread(id))}"#.utf8)
                let answer = try JSONDecoder().decode(JSONValue.self, from: json)
                for case .ask(let request) in follower.take(answer, to: .thread(id), at: .now) {
                    if case .rights = request { asked.append(request) }
                }
            }
            return asked
        }
        #expect(try resumed([]).isEmpty)
        let asked = try resumed(CodexPermissionMode.manual.serverOptions)
        #expect(asked.count == 1)
        #expect(asked.first?.method == "thread/settings/update")
        #expect(
            asked.first?.parameters == [
                "threadId": .string(Self.session), "approvalPolicy": "on-request",
                "sandboxPolicy": ["type": "readOnly", "networkAccess": false],
            ]
        )
        for mode in CodexPermissionMode.allCases where mode != .ownSettings {
            #expect(CodexTabRights(options: mode.serverOptions)?.settings(ofThread: "x")["sandboxPolicy"] != nil)
        }
        #expect(CodexTabRights(options: CodexPermissionMode.ownSettings.serverOptions) == nil)
    }

    @Test("The permissions are asked for again after a lost connection, until the server took them")
    func rightsAgain() throws {
        let options = CodexPermissionMode.manual.serverOptions
        let rights = try #require(CodexTabRights(options: options))
        var follower = CodexTabFollower(pane: "pane-1", told: CodexTold())
        func connect() -> [CodexRequest] {
            follower.connect(to: CodexTabFollower.Tab(processID: 42, options: options)).asked
        }
        #expect(!connect().contains(.rights(rights, thread: Self.session)))
        let json = Data(#"{"thread":\#(Self.thread(Self.session))}"#.utf8)
        let answer = try JSONDecoder().decode(JSONValue.self, from: json)
        let shown = follower.take(answer, to: .thread(Self.session), at: .now).asked
        #expect(shown.contains(.rights(rights, thread: Self.session)))
        _ = follower.take(nil, to: .rights(rights, thread: Self.session), at: .now)
        #expect(connect().contains(.rights(rights, thread: Self.session)))
        _ = follower.take([:], to: .rights(rights, thread: Self.session), at: .now)
        #expect(!connect().contains(.rights(rights, thread: Self.session)))
    }

    @Test("A thread Codex starts for itself is no conversation")
    func titleThread() {
        var tab = Tab(showing: Self.session)
        #expect(tab.notify("thread/started", Self.started(Self.title, ephemeral: true)).isEmpty)
        let news = tab.notify("thread/status/changed", Self.status(Self.title, #"{"type":"active","activeFlags":[]}"#))
        #expect(news.events.isEmpty)
        #expect(
            tab.answer(to: .thread(Self.title), #"{"thread":\#(Self.thread(Self.title, ephemeral: true))}"#).isEmpty
        )
    }

    @Test("The window waits for the user by its status alone, says what the hook asked, and goes on after the answer")
    func approval() throws {
        var tab = Tab(showing: Self.session)
        try tab.hook(CodexHookSamples.permissionRequestBash)
        let asked = tab.notify("thread/status/changed", Self.waiting(Self.session))
        guard case .needsUser(nil, let ask?) = asked.events.first?.kind else {
            Issue.record("Not a question: \(asked)")
            return
        }
        #expect(ask.verb == .run)
        let answered = tab.notify("thread/status/changed", Self.active(Self.session))
        #expect(answered.presences.map(\.status) == [.busy])
        #expect(answered.events.isEmpty)
    }

    @Test("Idle tells the end no hook tells, and asks for the limits and the model again")
    func idle() {
        var tab = Tab(showing: Self.session)
        let news = tab.notify("thread/status/changed", Self.status(Self.session, #"{"type":"idle"}"#))
        #expect(news.presences.map(\.status) == [.idle])
        #expect(news.asked == [.thread(Self.session), .limits])
    }

    @Test("Another conversation in the window takes the pane over", arguments: ["/new", "/resume"])
    func otherConversation(command: String) {
        var tab = Tab(showing: Self.session)
        let news: [CodexTabFollower.Step]
        if command == "/new" {
            news = tab.notify("thread/started", Self.started(Self.other))
        } else {
            #expect(tab.notify("thread/status/changed", Self.active(Self.other)).asked == [.thread(Self.other)])
            let older = Self.thread(Self.other, createdAt: 1, status: #"{"type":"active","activeFlags":[]}"#)
            news = tab.answer(to: .thread(Self.other), #"{"thread":\#(older)}"#)
        }
        let reason: SessionStartReason = command == "/new" ? .clear : .resume
        #expect(news.events.map(\.kind) == [.sessionStarted(reason: reason, title: nil)])
        #expect(news.events.first?.sessionID == Self.other)
    }

    @Test("A resumed conversation, which no notification names, is found among the loaded ones")
    func resumed() {
        var tab = Tab()
        #expect(tab.answer(to: .loadedThreads, #"{"data":["\#(Self.session)"]}"#).asked == [.thread(Self.session)])
        let news = tab.answer(to: .thread(Self.session), #"{"thread":\#(Self.thread(Self.session))}"#)
        #expect(news.events.first?.sessionID == Self.session)

        var early = Tab()
        #expect(early.answer(to: .loadedThreads, #"{"data":[]}"#).isEmpty)
        let status = Self.status(Self.session, #"{"type":"idle"}"#)
        #expect(early.notify("thread/status/changed", status).asked == [.thread(Self.session)])
    }

    @Test("A subagent's question shows on the pane as its own")
    func subagentAsks() throws {
        var tab = Tab(showing: Self.session)
        try tab.hook(CodexHookSamples.subagentStart)
        let asked = tab.notify("thread/status/changed", Self.waiting(CodexHookSamples.subagent)).events.first
        #expect(asked?.status == .needsYou)
        #expect(asked?.subagentID == CodexHookSamples.subagent)
        #expect(asked?.sessionID == Self.session)
        let answered = tab.notify("thread/status/changed", Self.active(CodexHookSamples.subagent)).events.first
        #expect(answered?.kind == .working(activity: nil))
        #expect(tab.notify("thread/status/changed", Self.active(CodexHookSamples.subagent)).isEmpty)
    }

    @Test("A subagent whose question was denied ended, which no hook tells; one that never asked is left to its hooks")
    func deniedSubagent() throws {
        var tab = Tab(showing: Self.session)
        try tab.hook(CodexHookSamples.subagentStart)
        let idle = Self.status(CodexHookSamples.subagent, #"{"type":"idle"}"#)
        #expect(tab.notify("thread/status/changed", idle).isEmpty)
        for goesOn in [true, false] {
            _ = tab.notify("thread/status/changed", Self.waiting(CodexHookSamples.subagent))
            if goesOn { _ = tab.notify("thread/status/changed", Self.active(CodexHookSamples.subagent)) }
            let ended = tab.notify("thread/status/changed", idle).events
            #expect(ended.map(\.kind) == [.subagentEnded(work: nil, maybeInCopy: false)])
            #expect(ended.first?.subagentID == CodexHookSamples.subagent)
            #expect(tab.notify("thread/status/changed", idle).isEmpty)
        }
    }

    @Test("A failed turn tells the error the hook of the model's request gave, and a used up limit as a limit")
    func failures() throws {
        var tab = Tab(showing: Self.session)
        let failed = #"{"type":"systemError"}"#
        #expect(tab.notify("thread/status/changed", Self.status(Self.session, failed)).asked == [.limits])
        let free = #"{"rateLimits":{"primary":{"usedPercent":12.4,"windowDurationMins":300,"resetsAt":1798257147}}}"#
        let news = tab.answer(to: .limits, free)
        #expect(news.events.first?.status == .error)
        #expect(news.usages.last?.fiveHour?.percent == 12)
        #expect(news.usages.last?.week == nil)

        _ = tab.notify("thread/status/changed", Self.status(Self.session, failed))
        let full = #"""
            {"rateLimits":{"primary":{"usedPercent":3,"windowDurationMins":300,"resetsAt":1798257147},
            "secondary":{"usedPercent":100,"windowDurationMins":10080,"resetsAt":1798843947}}}
            """#
        let limited = tab.answer(to: .limits, full)
        #expect(limited.events.first?.status?.isLimit == true)
        #expect(limited.usages.last?.week?.percent == 100)
    }

    @Test("A window that is neither five hours nor a week is not told as one", arguments: [1440, 43200, 525_600])
    func otherLimitWindows(minutes: Int) throws {
        var tab = Tab(showing: Self.session)
        _ = tab.notify("thread/status/changed", Self.status(Self.session, #"{"type":"systemError"}"#))
        let limits =
            #"{"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":\#(minutes),"resetsAt":1798257147}}}"#
        let usage = try #require(tab.answer(to: .limits, limits).usages.last)
        #expect(usage.fiveHour == nil)
        #expect(usage.week == nil)
    }

    @Test("Hooks Codex does not trust are a caution, not a failed turn; trusted ones take it back")
    func refusedHooks() {
        var tab = Tab(showing: Self.session)
        let hook = #"{"key":"/<session-flags>/config.toml:stop:0:0","trustStatus":"modified"}"#
        #expect(tab.answer(to: .hooks, #"{"data":[{"hooks":[\#(hook)]}]}"#).cautions == [.hooksRefused])
        let trusted = CodexServerOptions.events.map {
            #"{"key":"/<session-flags>/config.toml:\#($0):0:0","trustStatus":"trusted"}"#
        }
        #expect(tab.answer(to: .hooks, #"{"data":[{"hooks":[\#(trusted.joined(separator: ","))]}]}"#).cautions == [nil])
    }

    @Test("Lines of the flow Codex did not take are told as the tab connects, and a hook among them is a caution")
    func refusedFlow() {
        let hook = FlowRefusal(line: "codex/hooks/gate", answer: "unknown configuration field")
        let role = FlowRefusal(line: "codex/agents/r.toml", answer: "malformed")
        let trusted = (0..<12).map { #"{"key":"/<session-flags>/x:\#($0):0","trustStatus":"trusted"}"# }
        let answer = { (count: Int) in #"{"data":[{"hooks":[\#(trusted.prefix(count).joined(separator: ","))]}]}"# }
        for (refusals, caution) in [
            ([hook, role], AgentCaution.hooksLeftOut(names: ["gate"], firstAnswer: hook.answer)),
            ([hook, FlowRefusal(line: nil, answer: "too many")], .flowRefused("too many")), ([role], nil), ([], nil),
        ] {
            var tab = Tab(showing: Self.session)
            let steps = tab.connect(CodexTabFollower.Tab(processID: 1, hooks: 11, refusals: refusals))
            guard case .tell(.notice(.flowRefusals(_, let told)))? = steps.first else {
                Issue.record("Nothing told of the flow")
                return
            }
            #expect(told == refusals)
            let again = tab.connect(CodexTabFollower.Tab(processID: 1, hooks: 11, refusals: refusals))
            #expect(!again.contains { if case .tell = $0 { true } else { false } })
            #expect(tab.answer(to: .hooks, answer(11)).cautions == [caution])
        }
        var tab = Tab(showing: Self.session)
        _ = tab.connect(CodexTabFollower.Tab(processID: 1, hooks: 12))
        #expect(tab.answer(to: .hooks, answer(11)).cautions == [.hooksRefused])
        #expect(tab.answer(to: .hooks, answer(12)).cautions == [nil])
    }

    @Test("A thread idle with a question in its window is not told idle")
    func idleWithQuestion() throws {
        var tab = Tab(showing: Self.session)
        let hook = { (name: String) in
            #"{"hook_event_name":"\#(name)","session_id":"\#(Self.session)","tool_name":"request_user_input_async","tool_input":{"questions":[{"title":"Tea?"}]}}"#
        }
        let idle = Self.status(Self.session, #"{"type":"idle"}"#)
        try tab.hook(hook("PreToolUse"))
        #expect(tab.notify("thread/status/changed", idle).presences.isEmpty)
        try tab.hook(hook("UserPromptSubmit"))
        #expect(tab.notify("thread/status/changed", idle).presences.map(\.status) == [.idle])
    }

    @Test("The context is what the session's file tells, then each request's own as its hook tells it")
    func context() throws {
        var tab = Tab(showing: Self.session, context: CodexContext(windowSize: 258_400))
        #expect(tab.takeTold().usages.isEmpty)
        try tab.hook(Self.request(tokens: 60_000))
        let told = tab.takeTold().usages.last
        #expect(told?.context == AgentUsage.Context(usedTokens: 60_000, windowSize: 258_400, percent: 19))
        #expect(told?.model == "gpt-6-luna")

        tab.files.context = CodexContext(usedTokens: 20_000, windowSize: 258_400)
        let compacted = tab.answer(to: .thread(Self.session), Self.started(Self.session)).usages.last
        #expect(compacted?.context?.usedTokens == 20_000)
    }

    @Test("A new conversation takes no context of the one before it")
    func contextOfNew() throws {
        var tab = Tab(showing: Self.session, context: CodexContext(windowSize: 258_400))
        try tab.hook(Self.request(tokens: 60_000))
        #expect(tab.takeTold().usages.last?.context != nil)
        tab.files.context = CodexContext()
        let news = tab.notify("thread/started", Self.started(Self.other))
        #expect(news.usages.last?.sessionID == Self.other && news.usages.last?.context == nil)
        #expect(tab.takeTold().usages.isEmpty)
    }

    private static func request(tokens: Int) -> String {
        CodexHookSamples.modelRequestCompleted
            .replacing(#""total_tokens": 2"#, with: #""total_tokens": \#(tokens)"#)
    }

    @Test("The project's skills follow the flow's once Codex told which it has, and one of a flow's name stays out")
    func projectSkills() {
        var tab = Tab()
        let skills = ["tidy", "plan"].map {
            CodexProjectSkills.Skill(folder: "/shop/.claude/skills/\($0)", text: "", otherFiles: [])
        }
        let project = CodexProjectSkills(folder: "/shop/.claude/skills", isTrusted: true, skills: skills)
        let asked = tab.connect(
            CodexTabFollower.Tab(processID: 42, flowSkills: ["/flow/skills"], folder: "/shop", projectSkills: project)
        ).asked
        #expect(asked.prefix(2) == [.skills(["/flow/skills"]), .knownSkills(folder: "/shop")])
        let known = #"{"data":[{"cwd":"/shop","skills":[{"name":"plan","path":"/flow/skills/plan/SKILL.md"}]}]}"#
        let given = tab.answer(to: .knownSkills(folder: "/shop"), known).asked
        #expect(given == [.skills(["/flow/skills", "/shop/.claude/skills/tidy"])])
    }

    // MARK: - Messages

    private static func thread(
        _ id: String,
        ephemeral: Bool = false,
        createdAt: Int = 1_798_243_575,
        status: String = #"{"type":"idle"}"#
    ) -> String {
        #"""
        {"id":"\#(id)","sessionId":"\#(id)","forkedFromId":null,"parentThreadId":null,"ephemeral":\#(ephemeral),
        "path":"/codex/rollout.jsonl","model":"gpt-6-luna","reasoningEffort":"low","createdAt":\#(createdAt),"status":\#(status)}
        """#
    }

    private static func started(_ id: String, ephemeral: Bool = false) -> String {
        #"{"thread":\#(thread(id, ephemeral: ephemeral))}"#
    }

    private static func status(_ id: String, _ status: String) -> String {
        #"{"threadId":"\#(id)","status":\#(status)}"#
    }

    private static func active(_ id: String) -> String { status(id, #"{"type":"active","activeFlags":[]}"#) }
    private static func waiting(_ id: String) -> String {
        status(id, #"{"type":"active","activeFlags":["waitingOnApproval"]}"#)
    }

    private final class Files {
        var context: CodexContext
        init(_ context: CodexContext) { self.context = context }
    }

    private struct Tab {
        let files: Files
        private let told = CodexTold()
        private var follower: CodexTabFollower
        private let now = Date(timeIntervalSince1970: 1_798_243_600)

        init(showing session: String? = nil, context: CodexContext = CodexContext()) {
            let files = Files(context)
            self.files = files
            follower = CodexTabFollower(pane: "pane-1", told: told) { _ in files.context }
            if let session { _ = notify("thread/started", CodexTabFollowerTests.started(session)) }
        }

        func hook(_ sample: String) throws {
            told.note(try CodexHookEvent(json: Data(sample.utf8), agentID: "pane-1"))
        }

        func readAgain() -> [CodexTabFollower.Step] { follower.readSessionAgain() }

        mutating func takeTold() -> [CodexTabFollower.Step] { follower.takeToldContext() }

        mutating func connect(_ tab: CodexTabFollower.Tab) -> [CodexTabFollower.Step] { follower.connect(to: tab) }

        mutating func notify(_ method: String, _ json: String) -> [CodexTabFollower.Step] {
            follower.take(notification: method, Self.value(json), at: now)
        }

        mutating func answer(to request: CodexRequest, _ json: String) -> [CodexTabFollower.Step] {
            follower.take(Self.value(json), to: request, at: now)
        }

        private static func value(_ json: String) -> JSONValue {
            (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? .null
        }
    }
}

extension [CodexTabFollower.Step] {
    fileprivate var asked: [CodexRequest] {
        compactMap { if case .ask(let request) = $0 { request } else { nil } }
    }
    fileprivate var events: [AgentEvent] {
        compactMap { if case .tell(.notice(.event(let event))) = $0 { event } else { nil } }
    }
    fileprivate var usages: [AgentUsage] {
        compactMap { if case .tell(.notice(.usage(_, _, let usage))) = $0 { usage } else { nil } }
    }
    fileprivate var cautions: [AgentCaution?] {
        compactMap { if case .tell(.notice(.caution(_, let caution))) = $0 { .some(caution) } else { nil } }
    }
    fileprivate var presences: [AgentPresence] {
        flatMap { step -> [AgentPresence] in if case .tell(.running(let live)) = step { live } else { [] } }
    }
}
