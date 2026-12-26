#if DEBUG
    import DrakkarModel
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost

    @Suite("The sessions of every agent of a machine as one store")
    struct MachineSessionsTests {
        private let folder = URL(filePath: "/projects/shop", directoryHint: .isDirectory)

        private func summary(_ id: String, of agent: AgentKind, updated: Double) -> SessionSummary {
            SessionSummary(
                id: id,
                agent: agent,
                cwd: folder,
                title: id,
                titleSource: .firstPrompt,
                branch: nil,
                messageCount: 1,
                startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: updated),
                isHeadless: false,
                transcript: folder.appending(path: "\(id).jsonl")
            )
        }

        private func sessions(_ summaries: [SessionSummary]) -> AgentSessions {
            FakeHostAdapter(summaries: summaries).listedSessions
        }

        @Test("Two agents' sessions in one folder are listed together, newest first, and found by either's store")
        func listed() async {
            let machine = MachineSessions([
                (
                    .claude,
                    sessions([summary("c-old", of: .claude, updated: 1), summary("c-new", of: .claude, updated: 3)])
                ),
                (.fake, sessions([summary("f", of: .fake, updated: 2)])),
            ])
            let scope = SessionScope(directories: [folder])
            #expect(await machine.sessions(in: scope).map(\.id) == ["c-new", "f", "c-old"])
            var updates = machine.sessionUpdates(in: scope).makeAsyncIterator()
            #expect(await updates.next()?.map(\.id) == ["c-new", "f", "c-old"])
            #expect(await machine.hasTranscript(ofSession: "f") == true)
            #expect(await machine.hasTranscript(ofSession: "gone") == false)
        }

        @Test("A title is read from the agent whose session it is, no other is asked")
        func titles() async {
            let machine = MachineSessions([
                (.claude, sessions([summary("c", of: .claude, updated: 1)])), (.fake, sessions([])),
            ])
            #expect(await machine.title(of: AgentSession(agent: .claude, id: "c"), in: folder)?.text == "c")
            #expect(await machine.title(of: AgentSession(agent: .fake, id: "c"), in: folder) == nil)
        }

        @Test("A folder two agents worked in is one project that knows whose sessions are whose")
        func projects() async throws {
            let shop = try TempFolder()
            func worked(_ agent: AgentKind, _ sessions: Int, at time: Double) -> AgentSessions {
                let project = AgentProject(
                    folder: shop.url,
                    agent: agent,
                    sessions: sessions,
                    lastActivity: Date(timeIntervalSince1970: time)
                )
                return AgentSessions(
                    store: self.sessions([]).store,
                    folders: { [project] },
                    mover: self.sessions([]).mover
                )
            }
            let machine = MachineSessions([(.fake, worked(.fake, 3, at: 20)), (.claude, worked(.claude, 12, at: 10))])
            let found = await machine.projects(worktreesRoot: nil)
            #expect(found.count == 1)
            let project = try #require(found.first)
            #expect(project.work.map(\.agent) == [.claude, .fake])
            #expect(project.work.map(\.sessions) == [12, 3])
            #expect(project.sessions == 15)
            #expect(project.lastActivity == Date(timeIntervalSince1970: 20))
            #expect(project.only([.claude])?.sessions == 12)
            #expect(project.only([.codex]) == nil)
            #expect(await machine.agents(in: [shop.url.deletingLastPathComponent()]) == [.claude, .fake])
            #expect(await machine.agents(in: [folder]).isEmpty)
        }

        @Test("A transcript of an agent the machine does not run is refused, not looked for among another's")
        func unknownAgent() async {
            let machine = MachineSessions([(.claude, sessions([]))])
            await #expect(throws: SessionStoreError.self) {
                try await machine.transcript(at: folder, of: .fake)
            }
        }
    }
#endif
