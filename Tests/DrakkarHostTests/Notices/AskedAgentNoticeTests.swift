#if DEBUG
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost

    @Suite(.hangGuard)
    struct AskedAgentNoticeTests {
        private struct Stand {
            let pane = "pane-1"
            let session = "11111111-1111-4111-8111-111111111111"
            let source = FakeAskSource()
            let host: InProcessHost
            let responder: HostClient?
            private let registry = AsyncStream<[AgentPresence]>.makeStream()

            init(isAnswered: Bool = true) async throws {
                host = InProcessHost(
                    role: .server,
                    platform: RecordingPlatform(),
                    agent: .claude.beside(FakeHostAdapter(asks: source)),
                    liveSessions: { [updates = registry.stream] in updates }
                )
                if isAnswered {
                    let client = HostClient(
                        identity: HostClient.Identity(
                            build: host.engine.identity.build,
                            client: ClientInfo(kind: .ios, id: "phone", name: "Phone"),
                            requiresExactBuild: true
                        )
                    )
                    _ = try await client.connect(over: await host.engine.connectInMemory(as: .responder))
                    responder = client
                } else {
                    responder = nil
                }
                await hook("SessionStart", #","source":"startup""#)
                await hook("UserPromptSubmit", #","prompt":"go""#)
            }

            func hook(_ name: String, _ extra: String = "") async {
                _ = await host.engine.receiveHook(TestHooks.request(name, agent: pane, session: session, extra))
            }

            func register(_ status: AgentPresence.Status) {
                registry.continuation.yield([
                    AgentPresence(pid: 1, sessionID: session, status: status, statusUpdatedAt: .now)
                ])
            }

            func question(of subagent: String?) async {
                let asker = subagent.map { #","agent_id":"\#($0)","agent_type":"general-purpose""# } ?? ""
                await hook("PermissionRequest", asker + #","tool_name":"Bash","tool_input":{"command":"make"}"#)
            }

            func hold(of subagent: String?, takes: Bool = true) async -> PendingAsk {
                let command = PendingAsk.Subject.command(PendingAsk.Text("make"))
                let ask = PendingAsk(
                    agent: .claude,
                    seat: AgentSeat(pane: pane, session: session),
                    subagentID: subagent,
                    isHiddenInTerminal: subagent != nil,
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    content: .permission(PendingAsk.Permission(tool: "Bash", subject: command)),
                    offers: [.allow, .deny]
                )
                source.tell(ask, to: FakeAskDelivery(takes: takes))
                #expect(await eventually { (try? await responder?.pendingAsk(ask.id)) != nil })
                return ask
            }

            func answer(_ ask: PendingAsk, _ answer: PendingAskAnswer = .allow) async throws -> PendingAskOutcome? {
                try await responder?.call(.agentAnswerAsk, PendingAskAnswerParams(id: ask.id, answer: answer))
            }

            var notices: [HostNotice] { get async { await host.engine.notices.page(after: nil).notices } }
            var status: AgentStatus? { get async { await host.engine.turn(ofAgent: pane)?.displayStatus } }
        }

        @Test(arguments: [true, false])
        func aHeldSubagentsQuestionIsToldAsAnyOther(isAnswered: Bool) async throws {
            let stand = try await Stand(isAnswered: isAnswered)
            if isAnswered { _ = await stand.hold(of: "sub-1") }
            await stand.question(of: "sub-1")
            let notices = await stand.notices
            #expect(notices.map(\.kind) == [.needsYou])
            #expect(notices.first?.subject == HostNotice.subject(ofAgent: stand.pane))
            #expect(notices.first?.ask == AgentAsk.Draft(verb: .run, subject: .command("make")))
        }

        @Test(arguments: [PendingAskAnswer.allow, .deny])
        func anAnswerFromElsewhereTakesTheNoticeBeforeTheAgentTellsAnything(_ answer: PendingAskAnswer) async throws {
            let stand = try await Stand()
            await stand.question(of: "sub-1")
            let ask = await stand.hold(of: "sub-1")
            #expect(await stand.status == .needsYou)
            #expect(try await stand.answer(ask, answer) == .accepted)
            #expect(await stand.status == .working)
            #expect(await stand.notices.isEmpty)
        }

        /// Claude Code runs no `Stop` hook for it: its registry alone tells that the agent is idle.
        @Test func aDenialThatEndsTheTurnTakesTheNotice() async throws {
            let stand = try await Stand()
            await stand.question(of: nil)
            let ask = await stand.hold(of: nil)
            #expect(await stand.notices.map(\.kind) == [.needsYou])
            #expect(try await stand.answer(ask, .deny) == .accepted)
            stand.register(.idle)
            #expect(await eventually { await stand.status == .idle })
            #expect(await stand.notices.isEmpty)
        }

        @Test func anAnswerTheAgentNeverGotLeavesTheNotice() async throws {
            let stand = try await Stand()
            await stand.question(of: "sub-1")
            let ask = await stand.hold(of: "sub-1", takes: false)
            #expect(try await stand.answer(ask) == .agentGone)
            #expect(await stand.notices.map(\.kind) == [.needsYou])
        }

        @Test func theNoticeStaysWhileTheSubagentAsksForMore() async throws {
            let stand = try await Stand()
            await stand.question(of: "sub-1")
            let (first, second) = (await stand.hold(of: "sub-1"), await stand.hold(of: "sub-1"))
            #expect(try await stand.answer(first) == .accepted)
            #expect(await stand.notices.map(\.kind) == [.needsYou])
            #expect(try await stand.answer(second) == .accepted)
            #expect(await stand.notices.isEmpty)
        }

        @Test func theQuestionOfTheAgentItselfOutlivesItsSubagents() async throws {
            let stand = try await Stand()
            await stand.question(of: nil)
            await stand.question(of: "sub-1")
            let ask = await stand.hold(of: "sub-1")
            #expect(try await stand.answer(ask) == .accepted)
            #expect(await stand.status == .needsYou)
            #expect(await stand.notices.map(\.kind) == [.needsYou])
        }
    }
#endif
