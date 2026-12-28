#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarState

    @MainActor
    @Suite(.hangGuard)
    struct AgentTypingTests {
        private struct Typed {
            let harness: Harness
            let source = FakeAskSource()
            let pane: PaneModel

            init() async throws {
                harness = Harness(agent: .claude.beside(FakeHostAdapter(asks: source)))
                let project = await harness.open()
                let pane = try #require(project.tabState.newTab(.claude).agentPane)
                self.pane = pane
                try #require(await eventually { pane.command != nil })
                await hook(.sessionStart)
            }

            var typing: AgentRuns { harness.store.agentRuns }
            /// The changes the host was told; a new connection tells the same view once more.
            var told: [Bool] {
                source.views.filter { $0.agentID == pane.agentID }.map(\.hasUnsentText).reduce(into: []) {
                    if $0.last != $1 { $0.append($1) }
                }
            }

            func hook(_ name: ClaudeHookEvent.Name) async {
                harness.store.handle(ClaudeHookEvent(name: name, sessionID: pane.hookSession, agentID: pane.agentID))
                await harness.noticesTold()
            }
        }

        @Test func theHostHearsOfATextLeftInATabOnceUntilItIsSent() async throws {
            let tab = try await Typed()
            for _ in 0..<3 { tab.typing.textEntered(in: tab.pane) }
            #expect(await eventually { tab.told == [true] })
            await tab.hook(.userPromptSubmit)
            #expect(await eventually { tab.told == [true, false] })
            tab.typing.pressed(.enter, in: tab.pane)
            tab.typing.pressed(.digit(1), in: tab.pane)
            #expect(await eventually { tab.told == [true, false, true] })
        }

        @Test func aKeyThatAnswersAPlanIsNoText() async throws {
            let tab = try await Typed()
            await tab.hook(.userPromptSubmit)
            await tab.hook(.stop)
            let ask = PendingAsk(
                agent: .claude,
                seat: AgentSeat(pane: tab.pane.agentID, session: tab.pane.hookSession),
                closingKeys: [.digit(3)],
                receivedAt: Date(),
                content: .plan(PendingAsk.Text("# Do it")),
                offers: [.startPlan]
            )
            let engine = try #require(tab.harness.hooks.engine.withLock { $0 })
            let responder = HostClient(
                identity: HostClient.Identity(
                    build: tab.harness.thisMac.build,
                    client: ClientInfo(kind: .ios, id: "phone", name: "Phone"),
                    requiresExactBuild: true
                )
            )
            _ = try await responder.connect(over: await engine.connectInMemory(as: .responder))
            let delivery = FakeAskDelivery()
            tab.source.tell(ask, to: delivery)
            let asks = tab.typing.hostNotices.asks
            #expect(await eventually { asks.closingKeys(ofAgent: tab.pane.agentID) == [.digit(3)] })
            tab.typing.pressed(.digit(3), in: tab.pane)
            #expect(await eventually { delivery.releases == 1 })
            #expect(!tab.pane.hasUnsentText && tab.told.isEmpty)
        }
    }
#endif
