import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct AgentActionsTests {
        private static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        private static let escape = "\u{1B}"

        private actor RefusedCount {
            private(set) var count = 0
            func add() { count += 1 }
        }

        private static func prompted(_ text: String) -> String { "\u{13}\u{1B}[200~\(text)\u{1B}[201~\r" }

        private final class Seat: Sendable {
            let terminals = PlayedAgentTerminals()
            let source = FakeAskSource()
            let inbox = FakeInbox()
            let clock = HandClock()
            let agent: AgentUnderTest
            let host: InProcessHost
            let window: HostClient
            let away: HostClient

            init(_ agent: AgentUnderTest) async throws {
                self.agent = agent
                var timings = AgentTurnTimings()
                timings.instant = { [clock] in clock.now }
                host = InProcessHost(
                    platform: RecordingPlatform(terminals: terminals),
                    agent: agent.kind == .fake
                        ? .fake.beside(FakeHostAdapter(inbox: inbox, asks: source)) : agent,
                    turnTimings: timings,
                    liveSessions: { AsyncStream { _ in } }
                )
                window = try await host.client(as: .window)
                away = try await host.client(as: .responder)
                try await window.startAgent(agent.kind, in: pane)
                await tell(.sessionStarted)
                await host.engine.waitForQueued()
            }

            func tell(_ moment: AgentUnderTest.Moment) async {
                _ = await host.engine.receiveHook(agent.request(moment, session: pane, pane: pane))
            }

            func say(_ text: String, to agentID: String = pane) async throws -> Bool {
                try await away.call(.agentSay, AgentSayParams(agentID: agentID, text: text)).isTaken
            }

            func sendNow(_ agentID: String = pane) async throws -> Bool {
                try await away.call(.agentQueueSend, AgentQueueSendParams(agentID: agentID)).isSent
            }

            func interrupt(
                _ agentID: String = pane,
                sendsQueue: Bool? = nil,
                from client: HostClient? = nil
            ) async throws -> Bool {
                let params = AgentInterruptParams(agentID: agentID, sendsQueue: sendsQueue)
                return try await (client ?? away).call(.agentInterrupt, params).wasWorking
            }

            func sendWaiting(_ text: String, sendsQueue: Bool?) async throws {
                await tell(.prompt("Go"))
                #expect(try await say(text))
                #expect(try await interrupt(sendsQueue: sendsQueue))
                await tell(.prompt(text))
                await host.engine.waitForQueued()
            }

            var escapes: Int { typed.components(separatedBy: escape).filter { !$0.hasPrefix("[") }.count - 1 }

            var typed: String { terminals.terminal.typed }

            func ask(_ delivery: FakeAskDelivery = FakeAskDelivery()) async throws -> PendingAsk.ID {
                let plan = PendingAsk(
                    agent: .fake,
                    seat: AgentSeat(pane: pane, session: pane),
                    closingKeys: [.escape],
                    receivedAt: Date(timeIntervalSince1970: 0),
                    content: .plan(PendingAsk.Text("plan")),
                    offers: [.startPlan]
                )
                source.tell(plan, to: delivery)
                #expect(
                    await eventually {
                        try await self.window.snapshot(of: .pendingAsks, as: [PendingAsk].self).map(\.id) == [plan.id]
                    }
                )
                return plan.id
            }
        }

        @Test func claudeGetsAMessageAsAPasteAndReturnWhateverItsTurnDoes() async throws {
            let seat = try await Seat(.claude)
            #expect(try await seat.say("Fix\nit"))
            #expect(seat.typed == Self.prompted("Fix\nit"))
            await seat.tell(.prompt("Fix\nit"))
            async let first = seat.say("one")
            async let second = seat.say("two")
            #expect(try await [first, second] == [true, true])
            let two = seat.typed.dropFirst(Self.prompted("Fix\nit").count)
            let either = [["one", "two"], ["two", "one"]].map { $0.map(Self.prompted).joined() }
            #expect(either.contains(String(two)))
            #expect(try await !seat.say(" \n"))
        }

        @Test func anAgentWithItsOwnQueueIsTypedNothing() async throws {
            let seat = try await Seat(.fake)
            #expect(try await seat.say("Fix it"))
            #expect(seat.inbox.texts(of: Self.pane) == ["Fix it"])
            #expect(seat.typed.isEmpty)
        }

        @Test func theQueueIsSentInTheLineOfTheMessagesAndNotWhileTheAgentAsks() async throws {
            let seat = try await Seat(.fake)
            await seat.tell(.prompt("Go"))
            #expect(try await seat.say("one"))
            #expect(try await seat.sendNow())
            #expect(seat.inbox.texts(of: Self.pane) == ["one", "now"] && seat.typed.isEmpty)
            await #expect(throws: HostError.notFound) { try await seat.sendNow("gone") }
            _ = try await seat.ask()
            await #expect(throws: HostError.refused(.agentAsks)) { try await seat.sendNow() }
            #expect(seat.inbox.texts(of: Self.pane).count == 2)

            let claude = try await Seat(.claude)
            await #expect(throws: HostError.refused(.notOnThisMachine)) { try await claude.sendNow() }
            #expect(claude.typed.isEmpty)
        }

        @Test func aMessageNeverAnswersWhatTheAgentAsks() async throws {
            let seat = try await Seat(.claude)
            await seat.tell(.prompt("Go"))
            await seat.tell(.asksUser)
            await #expect(throws: HostError.refused(.agentAsks)) { try await seat.say("1") }
            #expect(seat.typed.isEmpty)

            let own = try await Seat(.fake)
            _ = try await own.ask()
            await #expect(throws: HostError.refused(.agentAsks)) { try await own.say("1") }
            #expect(own.inbox.texts(of: Self.pane).isEmpty)
        }

        @Test func aQuestionThatOpensWhileAMessageIsPastedGetsNoReturn() async throws {
            let seat = try await Seat(.claude)
            await seat.tell(.prompt("Go"))
            let engine = seat.host.engine
            let type: AgentTyping = { bytes in
                let isTyped = await engine.isolated { $0.agentActions.type(bytes, toAgent: Self.pane, on: $0) }
                if bytes.count > 1 { await seat.tell(.asksUser) }
                return isTyped
            }
            let recipient = AgentRecipient(seat: AgentSeat(pane: Self.pane, session: Self.pane), type: type)
            let courier = try #require(await engine.isolated { $0.adapters[.claude]?.courier(to: recipient) })
            #expect(await !courier("yes"))
            #expect(seat.typed == String(Self.prompted("yes").dropLast()))
        }

        @Test func theKeysInAMessageAreNotPressed() async throws {
            let seat = try await Seat(.claude)
            #expect(try await seat.say("a\u{1B}[201~\rb\u{3}\u{4}\u{0}\u{9B}c"))
            #expect(seat.typed == Self.prompted("a[201~\nbc"))
            #expect(try await !seat.say("\u{1B}\r\u{3}"))
            #expect(seat.typed == Self.prompted("a[201~\nbc"))
        }

        @Test func aDeviceSaysOnlyAsMuchAsAnAgentTakes() async throws {
            let seat = try await Seat(.fake)
            let phone = try await seat.host.client(as: .device(HostEngine.DeviceID(rawValue: "one")))
            let most = String(repeating: "я", count: DeviceRights.longestText / 2)
            let said = AgentSayParams(agentID: Self.pane, text: most)
            #expect(try await phone.call(.agentSay, said).isTaken)
            let over = AgentSayParams(agentID: Self.pane, text: most + "!")
            await #expect(throws: HostError.refused(.tooLarge)) { try await phone.call(.agentSay, over) }
            #expect(seat.inbox.texts(of: Self.pane) == [most])
        }

        @Test func aMessageAfterADenialWaitsUntilTheAgentRests() async throws {
            let seat = try await Seat(.fake)
            await seat.tell(.prompt("Go"))
            await seat.tell(.asksUser)
            let ask = try await seat.ask()
            let answer = PendingAskAnswerParams(id: ask, answer: .startPlan(mode: nil))
            #expect(try await seat.away.call(.agentAnswerAsk, answer) == .accepted)
            async let isTaken = seat.say("Do that instead")
            #expect(await eventually { await seat.host.engine.isolated { $0.agentActions.waiting } == 1 })
            #expect(seat.inbox.texts(of: Self.pane).isEmpty)
            await seat.tell(.turnEnded("Ok"))
            #expect(try await isTaken)
            #expect(seat.inbox.texts(of: Self.pane) == ["Do that instead"])
        }

        @Test func aRemovedDevicesWaitingMessagesAreNotDelivered() async throws {
            let seat = try await Seat(.fake)
            let device = HostEngine.DeviceID(rawValue: "one")
            let phone = try await seat.host.client(as: .device(device))
            await seat.tell(.prompt("Go"))
            await seat.tell(.asksUser)
            let answer = PendingAskAnswerParams(id: try await seat.ask(), answer: .startPlan(mode: nil))
            #expect(try await phone.call(.agentAnswerAsk, answer) == .accepted)
            let refused = RefusedCount()
            let said = (0...DeviceRights.mostMessages).map { number in
                Task {
                    do throws(HostError) {
                        _ = try await phone.call(.agentSay, AgentSayParams(agentID: Self.pane, text: "\(number)"))
                    } catch .refused(.tooMuchAtOnce) {
                        await refused.add()
                    } catch {}
                }
            }
            #expect(await eventually { await refused.count == 1 })
            #expect(await eventually { await seat.host.engine.isolated { $0.agentActions.waiting } == 1 })
            await seat.host.engine.disconnect(device)
            #expect(await eventually { await seat.host.engine.isolated { $0.agentActions.waiting } == 0 })
            await seat.tell(.turnEnded("Ok"))
            #expect(try await seat.say("Mine"))
            #expect(seat.inbox.texts(of: Self.pane) == ["Mine"])
            for call in said { call.cancel() }
        }

        @Test func anAgentThatIsNotThereIsNotFound() async throws {
            let seat = try await Seat(.claude)
            await #expect(throws: HostError.notFound) { try await seat.say("x", to: "gone") }
            await #expect(throws: HostError.notFound) { try await seat.interrupt("gone") }
            _ = try await seat.window.call(.agentTurn, AgentTurnParams(agentID: Self.pane, fact: .exited(code: 0)))
            await #expect(throws: HostError.notFound) { try await seat.say("x") }
            #expect(seat.typed.isEmpty)
        }

        @Test func aTurnIsStoppedByEscapeOnlyWhileItRuns() async throws {
            let seat = try await Seat(.claude)
            #expect(try await !seat.interrupt())
            #expect(seat.typed.isEmpty)
            await seat.tell(.prompt("Go"))
            #expect(try await seat.interrupt())
            #expect(seat.typed == Self.escape)
        }

        @Test(arguments: [true, nil])
        func aSecondSendNowLeavesTheWorkOnTheMessage(sendsQueue: Bool?) async throws {
            let seat = try await Seat(.claude)
            let other = try await seat.host.client(as: .responder)
            try await seat.sendWaiting("one", sendsQueue: sendsQueue)
            #expect(try await seat.interrupt(sendsQueue: sendsQueue, from: other))
            #expect(seat.escapes == 1)
            #expect(try await seat.say("two"))
            #expect(try await seat.interrupt(sendsQueue: sendsQueue, from: other))
            #expect(seat.escapes == 2)
        }

        @Test func aRetryOfSendNowIsHeldBackForAWhile() async throws {
            let seat = try await Seat(.claude)
            try await seat.sendWaiting("one", sendsQueue: true)
            seat.clock.advance(by: .seconds(29))
            #expect(try await seat.interrupt(sendsQueue: true))
            #expect(seat.escapes == 1)
            seat.clock.advance(by: .seconds(1))
            #expect(try await seat.interrupt(sendsQueue: true))
            #expect(seat.escapes == 2)
        }

        @Test func aRepeatOnAnotherLineBeforeTheNextTurnIsHeldBackOnce() async throws {
            let seat = try await Seat(.claude)
            let other = try await seat.host.client(as: .responder)
            await seat.tell(.prompt("Go"))
            #expect(try await seat.say("one"))
            #expect(try await seat.interrupt())
            seat.clock.advance(by: .seconds(29))
            #expect(try await seat.interrupt(from: other))
            #expect(seat.escapes == 1)
            #expect(try await seat.interrupt(from: other))
            #expect(seat.escapes == 2)
        }

        @Test func aStopAfterSendNowStopsTheWorkOnTheMessage() async throws {
            let seat = try await Seat(.claude)
            let other = try await seat.host.client(as: .responder)
            try await seat.sendWaiting("one", sendsQueue: true)
            #expect(try await seat.interrupt(sendsQueue: false, from: other))
            #expect(seat.escapes == 2)

            let older = try await Seat(.claude)
            try await older.sendWaiting("one", sendsQueue: nil)
            #expect(try await older.interrupt())
            #expect(older.escapes == 2)

            let back = try await Seat(.claude)
            let newLine = try await back.host.client(as: .responder)
            try await back.sendWaiting("one", sendsQueue: nil)
            back.clock.advance(by: .seconds(3))
            #expect(try await back.interrupt(from: newLine))
            #expect(back.escapes == 2)
        }

        @Test func whatComesFromTheMacAfterSendNowLetsTheNextOneGo() async throws {
            let handed = try await Seat(.claude)
            try await handed.sendWaiting("one", sendsQueue: true)
            let params = AgentHandParams(agentID: Self.pane, text: "From the Mac")
            #expect(try await handed.window.call(.agentHand, params).isTaken)
            #expect(try await handed.interrupt(sendsQueue: true))
            #expect(handed.escapes == 2)

            let typed = try await Seat(.claude)
            try await typed.sendWaiting("one", sendsQueue: true)
            let view = AgentViewParams(agentID: Self.pane, isInSight: true, hasUnsentText: true)
            _ = try await typed.window.call(.agentView, view)
            await typed.host.engine.waitForQueued()
            #expect(try await typed.interrupt(sendsQueue: true))
            #expect(typed.escapes == 2)

            let pressed = try await Seat(.claude)
            try await pressed.sendWaiting("one", sendsQueue: true)
            await pressed.host.engine.isolated { $0.pressed([.text], ofAgent: Self.pane) }
            #expect(try await pressed.interrupt(sendsQueue: true))
            #expect(pressed.escapes == 2)
        }

        @Test func aStopWithNothingWaitingHoldsNoLaterStopBack() async throws {
            let seat = try await Seat(.claude)
            let other = try await seat.host.client(as: .responder)
            await seat.tell(.prompt("Go"))
            #expect(try await seat.interrupt())
            await seat.tell(.prompt("Again"))
            #expect(try await seat.interrupt(from: other))
            #expect(seat.escapes == 2)
        }

        @Test func stoppingAnAgentThatAsksClosesItsQuestionAsItsTerminalDoes() async throws {
            let seat = try await Seat(.fake)
            let delivery = FakeAskDelivery()
            _ = try await seat.ask(delivery)
            #expect(try await seat.interrupt())
            #expect(seat.typed == Self.escape && delivery.releases == 1)
        }
    }
#endif
