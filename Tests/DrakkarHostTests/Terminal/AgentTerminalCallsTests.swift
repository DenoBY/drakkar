import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct AgentTerminalCallsTests {
        private static let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        private let session = TerminalSessionID(rawValue: Self.pane)
        private let size = TerminalSize(cols: 49, rows: 40)

        private func connect(
            to host: InProcessHost,
            as peer: HostEngine.Peer,
            through watch: (any HostTransport) -> any HostTransport = { $0 }
        ) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "terminal", name: "Terminal"),
                    requiresExactBuild: true
                )
            )
            _ = try await client.connect(over: watch(await host.engine.connectInMemory(as: peer)))
            return client
        }

        private func start(on window: HostClient, agent kind: AgentKind = .claude) async throws {
            var agent = HostSuites.TerminalConformanceTests.agent(["claude"])
            agent.agent = kind
            agent.placement = AgentPlacement(agentID: Self.pane, workspace: nil)
            guard case .direct = try await window.call(.agentStart, agent) else {
                Issue.record("A Mac's agent.start gave a session.")
                return
            }
        }

        private func attachOnceTheEngineIsTold(on client: HostClient) async throws -> TerminalScreen {
            try #require(
                await eventuallyRead { try await TerminalScreen.attach(session, resume: nil, size: size, on: client) }
            )
        }

        @Test func agentsTerminalOpensToAClientWithoutTabsUntilTheAgentEnds() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            await #expect(throws: HostError.notFound) {
                try await TerminalScreen.attach(session, resume: nil, size: size, on: away)
            }
            try await start(on: window)
            let screen = try await attachOnceTheEngineIsTold(on: away)
            terminals.terminal.print("hello")
            #expect(await eventually { screen.text.contains("hello") })
            #expect(screen.gaps.isEmpty)
            let keyWithoutControl = "y"
            try screen.type(keyWithoutControl)
            await #expect(throws: HostError.refused(.notInControl)) {
                try await away.call(.terminalResize, TerminalResizeParams(sessionId: session, size: size))
            }
            await #expect(throws: HostError.notFound) {
                try await TerminalScreen.attach(session, resume: nil, size: size, on: window)
            }
            _ = try await window.call(
                .agentTurn,
                AgentTurnParams(agentID: Self.pane, fact: .exited(code: 0))
            )
            #expect(await eventually { screen.ended })
            #expect(terminals.terminal.acts.isEmpty)
            #expect(await eventually { terminals.terminal.copy?.isClosed == true })
        }

        @Test func clientThatGoesGivesTheTerminalBack() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            try await start(on: window)
            let screen = try await attachOnceTheEngineIsTold(on: away)
            await away.disconnect()
            #expect(await eventually { terminals.terminal.copy?.isClosed == true })
            withExtendedLifetime(screen) {}
        }

        @Test func controlGoesByItsNumberAndEveryFollowerHearsOfIt() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            let news = TerminalNews(window)
            #expect(await eventually { news.told == [[]] })
            try await start(on: window)
            #expect(await eventually { news.told.last?.map(\.sessionId) == [session] })
            _ = await host.engine.receiveHook(
                TestHooks.request("SessionStart", agent: Self.pane, session: Self.pane, #","source":"startup""#)
            )
            #expect(try await snapshot(of: .agents, by: away, as: [AgentRecord].self).map(\.terminal) == [session])

            let take = TerminalControlTakeParams(sessionId: session, size: size)
            let control = try await away.call(.terminalControlTake, take).control
            let screen = try await attachOnceTheEngineIsTold(on: away)
            try screen.type("early")
            try screen.type("a", under: control)
            #expect(await eventually { terminals.terminal.typed == "a" })
            let taken = AgentTerminalState(
                sessionId: session,
                agentID: Self.pane,
                controller: TerminalController(),
                control: control,
                size: size
            )
            #expect(await eventually { news.told.last == [taken] })
            #expect(try await snapshot(of: .terminals, by: away, as: [AgentTerminalState].self) == [taken])

            let wider = TerminalSize(cols: 60, rows: 40)
            _ = try await away.call(
                .terminalResize,
                TerminalResizeParams(sessionId: session, size: wider, control: control)
            )
            #expect(await eventually { news.told.last?.first?.size == wider })
            let given = try await window.call(.terminalControlTake, take).control
            #expect(terminals.terminal.holds == [size, wider, nil])
            #expect(await eventually { news.told.last?.first?.control == given && given > control })
            #expect(news.told.last?.first?.controller == nil)
            await #expect(throws: HostError.refused(.notInControl)) {
                let late = TerminalResizeParams(sessionId: session, size: size, control: control)
                _ = try await away.call(.terminalResize, late)
            }

            _ = try await window.call(.agentTurn, AgentTurnParams(agentID: Self.pane, fact: .exited(code: 0)))
            #expect(await eventually { news.told.last == [] })
            #expect(try await snapshot(of: .terminals, by: away, as: [AgentTerminalState].self).isEmpty)
            #expect(terminals.terminal.typed == "a")
        }

        @Test func historyComesOnTheNamedStreamOfTheOneWhoAsks() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            try await start(on: window)
            terminals.terminal.print("long ago")
            let screen = try await attachOnceTheEngineIsTold(on: away)
            #expect(await eventually { screen.snapshots == 1 })
            func ask(_ stream: UInt32, by client: HostClient) async throws {
                _ = try await client.call(
                    .terminalSnapshot,
                    TerminalSnapshotParams(sessionId: session, streamId: stream)
                )
            }
            await #expect(throws: HostError.notFound) { try await ask(screen.streamId + 1, by: away) }
            await #expect(throws: HostError.notFound) { try await ask(screen.streamId, by: window) }
            #expect(!screen.text.contains("long ago"))
            try await ask(screen.streamId, by: away)
            #expect(await eventually { screen.text.contains("long ago") })
            #expect(screen.gaps.isEmpty)
        }

        @Test func sizeIsToldBeforeTheOutputItIsFor() async throws {
            let terminals = PlayedAgentTerminals()
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                liveSessions: { AsyncStream { _ in } }
            )
            let wire = WatchedTransport.Frames()
            let window = try await connect(to: host, as: .window)
            let away = try await connect(to: host, as: .responder) { WatchedTransport($0, wire) }
            let news = TerminalNews(away)
            #expect(await eventually { news.told == [[]] })
            try await start(on: window)
            let screen = try await attachOnceTheEngineIsTold(on: away)
            #expect(await eventually { screen.snapshots == 1 })
            let taken = try await away.call(
                .terminalControlTake,
                TerminalControlTakeParams(sessionId: session, size: size)
            )
            #expect(taken.control > 0)
            #expect(await eventually { screen.snapshots == 2 })
            let order = wire.order
            for (epoch, told) in [(UInt32(1), FakeTerminal.windowSize), (2, size)] {
                let output = try #require(order.firstIndex(of: .output(epoch: epoch)))
                let news = try #require(order.firstIndex(of: .size(told)))
                #expect(news < output)
            }
        }

        @Test func deviceIsShownByTheKindItPairedAs() async throws {
            let mac = try await MacWithDevices()
            let paired = try await mac.pair(try mac.phone(kind: .iPad))
            let device = HostEngine.DeviceID(rawValue: paired.id)
            #expect(await mac.host.engine.deviceKind(of: .device(device)) == .iPad)
            #expect(await mac.host.engine.deviceKind(of: .device(HostEngine.DeviceID(rawValue: "gone"))) == nil)
            #expect(await mac.host.engine.deviceKind(of: .window) == nil)
        }

        @Test func keyFromAwayAnswersTheQuestionOrLeavesText() async throws {
            let (terminals, source) = (PlayedAgentTerminals(), FakeAskSource())
            let host = InProcessHost(
                platform: RecordingPlatform(terminals: terminals),
                agent: .fake.beside(FakeHostAdapter(asks: source)),
                liveSessions: { AsyncStream { _ in } }
            )
            let (window, away) = (
                try await connect(to: host, as: .window), try await connect(to: host, as: .responder)
            )
            func hook(_ moment: AgentUnderTest.Moment) async {
                _ = await host.engine.receiveHook(
                    AgentUnderTest.fake.request(moment, session: Self.pane, pane: Self.pane)
                )
            }
            func asks() async throws -> [PendingAsk] {
                try await snapshot(of: .pendingAsks, by: window, as: [PendingAsk].self)
            }
            try await start(on: window, agent: .fake)
            await hook(.sessionStarted)
            let screen = try await attachOnceTheEngineIsTold(on: away)
            let take = TerminalControlTakeParams(sessionId: session, size: size)
            let control = try await away.call(.terminalControlTake, take).control
            let plan = PendingAsk(
                agent: .fake,
                seat: AgentSeat(pane: Self.pane, session: Self.pane),
                closingKeys: [.enter, .digit(3)],
                receivedAt: Date(timeIntervalSince1970: 0),
                content: .plan(PendingAsk.Text("plan")),
                offers: [.startPlan]
            )
            let delivery = FakeAskDelivery()
            source.tell(plan, to: delivery)
            #expect(await eventually { try await asks().map(\.id) == [plan.id] })

            try screen.type("3")
            try screen.type("\u{1B}[B", under: control)
            #expect(await eventually { terminals.terminal.typed == "\u{1B}[B" })
            #expect(delivery.releases == 0)
            try screen.type("3", under: control)
            #expect(await eventually { delivery.releases == 1 })
            #expect(try await asks().isEmpty)
            await host.engine.waitForQueued()
            #expect(source.views.isEmpty)

            let left = AgentViewParams(agentID: Self.pane, hasUnsentText: true)
            for key in ["3", "a"] { try screen.type(key, under: control) }
            #expect(await eventually { terminals.terminal.typed.hasSuffix("33a") })
            #expect(await eventually { source.views.contains(left) })
            await hook(.prompt("3a"))
            let isLeft = await host.engine.isolated { $0.idleEnds.views.hasUnsentText(Self.pane) }
            #expect(!isLeft)
            let views = source.views.count
            await hook(.asksUser)
            try screen.type("1", under: control)
            #expect(await eventually { terminals.terminal.typed.hasSuffix("33a1") })
            await host.engine.waitForQueued()
            #expect(source.views.count == views)
        }

        private func snapshot<Value: Decodable>(
            of topic: EventTopic,
            by client: HostClient,
            as type: Value.Type
        ) async throws -> Value {
            var deliveries = await client.events([topic]).makeAsyncIterator()
            guard case .snapshot(_, let snapshots) = try await deliveries.next() else { throw HostError.internal }
            return try #require(snapshots.first?.payload).decode(type)
        }
    }

    private final class TerminalNews: Sendable {
        private let states = Mutex<[[AgentTerminalState]]>([])
        private let following = Mutex<Task<Void, Never>?>(nil)

        var told: [[AgentTerminalState]] { states.withLock { $0 } }

        init(_ client: HostClient) {
            let task = Task { [weak self] in
                for await delivery in client.follow([.terminals], afterLag: .fromSnapshots) {
                    self?.states.withLock { $0.append(Self.next(after: $0.last ?? [], delivery)) }
                }
            }
            following.withLock { $0 = task }
        }

        deinit { following.withLock { $0?.cancel() } }

        private static func next(after states: [AgentTerminalState], _ delivery: EventDelivery) -> [AgentTerminalState]
        {
            switch delivery {
            case .snapshot(_, let snapshots):
                return (try? snapshots.first?.payload.decode([AgentTerminalState].self)) ?? []
            case .event(let event):
                let others = states.filter { $0.sessionId.rawValue != event.key }
                if case .terminalChanged(let state) = event.body { return others + [state] }
                return others
            }
        }
    }

    private struct WatchedTransport: HostTransport {
        enum Seen: Hashable {
            case size(TerminalSize)
            case output(epoch: UInt32)
        }

        final class Frames: Sendable {
            private let state = Mutex((decoder: FrameDecoder(), seen: [Seen]()))

            var order: [Seen] { state.withLock { $0.seen } }

            func take(_ bytes: [UInt8]) {
                state.withLock { state in
                    state.decoder.append(bytes)
                    while let frame = try? state.decoder.next() {
                        if let seen = Self.read(frame) { state.seen.append(seen) }
                    }
                }
            }

            private static func read(_ frame: Frame) -> Seen? {
                switch frame {
                case .data(let chunk):
                    return .output(epoch: chunk.epoch)
                case .rpc(let json):
                    let event = try? RPCCoding.decode(RPCNotification<HostEvent>.self, from: json).params
                    guard case .terminalChanged(let state) = event?.body else { return nil }
                    return state.size.map(Seen.size)
                default:
                    return nil
                }
            }
        }

        let incoming: AsyncStream<[UInt8]>
        private let base: any HostTransport

        init(_ base: any HostTransport, _ frames: Frames) {
            self.base = base
            let received = base.incoming
            incoming = AsyncStream { continuation in
                let reading = Task {
                    for await bytes in received {
                        frames.take(bytes)
                        continuation.yield(bytes)
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in reading.cancel() }
            }
        }

        func send(_ bytes: [UInt8]) async throws(TransportClosed) { try await base.send(bytes) }

        func close() async { await base.close() }
    }
#endif
