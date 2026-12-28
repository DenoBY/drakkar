#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Observation
    import Testing

    @testable import DrakkarState

    @MainActor
    @Observable
    private final class FakeViewer: AgentViewer {
        var seen: Set<String> = []
        @ObservationIgnored var userIsAway = false

        func isInSight(agent agentID: String) -> Bool { seen.contains(agentID) }
    }

    private struct AskingMachine {
        let id: HostID
        let pane = UUID().uuidString
        let source = FakeAskSource()
        private let host: LocalHost
        private let engine: HostEngine
        let responder: HostClient
        let window: HostClient

        init(_ name: String, windowAs peer: HostEngine.Peer) async throws {
            id = HostID(rawValue: name)
            let hooks = EngineHookRelay()
            host = LocalHost.inProcess(hooks: hooks, agent: .fake.beside(FakeHostAdapter(asks: source)))
            engine = try #require(hooks.engine.withLock { $0 })
            responder = try await Self.connect(to: engine, as: .responder)
            window = try await Self.connect(to: engine, as: peer)
            _ = await engine.receiveHook(AgentUnderTest.fake.request(.sessionStarted, session: "s-1", pane: pane))
        }

        private static func connect(to engine: HostEngine, as peer: HostEngine.Peer) async throws -> HostClient {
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

        func hold(isHidden: Bool = true) async -> (ask: PendingAsk, delivery: FakeAskDelivery) {
            let ask = PendingAsk(
                agent: .fake,
                seat: AgentSeat(pane: pane, session: "s-1"),
                subagentID: "sub-1",
                isHiddenInTerminal: isHidden,
                receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                content: .permission(PendingAsk.Permission(tool: "Shell", subject: .command(PendingAsk.Text("ls")))),
                offers: [.allow, .deny]
            )
            let delivery = FakeAskDelivery()
            source.tell(ask, to: delivery)
            #expect(await eventually { (try? await responder.pendingAsk(ask.id)) != nil || delivery.releases == 1 })
            return (ask, delivery)
        }
    }

    @MainActor
    @Suite(.hangGuard)
    struct PendingAsksStoreTests {
        private let viewer = FakeViewer()
        private let input = Latch()

        private func store(over machines: AskingMachine...) -> PendingAsksStore {
            let store = PendingAsksStore(nextInput: { [input] in await input.wait() })
            store.viewer = viewer
            store.follow(Dictionary(uniqueKeysWithValues: machines.map { ($0.id, $0.window) }))
            return store
        }

        @Test(arguments: [HostEngine.Peer.window, .socket])
        func aHiddenQuestionGoesToItsTerminalOnceItsAgentIsSeen(peer: HostEngine.Peer) async throws {
            let (seen, other) = (
                try await AskingMachine("seen", windowAs: peer), try await AskingMachine("other", windowAs: peer)
            )
            let store = store(over: seen, other)
            let (first, second) = (await seen.hold(), await other.hold())
            #expect(await !eventually(looks: 20) { first.delivery.releases > 0 })
            viewer.seen = [seen.pane]
            #expect(await eventually { first.delivery.releases == 1 })
            #expect(first.delivery.answers.isEmpty)
            #expect(await !eventually(looks: 20) { second.delivery.releases > 0 })
            store.stop()
        }

        @Test func aQuestionAskedInSightGoesAtOnceAndOneTheTerminalShowsStays() async throws {
            let machine = try await AskingMachine("mac", windowAs: .window)
            viewer.seen = [machine.pane]
            let store = store(over: machine)
            let shown = await machine.hold(isHidden: false)
            let hidden = await machine.hold()
            #expect(await eventually { hidden.delivery.releases == 1 })
            #expect(shown.delivery.releases == 0)
            store.stop()
        }

        @Test func aQuestionInSightOfAUserWhoIsAwayWaitsForThem() async throws {
            let machine = try await AskingMachine("mac", windowAs: .window)
            viewer.seen = [machine.pane]
            viewer.userIsAway = true
            let store = store(over: machine)
            let held = await machine.hold()
            #expect(await !eventually(looks: 20) { held.delivery.releases > 0 })
            viewer.userIsAway = false
            input.open()
            #expect(await eventually { held.delivery.releases == 1 })
            store.stop()
        }
    }
#endif
