import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

extension HostSuites.HostConformanceTests {
    private static let twoAgents = #","background_tasks":[\#(running("a1")),\#(running("a2"))]"#
    private static let oneAgent = #","background_tasks":[\#(running("a2"))]"#

    private static func running(_ id: String) -> String {
        #"{"id":"\#(id)","type":"subagent","status":"running","description":"Look"}"#
    }

    private static func wake(_ id: String) -> String {
        #","prompt":"<task-notification><task-id>\#(id)</task-id></task-notification>""#
    }

    private static func said(_ words: String) -> String {
        #","last_assistant_message":"\#(words)""#
    }

    @Test(arguments: HostKind.allCases)
    func answerToTheUserIsNewsWhileSubagentsHoldTheAgent(kind: HostKind) async throws {
        try await kind.withFreshHost { host, _ in
            let reader = client(of: host)
            try await reader.connect(over: try await host.connect())
            func hook(_ name: String, _ extra: String = "") async throws {
                try await postHook(name, agent: "pane-1", session: Self.firstSession, extra, to: host)
            }
            func notices() async throws -> [HostNotice] {
                try await HostNotices(client: reader).list(after: nil).notices
            }
            try await hook("UserPromptSubmit", #","prompt":"Why?""#)
            try await hook("Stop", Self.said("Because.") + Self.twoAgents)
            let answer = try await notices()
            #expect(answer.map(\.kind) == [.done])
            #expect(answer.first?.body == "Because.")

            try await hook("SubagentStop", #","agent_id":"a1""# + Self.oneAgent)
            #expect(try await notices() == answer)
            try await HostNotices(client: reader).dismiss(answer.map(\.id))

            try await hook("UserPromptSubmit", Self.wake("a1"))
            try await hook("Stop", Self.said("One is back.") + Self.oneAgent)
            #expect(try await notices().isEmpty)

            try await hook("SubagentStop", #","agent_id":"a2","background_tasks":[]"#)
            try await hook("UserPromptSubmit", Self.wake("a2"))
            try await hook("Stop", Self.said("All done.") + #","background_tasks":[]"#)
            #expect(try await notices().map(\.body) == ["All done."])
        }
    }

    private func noticesStanding(after hooks: [(name: String, extra: String)], role: HostEngine.Role) async
        -> [[String]]
    {
        let host = InProcessHost(role: role)
        var told: [[String]] = []
        for hook in hooks {
            _ = await host.engine.receiveHook(
                TestHooks.request(hook.name, agent: "pane-1", session: Self.firstSession, hook.extra)
            )
            told.append(await host.engine.notices.page(after: nil).notices.map { $0.body ?? $0.kind.rawValue })
        }
        return told
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func unseenAnswerStandsUntilTheUsersNextPrompt(role: HostEngine.Role) async {
        let told = await noticesStanding(
            after: [
                ("UserPromptSubmit", #","prompt":"Why?""#),
                ("Stop", Self.said("Because.") + Self.twoAgents),
                ("SubagentStop", #","agent_id":"a1""# + Self.oneAgent),
                ("UserPromptSubmit", Self.wake("a1")),
                ("Stop", Self.said("One is back.") + Self.oneAgent),
                ("UserPromptSubmit", Self.wake("a2")),
                ("Stop", Self.said("All done.") + #","background_tasks":[]"#),
                ("UserPromptSubmit", #","prompt":"Thanks""#),
            ],
            role: role
        )
        let answer = ["Because."]
        #expect(told == [[], answer, answer, answer, answer, answer, ["All done."], []])
    }

    @Test func promptToAnAgentAtWorkTakesItsUnseenAnswer() async {
        let told = await noticesStanding(
            after: [
                ("UserPromptSubmit", #","prompt":"Why?""#),
                ("Stop", Self.said("Because.") + Self.oneAgent),
                ("UserPromptSubmit", Self.wake("a2")),
                ("UserPromptSubmit", #","prompt":"And how?""#),
            ],
            role: .userMac
        )
        #expect(told == [[], ["Because."], ["Because."], []])
    }

    @Test func questionReplacesAnUnseenAnswerAndGoesOnceAnswered() async {
        let command = #","tool_name":"Bash","tool_input":{"command":"make"}"#
        let told = await noticesStanding(
            after: [
                ("UserPromptSubmit", #","prompt":"Why?""#),
                ("Stop", Self.said("Because.") + Self.oneAgent),
                ("PermissionRequest", #","agent_id":"a2""# + command),
                ("PostToolUse", #","agent_id":"a2","tool_name":"Bash""#),
            ],
            role: .userMac
        )
        #expect(told[1] == ["Because."])
        #expect(told[2].count == 1 && told[2] != told[1])
        #expect(told[3].isEmpty)
    }

    @Test(arguments: [HostEngine.Role.userMac, .server])
    func endOfBackgroundWorkWithNoNewAnswerIsNoSecondNotice(role: HostEngine.Role) async throws {
        let host = InProcessHost(role: role, turnTimings: AgentTurnTimings(wakeGrace: .milliseconds(20)))
        func hook(_ name: String, _ extra: String) async {
            _ = await host.engine.receiveHook(
                TestHooks.request(name, agent: "pane-1", session: Self.firstSession, extra)
            )
        }
        await hook("UserPromptSubmit", #","prompt":"Why?""#)
        await hook("Stop", Self.said("Because.") + Self.oneAgent)
        let answer = try #require(await host.engine.notices.page(after: nil).notices.first)
        _ = await host.engine.isolated { $0.notices.dismissByClient([answer.id]) }
        await hook("SubagentStop", #","agent_id":"a2","background_tasks":[]"#)
        #expect(await eventually { await host.engine.turn(ofAgent: "pane-1")?.displayStatus == .done })
        await host.engine.waitForQueued()
        #expect(await host.engine.notices.page(after: nil).notices.isEmpty)
    }

    #if DEBUG
        @Test func codexAnswerToTheUserIsNewsWhileItsSubagentRuns() async throws {
            let queue = try CodexQueue(inbox: FakeInbox(), panes: [CodexHookSamples.session: "pane-1"])
            let host = InProcessHost(agent: .codex(queue: queue))
            func hook(_ name: String, _ extra: String = "") async {
                let body = TestHooks.body(name, session: CodexHookSamples.session, extra)
                _ = await host.engine.receiveHook(
                    HookRequest(route: .hook, agent: .codex, agentID: "pane-1", body: Array(body.utf8))
                )
            }
            await hook("UserPromptSubmit", #","prompt":"Why?""#)
            await hook("SubagentStart", #","agent_id":"\#(CodexHookSamples.subagent)""#)
            await hook("Stop", Self.said("Because."))
            #expect(await host.engine.turn(ofAgent: "pane-1")?.displayStatus == .waiting(agents: 1))
            #expect(await host.engine.notices.page(after: nil).notices.map(\.body) == ["Because."])
        }
    #endif
}
