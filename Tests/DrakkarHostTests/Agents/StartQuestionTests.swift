import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct StartQuestionTests {
        private static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        private static let item = UUID()

        private final class Start: Sendable {
            let terminals = PlayedAgentTerminals()
            let host: InProcessHost
            let window: HostClient

            init(
                agent: AgentUnderTest = .claude,
                grace: Duration = .milliseconds(30),
                promptGrace: Duration? = nil,
                withPrompt: Bool = false
            ) async throws {
                host = InProcessHost(
                    platform: RecordingPlatform(terminals: terminals),
                    agent: agent,
                    turnTimings: AgentTurnTimings(promptGrace: promptGrace, startGrace: grace),
                    liveSessions: { AsyncStream { _ in } }
                )
                window = try await host.client(as: .window)
                var start = HostSuites.TerminalConformanceTests.agent(["agent"])
                start.agent = agent.kind
                start.sessionID = pane
                start.withPrompt = withPrompt
                start.placement = AgentPlacement(agentID: pane, workspace: nil, inboxItem: item)
                _ = try await window.call(.agentStart, start)
            }

            var turn: AgentTurn? { get async { await host.engine.turn(ofAgent: pane) } }

            func asks() async -> Bool {
                await eventually { await self.turn?.startQuestion != nil }
            }

            func tell(_ moment: AgentUnderTest.Moment) async {
                _ = await host.engine.receiveHook(AgentUnderTest.claude.request(moment, session: pane, pane: pane))
            }

            func say(_ text: String) -> Task<Bool, any Error> {
                Task { [host] in
                    try await host.engine.say(text, to: pane, from: nil, isStarting: true)
                }
            }

            func waits() async -> Bool {
                await eventually { await self.host.engine.isolated { $0.agentActions.waiting } == 1 }
            }

            func exits() async throws {
                _ = try await window.call(.agentTurn, AgentTurnParams(agentID: pane, fact: .exited(code: 1)))
            }
        }

        @Test("Claude that runs and starts no session needs the user until its session starts")
        func asksUntilItsSessionStarts() async throws {
            let start = try await Start()
            #expect(await start.turn?.ownStatus == .working)
            #expect(await start.asks())
            #expect(await start.turn?.displayStatus == .needsYou)
            let notices = try await start.window.snapshot(of: .notices, as: NoticesPage.self).notices
            #expect(notices.map(\.kind) == [.needsYou] && notices.first?.ask != nil)

            await start.tell(.sessionStarted)
            let turn = try #require(await start.turn)
            #expect(turn.startQuestion == nil && turn.displayStatus == .idle && turn.ask == nil)
        }

        @Test("A client that comes while it asks finds it in the list, with its place, its terminal and the question")
        func listedBeforeItsFirstHook() async throws {
            let start = try await Start()
            #expect(await start.asks())
            let phone = try await start.host.client(as: .responder)
            let record = try #require(try await phone.snapshot(of: .agents, as: [AgentRecord].self).first)
            #expect(record.agentID == Self.pane && record.inboxItem == Self.item && record.isStarting == true)
            #expect(record.startQuestion != nil && record.terminal != nil)
        }

        @Test("A session that started, an agent that ended or one that tells its own questions asks nothing")
        func asksNothing() async throws {
            let started = try await Start(grace: .milliseconds(300), promptGrace: .seconds(60), withPrompt: true)
            await started.tell(.sessionStarted)
            let ended = try await Start(grace: .milliseconds(300))
            try await ended.exits()
            let ownTeller = try await Start(agent: .fake)
            try await Task.sleep(for: .milliseconds(600))
            #expect(await started.turn?.ownStatus == .working)
            #expect(await ended.turn?.ownStatus == .exited(code: 1))
            #expect(await ownTeller.turn?.ownStatus == .working)
        }

        @Test("A text that waits for the start is typed once, after the answer and never into the question")
        func textAfterYes() async throws {
            let start = try await Start()
            let said = start.say("Why so?")
            #expect(await start.asks())
            #expect(await start.waits())
            try await Task.sleep(for: .milliseconds(700))
            #expect(start.terminals.terminal.typed.isEmpty)

            await start.tell(.sessionStarted)
            #expect(try await said.value)
            #expect(start.terminals.terminal.typed == "\u{13}\u{1B}[200~Why so?\u{1B}[201~\r")
        }

        @Test("A message to an agent that asks at its start is refused: the user has to answer it first")
        func messageWhileItAsks() async throws {
            let start = try await Start()
            #expect(await start.asks())
            let phone = try await start.host.client(as: .responder)
            await #expect(throws: HostError.refused(.agentAsks)) {
                try await phone.call(.agentSay, AgentSayParams(agentID: Self.pane, text: "Now"))
            }
            #expect(start.terminals.terminal.typed.isEmpty)
        }

        @Test(
            "A message behind the text that waits for the start is refused once the agent asks; the order stays",
            arguments: [true, false]
        )
        func messageBehindTheStart(asksAlready: Bool) async throws {
            let start = try await Start(grace: .milliseconds(asksAlready ? 30 : 600))
            let first = start.say("Why so?")
            #expect(await start.waits())
            if asksAlready { #expect(await start.asks()) }
            let phone = try await start.host.client(as: .responder)
            await #expect(throws: HostError.refused(.agentAsks)) {
                try await phone.call(.agentSay, AgentSayParams(agentID: Self.pane, text: "Now"))
            }
            await #expect(throws: HostError.refused(.agentAsks)) {
                try await phone.call(.agentQueueSend, AgentQueueSendParams(agentID: Self.pane))
            }
            let last = start.say("And this?")
            try await Task.sleep(for: .milliseconds(100))
            #expect(start.terminals.terminal.typed.isEmpty)

            await start.tell(.sessionStarted)
            #expect(try await first.value)
            #expect(try await last.value)
            let typed = start.terminals.terminal.typed
            #expect(typed.hasPrefix("\u{13}\u{1B}[200~Why so?\u{1B}[201~\r") && !typed.contains("Now"))
            #expect(typed.contains("And this?"))
        }

        @Test("A text whose agent was refused its folder is told as not taken", arguments: [true, false])
        func textAfterNo(isForgotten: Bool) async throws {
            let start = try await Start()
            let said = start.say("Why so?")
            #expect(await start.asks())
            #expect(await start.waits())
            try await start.exits()
            if isForgotten { _ = try await start.window.call(.agentForget, AgentForgetParams(agentID: Self.pane)) }
            await #expect(throws: HostError.notFound) { try await said.value }
            #expect(start.terminals.terminal.typed.isEmpty)
        }

        @Test("With no window to tell it, the end of its terminal ends an agent that never started")
        func terminalEndsBeforeTheSession() async throws {
            let start = try await Start()
            let said = start.say("Why so?")
            #expect(await start.asks())
            start.host.engine.queueTerminalNews(.ended(TerminalSessionID(rawValue: Self.pane)))
            await #expect(throws: HostError.notFound) { try await said.value }
            #expect(await start.turn?.exit != nil)
            #expect(try await start.window.snapshot(of: .notices, as: NoticesPage.self).notices.isEmpty)
        }

        @Test("The end of the terminal of an earlier start is not the end of the next one, nor of a session that ran")
        func terminalOfAnotherStart() async throws {
            let start = try await Start(grace: .seconds(60))
            let launched = AgentTurnFact.launched(withPrompt: false, session: "next")
            _ = try await start.window.call(.agentTurn, AgentTurnParams(agentID: Self.pane, fact: launched))
            start.host.engine.queueTerminalNews(.ended(TerminalSessionID(rawValue: Self.pane)))
            await start.host.engine.waitForQueued()
            #expect(await start.turn?.exit == nil)

            let ran = try await Start(grace: .seconds(60))
            await ran.tell(.sessionStarted)
            ran.host.engine.queueTerminalNews(.ended(TerminalSessionID(rawValue: Self.pane)))
            await ran.host.engine.waitForQueued()
            #expect(await ran.turn?.exit == nil)
        }
    }
#endif
