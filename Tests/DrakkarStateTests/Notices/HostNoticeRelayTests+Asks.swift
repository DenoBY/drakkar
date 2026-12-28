#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarState

    extension HostNoticeRelayTests {
        @MainActor
        private struct Asked {
            let harness: Harness
            let source = FakeAskSource()
            let project: ProjectStore
            let tab: TabModel
            let pane: PaneModel
            let responder: HostClient

            init(isTabInFront: Bool) async throws {
                harness = Harness(agent: .claude.beside(FakeHostAdapter(asks: source)))
                project = await harness.open()
                harness.store.appWindows.keyWindowID = harness.store.appWindows.window(of: project)?.id
                tab = project.tabState.newTab(.claude)
                let pane = try #require(tab.agentPane)
                self.pane = pane
                try #require(await eventually { pane.command != nil })
                if !isTabInFront { project.tabState.newTab(.shell) }
                for name in [ClaudeHookEvent.Name.sessionStart, .userPromptSubmit] {
                    harness.store.handle(
                        ClaudeHookEvent(name: name, sessionID: pane.hookSession, agentID: pane.agentID)
                    )
                }
                await harness.noticesTold()
                let engine = try #require(harness.hooks.engine.withLock { $0 })
                responder = HostClient(
                    identity: HostClient.Identity(
                        build: harness.thisMac.build,
                        client: ClientInfo(kind: .ios, id: "phone", name: "Phone"),
                        requiresExactBuild: true
                    )
                )
                _ = try await responder.connect(over: await engine.connectInMemory(as: .responder))
            }

            func ask(of subagent: String? = "sub-1", isHidden: Bool = true) async -> Question {
                harness.store.handle(
                    ClaudeHookEvent(
                        name: .permissionRequest,
                        sessionID: pane.hookSession,
                        agentID: pane.agentID,
                        subagentID: subagent,
                        toolName: "Bash",
                        toolInput: ClaudeHookEvent.ToolInput(command: "make")
                    )
                )
                let command = PendingAsk.Subject.command(PendingAsk.Text("make"))
                let ask = PendingAsk(
                    agent: .claude,
                    seat: AgentSeat(pane: pane.agentID, session: pane.hookSession),
                    subagentID: subagent,
                    isHiddenInTerminal: isHidden,
                    receivedAt: Date(),
                    content: .permission(PendingAsk.Permission(tool: "Bash", subject: command)),
                    offers: [.allow, .deny]
                )
                let delivery = FakeAskDelivery()
                source.tell(ask, to: delivery)
                #expect(await eventually { (try? await responder.pendingAsk(ask.id)) != nil || delivery.releases > 0 })
                await harness.noticesTold()
                return Question(ask: ask, delivery: delivery)
            }

            var center: NoticeCenter { harness.store.noticeCenter }
            var kinds: [AgentNotice.Kind] { harness.store.notices.map(\.kind) }
        }

        private struct Question {
            let ask: PendingAsk
            let delivery: FakeAskDelivery

            func isLeftToTerminal() async -> Bool {
                await eventually { delivery.releases == 1 } && delivery.answers.isEmpty
            }

            func isHeld() async -> Bool { await !eventually(looks: 20) { delivery.releases > 0 } }
        }

        @Test func aSubagentsQuestionInSightIsLeftToItsTerminalWithoutANotice() async throws {
            let app = try await Asked(isTabInFront: true)
            let effects = NoticeEffects()
            effects.follow(app.harness.store)
            let question = await app.ask()
            #expect(await question.isLeftToTerminal())
            await app.harness.noticesTold()
            #expect(effects.all.isEmpty)
            #expect(app.center.stacks.values.allSatisfy(\.isEmpty) && app.center.history.isEmpty)
        }

        enum Way: CaseIterable, Sendable {
            case goToTab, tab, window, app
        }

        @Test(arguments: Way.allCases)
        func aQuestionOutOfSightIsHeldUntilTheUserComesToItsTab(_ way: Way) async throws {
            let app = try await Asked(isTabInFront: way == .window || way == .app)
            let windows = app.harness.store.appWindows
            let key = windows.keyWindowID
            if way == .window { windows.keyWindowID = nil }
            if way == .app { windows.isActive = false }
            let question = await app.ask()
            #expect(await question.isHeld())
            if way != .app { #expect(app.kinds == [.needsYou]) }
            switch way {
            case .goToTab:
                let notice = try #require(app.center.stacks.values.flatMap(\.self).first)
                app.harness.store.goToTab(of: notice)
            case .tab: app.project.tabState.activate(app.tab)
            case .window: windows.keyWindowID = key
            case .app: windows.isActive = true
            }
            #expect(await question.isLeftToTerminal())
        }

        @Test func aQuestionInSightOfAUserWhoIsAwayIsToldAndHeldUntilTheyAreBack() async throws {
            let app = try await Asked(isTabInFront: true)
            app.harness.userInput.sinceLast = NoticeCenter.userIsAwayAfter
            let question = await app.ask()
            #expect(app.kinds == [.needsYou])
            #expect(await question.isHeld())
            app.harness.userInput.sinceLast = .zero
            app.harness.userInput.next.open()
            #expect(await question.isLeftToTerminal())
        }

        @Test func aQuestionItsTerminalShowsIsHeldInSight() async throws {
            let app = try await Asked(isTabInFront: false)
            let own = await app.ask(of: nil, isHidden: false)
            let subagents = await app.ask(isHidden: false)
            app.project.tabState.activate(app.tab)
            #expect(await own.isHeld())
            #expect(subagents.delivery.releases == 0)
        }

        @Test func anAnswerFromElsewhereTakesTheNotice() async throws {
            let app = try await Asked(isTabInFront: false)
            let question = await app.ask()
            #expect(app.kinds == [.needsYou])
            #expect(app.pane.displayStatus == .needsYou)
            let params = PendingAskAnswerParams(id: question.ask.id, answer: .allow)
            #expect(try await app.responder.call(.agentAnswerAsk, params) == .accepted)
            #expect(await eventually { app.kinds.isEmpty })
            #expect(await eventually { app.pane.displayStatus != .needsYou })
            #expect(app.center.missedCount == 0)
            #expect(question.delivery.releases == 0)
        }

        @Test func anAgentOfScratchIsInSightWhileItsWindowShows() async throws {
            let app = try await Asked(isTabInFront: false)
            let agentID = try #require(await app.harness.scratchAgent())
            let notices = app.harness.store.appNotices
            #expect(notices.isInSight(agent: agentID) == app.harness.store.scratch.isVisible)
            app.harness.store.scratch.hide()
            #expect(!notices.isInSight(agent: agentID))
            #expect(!notices.isInSight(agent: app.pane.agentID))
        }
    }
#endif
