#if DEBUG
    import DrakkarModel
    import DrakkarProtocol
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost

    /// Reports and messages between an agent and the agent of a workspace it created, of one kind or of two: Claude
    /// Code's end of turn waits for them, Fake Agent has a queue of its own.
    extension HostSuites.HostConformanceTests {
        struct Pair: Sendable, CustomTestStringConvertible {
            let creator: AgentUnderTest
            let helper: AgentUnderTest

            var testDescription: String { "\(creator.kind.name) → \(helper.kind.name)" }

            static let all = pairs(of: AgentUnderTest.all)
            static let withCodex = pairs(of: AgentUnderTest.all + [.codex()])

            private static func pairs(of agents: [AgentUnderTest]) -> [Pair] {
                agents.flatMap { creator in agents.map { Pair(creator: creator, helper: $0) } }
            }
        }

        private struct Team {
            let pair: Pair
            let host: InProcessHost
            let client: HostClient
            let inbox: FakeInbox
            let fixture: GitFixture
            let project: String

            static func session(of pane: String) -> String {
                switch pane {
                case "creator": HostSuites.HostConformanceTests.firstSession
                case "helper": HostSuites.HostConformanceTests.secondSession
                default: "55555555-5555-4555-8555-555555555555"
                }
            }

            func agent(_ pane: String) -> AgentUnderTest { pane == "helper" ? pair.helper : pair.creator }

            func place(_ pane: String, in folder: String) async throws {
                _ = try await client.call(
                    .agentPlace,
                    AgentPlacement(agentID: pane, workspace: AgentWorkspace(project: project, folder: folder))
                )
                let kind = agent(pane).kind
                await host.engine.isolated {
                    _ = $0.turns.kept.take(
                        .launched(withPrompt: false, session: nil),
                        of: pane,
                        kind: kind,
                        now: Date()
                    )
                }
            }

            func post(_ moment: AgentUnderTest.Moment, by pane: String) async {
                _ = await host.engine.receiveHook(
                    agent(pane).request(moment, session: Team.session(of: pane), pane: pane)
                )
                await host.engine.waitForQueued()
            }

            func endTurn(of pane: String, saying text: String) async -> Mail {
                let already = inbox.texts(of: pane).count
                await post(.turnEnded(text), by: pane)
                guard agent(pane).kind == .claude else { return Mail(inbox: inbox, pane: pane, already: already) }
                let wait = Task { await host.engine.waitForReports(ofAgent: pane) }
                #expect(
                    await eventually {
                        let hold = await host.engine.turn(ofAgent: pane)?.hold
                        return hold?.waitOpen == true || hold?.awaitedWake != nil
                    }
                )
                return Mail(wait: wait)
            }

            func message(_ workspace: String, _ text: String, from pane: String) async -> AgentToolAnswer {
                await host.engine.answerTool(
                    AgentToolParams(
                        agentID: pane,
                        tool: DrakkarMCPTools.messageWorkspace,
                        arguments: ["workspace": .string(workspace), "text": .string(text)]
                    ),
                    agent: agent(pane).kind
                )
            }

            func pendingLetters() async -> Int { await host.engine.isolated { $0.work.mail.letters.count } }
        }

        private struct Mail {
            var wait: Task<WorkspaceReportsAnswer?, Never>?
            var inbox: FakeInbox?
            var pane = ""
            var already = 0

            init(wait: Task<WorkspaceReportsAnswer?, Never>) { self.wait = wait }

            init(inbox: FakeInbox, pane: String, already: Int) {
                (self.inbox, self.pane, self.already) = (inbox, pane, already)
            }

            func text(sent: Bool = true) async -> String? {
                if let wait {
                    let answer = await wait.value
                    answer?.settle(sent)
                    return answer?.text
                }
                guard let inbox else { return nil }
                _ = await eventually { inbox.texts(of: pane).count > already }
                let got = inbox.texts(of: pane).dropFirst(already)
                #expect(got.count == 1)
                return got.first
            }
        }

        private func team(
            _ pair: Pair,
            liveSessions: (@Sendable () -> AsyncStream<[AgentPresence]>)? = nil
        ) async throws -> Team {
            let inbox = FakeInbox()
            let queue = try CodexQueue(
                inbox: inbox,
                panes: [Team.session(of: "creator"): "creator", Team.session(of: "helper"): "helper"]
            )
            let host = InProcessHost(
                agent: liveSessions == nil ? .codex(queue: queue) : .claude,
                liveSessions: liveSessions
            )
            let longerThanABusyMachineTakes = Duration.seconds(600)
            await host.engine.setReportWakeGrace(longerThanABusyMachineTakes)
            let client = client(of: host)
            try await client.connect(over: await host.connect())
            let fixture = try await repository(with: HostGitClient(client: client), on: host)
            let maker = HostWorkspaceMaker(client: client)
            let layout = try await maker.layout(
                for: fixture.repository,
                root: fixture.root.appending(path: "workspaces", directoryHint: .isDirectory),
                inRepositoryFolder: ".worktrees",
                isRepository: true
            )
            let project = fixture.repository.path(percentEncoded: false)
            let team = Team(pair: pair, host: host, client: client, inbox: inbox, fixture: fixture, project: project)
            try await team.place("creator", in: project)
            await team.post(.prompt("Split it"), by: "creator")
            var options = WorkspaceOptions(
                base: "main",
                task: "Add it",
                createdBy: .agent,
                paneID: "creator",
                sessionID: Team.session(of: "creator")
            )
            options.name = "cart"
            let made = try await maker.create(
                options,
                in: fixture.repository,
                layout: layout,
                preferences: ProjectPreferences(root: fixture.repository),
                events: { _ in }
            )
            try await team.place("helper", in: made.workspace.path.path(percentEncoded: false))
            await team.post(.prompt("Add it"), by: "helper")
            return team
        }

        private func name(of team: Team) async -> String {
            await team.host.engine.isolated { $0.work.waits.count.children.first?.child.name ?? "" }
        }

        @Test("A text of the window reaches Codex in the middle of its turn; a refused one is not told as taken")
        func handed() async throws {
            let codex = AgentUnderTest.codex()
            let team = try await team(Pair(creator: codex, helper: codex))
            let already = team.inbox.texts(of: "creator")
            func hand(_ text: String, to pane: String) async throws -> Bool {
                try await team.client.call(.agentHand, AgentHandParams(agentID: pane, text: text)).isTaken
            }
            #expect(try await hand("Two notes", to: "creator"))
            #expect(team.inbox.texts(of: "creator") == already + ["Two notes"])
            team.inbox.refuse(true)
            #expect(try await !hand("Three notes", to: "creator"))
            #expect(try await !hand("Nobody", to: "closed-pane"))
            await team.client.disconnect()
        }

        @Test("A helper asks, its creator wakes and answers, the helper wakes and finishes", arguments: Pair.withCodex)
        func talk(_ pair: Pair) async throws {
            let team = try await team(pair)
            let cart = await name(of: team)
            let toCreator = await team.endTurn(of: "creator", saying: "Handed out")
            let toHelper = await team.endTurn(of: "helper", saying: "v1 or v2?")
            let question = try #require(await toCreator.text())
            #expect(question.hasPrefix(WorkspaceReport.lead + "\n\nWorkspace \(cart) finished:\nv1 or v2?"))
            let hasNoCommonTool = pair.creator.kind != pair.helper.kind || pair.creator.kind != .claude
            #expect(question.contains("call message_workspace with workspace \"\(cart)\"") == hasNoCommonTool)

            await team.post(.prompt("Woken"), by: "creator")
            let sent = await team.message(cart, "Use v2.", from: "creator")
            #expect(sent.text == WorkspaceMessageAnswer.onItsWay.text(of: cart))
            #expect(!sent.isError)
            let answer = try #require(await toHelper.text())
            #expect(answer.hasPrefix("Drakkar: a message from the agent that created this workspace. "))
            #expect(answer.contains("\n\nUse v2."))
            #expect(answer.contains("call message_workspace with workspace \"main\"") == hasNoCommonTool)
            #expect(await eventually { await team.pendingLetters() == 0 })

            await team.post(.prompt("Woken"), by: "helper")
            let next = await team.endTurn(of: "creator", saying: "Answered")
            _ = await team.endTurn(of: "helper", saying: "Done with v2")
            let end = try #require(await next.text())
            #expect(end.contains("Workspace \(cart) finished:\nDone with v2"))
            #expect(!end.contains("v1 or v2?"))
            await team.client.disconnect()
        }

        @Test("A helper messages its creator first, which gets it once its turn ends", arguments: Pair.withCodex)
        func helperFirst(_ pair: Pair) async throws {
            let team = try await team(pair)
            let cart = await name(of: team)
            let sent = await team.message("main", "Port 3000 is taken.", from: "helper")
            #expect(sent.text == WorkspaceMessageAnswer.atTurnEnd.text(of: "main"))
            let mail = await team.endTurn(of: "creator", saying: "Handed out")
            let text = try #require(await mail.text())
            #expect(text.hasPrefix("Drakkar: a message from the agent of workspace \(cart), which you created. "))
            #expect(text.contains("\n\nPort 3000 is taken."))
            #expect(!text.contains(WorkspaceReport.lead))
            #expect(await eventually { await team.pendingLetters() == 0 })
            await team.client.disconnect()
        }

        @Test(
            "A message that never went out comes with the next end of turn, once",
            arguments: AgentUnderTest.all + [.codex()]
        )
        func messageNotTaken(_ helper: AgentUnderTest) async throws {
            let team = try await team(Pair(creator: .claude, helper: helper))
            let cart = await name(of: team)
            let lost = await team.endTurn(of: "helper", saying: "Done")
            team.inbox.refuse(true)
            _ = await team.message(cart, "Use v2.", from: "creator")
            if helper.kind == .claude { #expect(await lost.text(sent: false)?.contains("Use v2.") == true) }
            let isPendingAgain = await eventually {
                await team.host.engine.isolated { $0.work.mail.letters.map(\.delivery) == [.pending] }
            }
            #expect(isPendingAgain)
            #expect(
                await eventually { await team.host.engine.turn(ofAgent: "helper")?.hold.awaitedWake == nil }
            )
            let next = await team.message(cart, "And test it.", from: "creator")
            #expect(next.text == WorkspaceMessageAnswer.atNextTurn.text(of: cart))
            team.inbox.refuse(false)
            await team.post(.prompt("Go on"), by: "helper")
            let mail = await team.endTurn(of: "helper", saying: "Done")
            let text = try #require(await mail.text())
            #expect(text.contains("Use v2.") && text.contains("And test it."))
            #expect(await eventually { await team.pendingLetters() == 0 })
            await team.client.disconnect()
        }

        @Test("The usage limit of a helper wakes a creator of another agent only", arguments: Pair.all)
        func limit(_ pair: Pair) async throws {
            let team = try await team(pair)
            let cart = await name(of: team)
            let mail = await team.endTurn(of: "creator", saying: "Handed out")
            await team.post(.hitLimit, by: "helper")
            let hold = await team.host.engine.turn(ofAgent: "creator")?.hold
            if pair.creator.kind == pair.helper.kind {
                #expect(hold?.awaitedWake == nil)
                mail.wait?.cancel()
            } else {
                #expect(await mail.text()?.contains("Workspace \(cart) hit the usage limit") == true)
                #expect(await team.host.engine.turn(ofAgent: "creator")?.displayStatus.isLimit == false)
            }
            await team.client.disconnect()
        }

        @Test("Only a workspace's creator and its agent message each other; a refusal says why")
        func refusals() async throws {
            let team = try await team(Pair(creator: .claude, helper: .fake))
            let cart = await name(of: team)
            try await team.place("neighbour", in: team.project)
            await team.post(.prompt("Hi"), by: "neighbour")
            func answer(_ workspace: String, _ text: String, from pane: String) async -> String {
                let answer = await team.message(workspace, text, from: pane)
                #expect(answer.isError)
                return answer.text
            }
            #expect(await answer(cart, "Hi", from: "neighbour") == WorkspaceMessageAnswer.notYours.text(of: cart))
            #expect(await answer(cart, "Hi", from: "helper") == WorkspaceMessageAnswer.ownWorkspace.text(of: cart))
            #expect(await answer(cart, "  ", from: "creator") == WorkspaceMessageAnswer.noText.text(of: cart))
            let long = String(repeating: "a", count: WorkspaceMessage.maxText + 1)
            #expect(await answer(cart, long, from: "creator") == WorkspaceMessageAnswer.tooLong.text(of: cart))
            await team.host.engine.isolated {
                _ = $0.turns.kept.take(.exited(code: 0), of: "helper", kind: .fake, now: Date())
            }
            #expect(await answer(cart, "Hi", from: "creator") == WorkspaceMessageAnswer.noAgent.text(of: cart))
            #expect(await team.pendingLetters() == 0)
            await team.client.disconnect()
        }

        @Test("A helper finds its creator among the tabs of a folder; nobody is given another's conversation there")
        func creatorAmongTabs() async throws {
            let (live, tell) = AsyncStream.makeStream(of: [AgentPresence].self)
            let team = try await team(Pair(creator: .claude, helper: .claude), liveSessions: { live })
            try await team.place("neighbour", in: team.project)
            await team.post(.prompt("Hi"), by: "neighbour")
            await team.post(.turnEnded("Later than the creator"), by: "neighbour")
            tell.yield(
                ["creator", "neighbour", "helper"].enumerated().map { index, pane in
                    AgentPresence(
                        pid: Int32(index + 1),
                        sessionID: Team.session(of: pane),
                        name: "same-name",
                        address: "uds:/tmp/\(pane).sock"
                    )
                }
            )
            func call(_ tool: String, as pane: String) async -> JSONValue? {
                let answer = await team.host.engine.answerTool(
                    AgentToolParams(agentID: pane, tool: tool, arguments: [:]),
                    agent: .claude
                )
                return try? JSONDecoder().decode(JSONValue.self, from: Data(answer.text.utf8))
            }
            func main(as pane: String) async -> JSONValue? {
                await call(DrakkarMCPTools.listWorkspaces, as: pane)?.arrayValue?
                    .first { $0["workspace"]?.stringValue == "main" }
            }
            let address: JSONValue = "uds:/tmp/creator.sock"
            #expect(await eventually { await main(as: "helper")?["session_address"] == address })
            let creator = await call(DrakkarMCPTools.workspaceInfo, as: "helper")?["creator"]
            #expect(
                creator == ["workspace": "main", "session": "same-name", "session_address": address]
            )
            #expect(await main(as: "creator")?["session"] == nil)
            #expect(await main(as: "neighbour")?["session"] == nil)
            await team.client.disconnect()
        }
    }
#endif
