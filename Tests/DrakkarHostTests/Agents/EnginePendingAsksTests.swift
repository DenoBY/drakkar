import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

extension HostSuites.HostConformanceTests {
    @Test("A client of a server's socket answers no ask, whatever it says of itself", arguments: HostKind.allCases)
    func socketAnswersNoAsk(kind: HostKind) async throws {
        let host = try kind.start()
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .ios, id: "responder", name: "Responder"),
                capabilities: Capability.ofHost.union([Capability(rawValue: "responder")]),
                requiresExactBuild: false
            ),
            configuration: .linuxTests
        )
        try await client.connect(over: try await host.connect())
        let answer = PendingAskAnswerParams(id: UUID(), answer: .allow)
        switch kind {
        case .inProcess:
            // The window's own transport: its answer is taken, to an ask that is not there.
            #expect(try await client.call(.agentAnswerAsk, answer) == .agentGone)
        case .linuxStdio:
            await #expect(throws: HostError.unauthorized) { try await client.call(.agentAnswerAsk, answer) }
        }
        await client.disconnect()
    }
}

#if DEBUG
    @Suite(.hangGuard)
    struct EnginePendingAsksTests {
        private struct Stand {
            let pane = "pane-1"
            let session = "s-1"
            let source = FakeAskSource()
            let host: InProcessHost
            let window: HostClient
            let seen: AskLog

            init(hooks: FakeAskHookReader? = nil) async throws {
                let adapter = FakeHostAdapter(asks: source, askHooks: hooks)
                host = InProcessHost(
                    role: .server,
                    platform: RecordingPlatform(),
                    agent: .fake.beside(adapter),
                    liveSessions: { AsyncStream { _ in } }
                )
                window = try await Self.connect(to: host.engine, as: .window)
                seen = AskLog(window)
                let seen = seen
                #expect(await eventually { seen.isFollowing })
                await hook(.sessionStarted)
            }

            static func connect(to engine: HostEngine, as peer: HostEngine.Peer) async throws -> HostClient {
                let client = HostClient(
                    identity: HostClient.Identity(
                        build: engine.identity.build,
                        client: ClientInfo(kind: .mac, id: "asks", name: "Asks"),
                        requiresExactBuild: true
                    )
                )
                _ = try await client.connect(over: await engine.connectInMemory(as: peer))
                return client
            }

            func responder() async throws -> HostClient { try await Self.connect(to: host.engine, as: .responder) }

            func hook(_ moment: AgentUnderTest.Moment, session: String? = nil) async {
                let request = AgentUnderTest.fake.request(moment, session: session ?? self.session, pane: pane)
                _ = await host.engine.receiveHook(request)
            }

            func ask(_ command: String = "ls", at second: Double = 0) -> PendingAsk {
                PendingAsk(
                    agent: .fake,
                    seat: AgentSeat(pane: pane, session: session),
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000 + second),
                    content: .permission(
                        PendingAsk.Permission(tool: "Shell", subject: .command(PendingAsk.Text(command)))
                    ),
                    offers: [.allow, .deny]
                )
            }

            func plan(_ text: String) -> PendingAsk {
                var ask = ask()
                ask.content = .plan(PendingAsk.Text(text))
                ask.offers = [.startPlan, .changePlan]
                return ask
            }

            /// Tells the ask and waits until the clients see it.
            func tell(_ ask: PendingAsk, to delivery: FakeAskDelivery) async {
                source.tell(ask, to: delivery)
                #expect(await eventually { seen.appeared.contains { $0.id == ask.id } })
            }

            func call(_ client: HostClient, _ answer: PendingAskAnswer, to ask: PendingAsk) async throws(HostError)
                -> PendingAskOutcome
            {
                try await client.call(.agentAnswerAsk, PendingAskAnswerParams(id: ask.id, answer: answer))
            }

            func listed(by client: HostClient) async throws -> [PendingAsk] {
                var deliveries = await client.events([.pendingAsks]).makeAsyncIterator()
                guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
                return try #require(snapshots.first?.payload).decode([PendingAsk].self)
            }
        }

        private final class AskLog: Sendable {
            private let bodies = Mutex<[HostEventBody]>([])
            private let started = Mutex(false)
            private let following = Mutex<Task<Void, Never>?>(nil)

            init(_ client: HostClient) {
                let task = Task { [weak self] in
                    let deliveries = await client.events([.pendingAsks])
                    do {
                        for try await delivery in deliveries {
                            switch delivery {
                            case .snapshot: self?.started.withLock { $0 = true }
                            case .event(let event): self?.bodies.withLock { $0.append(event.body) }
                            }
                        }
                    } catch {
                        Issue.record("The topic ended: \(error)")
                    }
                }
                following.withLock { $0 = task }
            }

            deinit { following.withLock { $0?.cancel() } }

            var isFollowing: Bool { started.withLock { $0 } }
            var appeared: [PendingAsk] {
                bodies.withLock { $0.compactMap { if case .askAppeared(let ask) = $0 { ask } else { nil } } }
            }
            var closedCount: Int { ends.count }
            var ends: [PendingAskEnd?] {
                bodies.withLock { $0.compactMap { if case .askClosed(let end) = $0 { .some(end) } else { nil } } }
            }
        }

        @Test func firstOfTwoAnswersWins() async throws {
            let stand = try await Stand()
            let (first, second) = (try await stand.responder(), try await stand.responder())
            let (ask, delivery) = (stand.ask(), FakeAskDelivery(isHeld: true))
            await stand.tell(ask, to: delivery)
            async let one = stand.call(first, .allow, to: ask)
            #expect(await eventually { delivery.answers == [.allow] })
            async let two = stand.call(second, .deny, to: ask)
            #expect(await !eventually(looks: 20) { delivery.answers.count > 1 })
            delivery.gate.open()
            #expect(try await one == .accepted)
            #expect(try await two == .alreadyAnswered)
            #expect(try await stand.call(second, .allow, to: ask) == .alreadyAnswered)
            #expect(delivery.answers == [.allow])
            #expect(delivery.releases == 0)
            #expect(await eventually { stand.seen.ends == [PendingAskEnd(place: "Asks", answer: .allow)] })
        }

        @Test func answerTheAgentNeverGotSaysItIsGone() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery(takes: false))
            await stand.tell(ask, to: delivery)
            #expect(try await stand.call(responder, .allow, to: ask) == .agentGone)
            #expect(try await stand.call(responder, .allow, to: ask) == .agentGone)
            #expect(delivery.answers == [.allow])
            #expect(await eventually { stand.seen.ends == [nil] })
        }

        @Test func answerThatLostToTheTerminalSaysSo() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery(takes: false, isHeld: true))
            await stand.tell(ask, to: delivery)
            async let answer = stand.call(responder, .allow, to: ask)
            #expect(await eventually { delivery.answers == [.allow] })
            async let late = stand.call(stand.window, .deny, to: ask)
            stand.source.close(ask.id)
            #expect(await !eventually(looks: 20) { stand.seen.closedCount > 0 })
            delivery.gate.open()
            #expect(try await answer == .alreadyAnswered)
            #expect(try await late == .alreadyAnswered)
            #expect(await eventually { stand.seen.ends == [nil] })
        }

        @Test func agentThatGoesOnByAnAnswerBeforeItsDeliveryEndsWasAnsweredByItsSender() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery(isHeld: true))
            await stand.tell(ask, to: delivery)
            async let answer = stand.call(responder, .allow, to: ask)
            #expect(await eventually { delivery.answers == [.allow] })
            stand.source.close(ask.id)
            #expect(await !eventually(looks: 20) { stand.seen.closedCount > 0 })
            delivery.gate.open()
            #expect(try await answer == .accepted)
            #expect(await eventually { stand.seen.ends == [PendingAskEnd(place: "Asks", answer: .allow)] })
        }

        @Test(arguments: [true, false])
        func agentAnsweredElsewhereWorksBeforeItsNextEventButNotAfterADenial(isAllowed: Bool) async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            await stand.hook(.prompt("go on"))
            await stand.hook(.asksUser)
            let ask = stand.ask()
            await stand.tell(ask, to: FakeAskDelivery(goesOnInSilence: true))
            #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status == .needsYou)
            #expect(try await stand.call(responder, isAllowed ? .allow : .deny, to: ask) == .accepted)
            #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status == (isAllowed ? .working : .needsYou))
        }

        @Test func agentWithAnotherOpenAskStillNeedsTheUser() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            await stand.hook(.asksUser)
            let (first, second) = (stand.ask(), stand.ask("pwd"))
            for ask in [first, second] { await stand.tell(ask, to: FakeAskDelivery(goesOnInSilence: true)) }
            #expect(try await stand.call(responder, .allow, to: first) == .accepted)
            #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status == .needsYou)
            #expect(try await stand.call(responder, .allow, to: second) == .accepted)
            #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status == .working)
        }

        @Test func agentWhoseServerTellsItsStatusIsLeftToIt() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            await stand.hook(.asksUser)
            let ask = stand.ask()
            await stand.tell(ask, to: FakeAskDelivery())
            #expect(try await stand.call(responder, .allow, to: ask) == .accepted)
            #expect(await stand.host.engine.turn(ofAgent: stand.pane)?.status == .needsYou)
        }

        @Test func windowMayAnswerWhatAResponderHolds() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery())
            await stand.tell(ask, to: delivery)
            #expect(try await stand.call(stand.window, .deny, to: ask) == .accepted)
            await responder.disconnect()
        }

        @Test(arguments: [HostEngine.Peer.window, .socket])
        func nothingIsHeldForThoseWithTheTerminal(peer: HostEngine.Peer) async throws {
            let stand = try await Stand()
            let other = try await Stand.connect(to: stand.host.engine, as: peer)
            let delivery = FakeAskDelivery()
            stand.source.tell(stand.ask(), to: delivery)
            #expect(await eventually { delivery.releases == 1 })
            #expect(stand.source.answerable == [false])
            #expect(try await stand.listed(by: other).isEmpty)
            #expect(stand.seen.appeared.isEmpty)
        }

        @Test func lastResponderToLeaveLetsEverythingGo() async throws {
            let stand = try await Stand()
            let (first, second) = (try await stand.responder(), try await stand.responder())
            #expect(stand.source.answerable == [false, true])
            let (ask, delivery) = (stand.ask(), FakeAskDelivery())
            await stand.tell(ask, to: delivery)
            await first.disconnect()
            #expect(await eventually { await stand.host.engine.connectionCount == 2 })
            #expect(delivery.releases == 0)
            await second.disconnect()
            #expect(await eventually { delivery.releases == 1 })
            #expect(stand.source.answerable == [false, true, false])
            #expect(await eventually { stand.seen.closedCount == 1 })
            #expect(try await stand.listed(by: stand.window).isEmpty)
        }

        @Test func clientDoesNotNameItselfAResponder() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let ask = stand.ask(String(repeating: "echo\n", count: 1000))
            let delivery = FakeAskDelivery()
            await stand.tell(ask, to: delivery)

            let connection = FrameConnection(
                transport: await stand.host.engine.connectInMemory(as: .socket),
                role: .client,
                configuration: FrameConnection.Configuration()
            )
            await connection.start()
            var replies = connection.rpcMessages.makeAsyncIterator()
            // The responder's own connection, which every change it makes tells.
            let claims =
                #""client":{"kind":"ios","id":"asks","name":"Asks","peer":"responder"},"peer":"responder","#
                + #""holdsAsks":true,"capabilities":["pendingAsks","responder"],"#
                + #""connection":"\#(responder.connectionID.uuidString)""#
            func call(_ id: Int, _ method: String, _ params: String) async throws -> RPCEnvelope {
                let request = #"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":{\#(params)}}"#
                try connection.sendRPC(Array(request.utf8))
                return try RPCEnvelope(json: try #require(await replies.next()))
            }
            let handshake = try await call(1, "host.initialize", #""protocolVersion":1,"build":"b",\#(claims)"#)
            #expect(handshake == .success(id: RequestID(rawValue: 1)))
            let named = #""id":"\#(ask.id.uuidString)""#
            #expect(try await call(2, "agent.pendingAsk", named) == .success(id: RequestID(rawValue: 2)))
            let answer = try await call(3, "agent.answerAsk", named + #","answer":{"deny":{}}"#)
            guard case .failure(_, let error) = answer else {
                Issue.record("answered: \(answer)")
                return
            }
            #expect(error.hostError == .unauthorized)

            // Nor does its reading count as the responder's.
            await #expect(throws: HostError.refused(.askNotReadWhole)) {
                try await stand.call(responder, .allow, to: ask)
            }
            await responder.disconnect()
            #expect(await eventually { delivery.releases == 1 })
            #expect(stand.source.answerable == [false, true, false])
            #expect(delivery.answers.isEmpty)
            await connection.close()
        }

        @Test func cutAskIsApprovedOnlyByWhoReadItWhole() async throws {
            let stand = try await Stand()
            let (reader, other) = (try await stand.responder(), try await stand.responder())
            let long = String(repeating: "step\n", count: 1000)
            let approvals: [(PendingAsk, PendingAskAnswer)] = [
                (stand.ask(long), .allow), (stand.plan(long), .startPlan(mode: nil)),
            ]
            for (ask, approval) in approvals {
                let delivery = FakeAskDelivery()
                await stand.tell(ask, to: delivery)
                #expect(stand.seen.appeared.last?.isCut == true)
                await #expect(throws: HostError.refused(.askNotReadWhole)) {
                    try await stand.call(reader, approval, to: ask)
                }
                #expect(try await reader.pendingAsk(ask.id) == ask)
                await #expect(throws: HostError.refused(.askNotReadWhole)) {
                    try await stand.call(other, approval, to: ask)
                }
                #expect(delivery.answers.isEmpty)
                #expect(try await stand.call(reader, approval, to: ask) == .accepted)
            }
            let (denied, delivery) = (stand.ask(long), FakeAskDelivery())
            await stand.tell(denied, to: delivery)
            #expect(try await stand.call(other, .deny, to: denied) == .accepted)
        }

        @Test func answerTheAskDoesNotTakeIsRefused() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery())
            await stand.tell(ask, to: delivery)
            await #expect(throws: HostError.refused(.answerNotTaken)) {
                try await stand.call(responder, .startPlan(mode: nil), to: ask)
            }
            #expect(delivery.answers.isEmpty)
            #expect(try await stand.call(responder, .allow, to: ask) == .accepted)
        }

        @Test func asksOfOneAgentLiveSideBySide() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let asks = (0..<3).map { stand.ask("make \($0)", at: Double($0)) }
            let deliveries = asks.map { _ in FakeAskDelivery() }
            for (ask, delivery) in zip(asks, deliveries).reversed() { await stand.tell(ask, to: delivery) }
            #expect(try await stand.listed(by: responder) == asks)
            #expect(try await stand.call(responder, .deny, to: asks[1]) == .accepted)
            let socket = try await Stand.connect(to: stand.host.engine, as: .socket)
            #expect(try await stand.listed(by: socket) == [asks[0], asks[2]])
            #expect(deliveries.map(\.answers) == [[], [.deny], []])
            #expect(deliveries.map(\.releases) == [0, 0, 0])
        }

        enum End: CaseIterable, Sendable {
            case paneClosed, exited, sessionEnded, sessionChanged, closedBySource, returned

            var outcome: PendingAskOutcome {
                switch self {
                case .paneClosed, .exited, .sessionEnded, .sessionChanged: .agentGone
                case .closedBySource, .returned: .alreadyAnswered
                }
            }
        }

        @Test(arguments: End.allCases)
        func askEndsWithWhatItWaitedIn(_ end: End) async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery())
            await stand.tell(ask, to: delivery)
            switch end {
            case .paneClosed:
                _ = try await stand.window.call(.agentForget, AgentForgetParams(agentID: stand.pane))
            case .exited:
                _ = try await stand.window.call(
                    .agentTurn,
                    AgentTurnParams(agentID: stand.pane, fact: .exited(code: 0))
                )
            case .sessionEnded:
                await stand.hook(.sessionEnded)
            case .sessionChanged:
                let launch = AgentTurnFact.launched(withPrompt: false, session: "s-2")
                _ = try await stand.window.call(.agentTurn, AgentTurnParams(agentID: stand.pane, fact: launch))
            case .closedBySource:
                stand.source.close(ask.id)
            case .returned:
                let socket = try await Stand.connect(to: stand.host.engine, as: .socket)
                _ = try await socket.call(.agentReturnAsk, PendingAskParams(id: ask.id))
            }
            #expect(await eventually { stand.seen.closedCount == 1 })
            #expect(delivery.releases == 1)
            #expect(try await stand.call(responder, .allow, to: ask) == end.outcome)
            await #expect(throws: HostError.notFound) { try await responder.pendingAsk(ask.id) }
            #expect(delivery.answers.isEmpty)
        }

        @Test func workOfTheAgentKeepsItsAsk() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery())
            await stand.tell(ask, to: delivery)
            await stand.hook(.prompt("go on"))
            await stand.hook(.turnEnded("Done."))
            #expect(delivery.releases == 0)
            #expect(try await stand.call(responder, .allow, to: ask) == .accepted)
        }

        @Test func askOfNoOpenAgentIsLeftToItsTerminal() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            for seat in [AgentSeat(pane: "pane-2"), AgentSeat(pane: stand.pane, session: "forked")] {
                var ask = stand.ask()
                ask.seat = seat
                let delivery = FakeAskDelivery()
                stand.source.tell(ask, to: delivery)
                #expect(await eventually { delivery.releases == 1 })
            }
            #expect(try await stand.listed(by: responder).isEmpty)
        }

        @Test func askClosedBeforeItAppearsDoesNotAppear() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            let (ask, delivery) = (stand.ask(), FakeAskDelivery())
            stand.source.close(ask.id)
            stand.source.tell(ask, to: delivery)
            #expect(await eventually { delivery.releases == 1 })
            #expect(try await stand.listed(by: responder).isEmpty)
        }

        @Test func longListFitsAFrameAndIsApprovedOnlyRead() async throws {
            let stand = try await Stand()
            let command = String(repeating: "x", count: 15_000)
            let asks = (0..<EnginePendingAsks.limit).map { stand.ask(command, at: Double($0)) }
            let holder = try await stand.responder()
            for ask in asks { await stand.tell(ask, to: FakeAskDelivery()) }
            #expect(!stand.seen.appeared.contains { $0.isCut })
            let responder = try await stand.responder()
            let listed = try await stand.listed(by: responder)
            #expect(listed.map(\.id) == asks.map(\.id))
            #expect(listed.allSatisfy { $0.isCut })
            await #expect(throws: HostError.refused(.askNotReadWhole)) {
                try await stand.call(responder, .allow, to: asks[0])
            }
            _ = try await responder.pendingAsk(asks[0].id)
            #expect(try await stand.call(responder, .allow, to: asks[0]) == .accepted)
            await holder.disconnect()
        }

        @Test func askOverTheLimitIsLeftToItsTerminal() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            for index in 0..<EnginePendingAsks.limit {
                await stand.tell(stand.ask(at: Double(index)), to: FakeAskDelivery())
            }
            let delivery = FakeAskDelivery()
            stand.source.tell(stand.ask(), to: delivery)
            #expect(await eventually { delivery.releases == 1 })
            await responder.disconnect()
        }

        @Test func responderIsAskedForNothingOfAWindow() async throws {
            let stand = try await Stand()
            let responder = try await stand.responder()
            _ = try await stand.listed(by: responder)
            var deliveries = await responder.events([.workspaces]).makeAsyncIterator()
            _ = try await deliveries.next()
            #expect(await stand.host.engine.subscribers(of: .workspaces).isEmpty)
            #expect(await stand.host.engine.subscribers(of: .pendingAsks) == [stand.window.connectionID.uuidString])
        }

        // MARK: - Hooks

        private static func heldAsk() -> PendingAsk {
            PendingAsk(
                agent: .fake,
                seat: AgentSeat(pane: "pane-1", session: "s-1"),
                receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                content: .plan(PendingAsk.Text("1. Do it")),
                offers: [.startPlan]
            )
        }

        private func held(on stand: Stand) -> Task<HookAnswer, Never> {
            let request = HookRequest(route: .hook, agent: .fake, agentID: stand.pane, body: [])
            let engine = stand.host.engine
            return Task { await EnginePendingAsks.hookAnswer(to: request, receivedAt: Date(), from: engine) }
        }

        @Test(arguments: [true, false])
        func hookGetsTheAnswerAndTellsWhetherItWasWritten(isWritten: Bool) async throws {
            let ask = Self.heldAsk()
            let stand = try await Stand(hooks: FakeAskHookReader(ask))
            let responder = try await stand.responder()
            let hook = held(on: stand)
            #expect(await eventually { stand.seen.appeared == [ask] })
            async let outcome = stand.call(responder, .startPlan(mode: nil), to: ask)
            let answer = await hook.value
            #expect(answer == .json(Array("startPlan".utf8)))
            #expect(stand.seen.closedCount == 0)
            answer.settle?(isWritten)
            #expect(try await outcome == (isWritten ? .accepted : .agentGone))
        }

        @Test func hookIsNotHeldWithoutAResponder() async throws {
            let reader = FakeAskHookReader(Self.heldAsk())
            let stand = try await Stand(hooks: reader)
            #expect(await held(on: stand).value == .empty)
            #expect(reader.readCount == 0)

            let responder = try await stand.responder()
            let hook = held(on: stand)
            #expect(await eventually { stand.seen.appeared.count == 1 })
            await responder.disconnect()
            #expect(await hook.value == .empty)
        }

        @Test func hookEndsWithItsCallerOrOnceTheAgentWentPast() async throws {
            let ask = Self.heldAsk()
            let reader = FakeAskHookReader(ask)
            let stand = try await Stand(hooks: reader)
            let responder = try await stand.responder()
            let gone = held(on: stand)
            #expect(await eventually { stand.seen.appeared.count == 1 })
            gone.cancel()
            #expect(await gone.value == .empty)
            #expect(await eventually { stand.seen.closedCount == 1 })
            #expect(try await stand.call(responder, .startPlan(mode: nil), to: ask) == .agentGone)
        }

        @Test func hookPastWhichTheAgentWentWhileItWasReadIsNotHeld() async throws {
            let ask = Self.heldAsk()
            let reader = FakeAskHookReader(ask)
            let stand = try await Stand(hooks: reader)
            let responder = try await stand.responder()
            reader.gate.close()
            let hook = held(on: stand)
            #expect(await eventually { reader.readCount == 1 })
            reader.close(ask.id)
            #expect(
                await eventually {
                    try await stand.call(responder, .startPlan(mode: nil), to: ask) == .alreadyAnswered
                }
            )
            reader.gate.open()
            #expect(await hook.value == .empty)
            #expect(stand.seen.appeared.isEmpty)
        }
    }
#endif
