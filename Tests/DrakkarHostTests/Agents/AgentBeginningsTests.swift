import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct AgentBeginningsTests {
        fileprivate static let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))

        private final class Mac: @unchecked Sendable {
            let repository: TempRepository
            let inbox = FakeInbox()
            let host: InProcessHost
            let window: HostClient
            let phone: HostClient
            let shop: WindowProjects.Entry
            private let asked = Mutex<[WorkspaceToolApply.BeginAgent]>([])
            private let following = Mutex<Task<Void, Never>?>(nil)

            init(
                isOpen: Bool = true,
                session: String? = nil,
                follows: Bool = true,
                files: PastedFiles? = nil,
                outcome: @escaping @Sendable (WorkspaceToolApply.BeginAgent) -> WorkspaceToolApplied.Outcome? = { _ in
                    nil
                }
            ) async throws {
                repository = try await TempRepository()
                let folder = repository.url
                shop = WindowProjects.Entry(
                    id: ProjectID(),
                    name: "Shop",
                    path: folder,
                    lastOpened: nil,
                    isOpen: isOpen
                )
                let summaries = session.map { [Self.summary(of: $0, in: folder)] } ?? []
                host = InProcessHost(
                    platform: RecordingPlatform(
                        terminals: files.map { DirectTerminals(pastes: $0) } ?? PlayedAgentTerminals()
                    ),
                    agent: .fake.beside(FakeHostAdapter(summaries: summaries, inbox: inbox)),
                    liveSessions: { AsyncStream { _ in } }
                )
                window = try await host.client(as: .window)
                phone = try await host.client(as: AgentBeginningsTests.device)
                try await HostProjects(client: window).tell(
                    WindowProjects(projects: [shop], agents: [.fake])
                )
                guard follows else { return }
                let (ready, isReady) = AsyncStream<Void>.makeStream()
                let task = Task { [weak self, window] in
                    for await delivery in window.follow([.agentStarts], afterLag: .fromSnapshots) {
                        isReady.yield()
                        guard case .event(let event) = delivery, case .windowApply(let apply) = event.body,
                            apply.client == window.connectionID.uuidString, case .beginAgent(let begin) = apply.apply
                        else { continue }
                        self?.asked.withLock { $0.append(begin) }
                        guard let told = outcome(begin) else { continue }
                        _ = try? await window.call(.agentApplied, WorkspaceToolApplied(id: begin.id, outcome: told))
                    }
                }
                following.withLock { $0 = task }
                for await _ in ready { break }
            }

            private static func summary(of session: String, in folder: URL) -> SessionSummary {
                SessionSummary(
                    id: session,
                    agent: .fake,
                    cwd: folder,
                    title: "Cart",
                    titleSource: .custom,
                    branch: nil,
                    messageCount: nil,
                    startedAt: nil,
                    updatedAt: Date(timeIntervalSince1970: 0),
                    isHeadless: false,
                    transcript: folder
                )
            }

            deinit { following.withLock { $0?.cancel() } }

            var begun: [WorkspaceToolApply.BeginAgent] { asked.withLock { $0 } }

            func begin(_ what: AgentBeginning, _ text: String? = nil, model: String? = nil) async throws
                -> AgentBeginAnswer
            {
                try await phone.call(.agentBegin, AgentBeginParams(what: what, model: model, text: text))
            }

            func upload(_ name: String, _ bytes: [UInt8] = [1]) async throws -> UUID {
                try await phone.call(uploading: bytes) { stream in
                    (.agentFileUpload, AgentFileParams(name: name, upload: stream))
                }.id
            }

            func refusal(_ what: AgentBeginning, _ text: String? = nil, model: String? = nil) async throws
                -> AgentBeginRefusal.Reason?
            {
                guard case .refused(let refusal) = try await begin(what, text, model: model) else { return nil }
                #expect(refusal.message.hasSuffix("."))
                return refusal.reason
            }

            func tell(_ moment: AgentUnderTest.Moment, of pane: String, session: String) async {
                _ = await host.engine.receiveHook(
                    AgentUnderTest.fake.request(moment, session: session, pane: pane)
                )
            }
        }

        private static func told(_ agentID: String?, _ folder: URL?) -> WorkspaceToolApplied.Outcome {
            .agentBegun(.init(agentID: agentID, folder: folder, name: "fix-it", waitsForSetup: agentID == nil))
        }

        // MARK: - This Mac

        @Test func theWindowOfThisMacMakesWhatADeviceNamesById() async throws {
            let mac = try await Mac { begin in
                if case .folder(let folder, _) = begin.place { Self.told("p1", folder) } else { Self.told(nil, nil) }
            }
            let made = try await mac.begin(.newWorkspace(project: mac.shop.id), " Fix it ", model: "m1")
            #expect(made == .begun(BegunAgent(agentID: nil, name: "fix-it", waitsForSetup: true)))
            let main = WorkspaceAddress.main(project: mac.shop.id)
            let chat = try await mac.begin(.chat(in: main))
            #expect(chat == .begun(BegunAgent(agentID: "p1", workspace: main, name: "fix-it")))
            #expect(try await mac.refusal(.scratch, "Hi") == nil)
            let (workspace, folder, scratch) = (mac.begun[0], mac.begun[1], mac.begun[2])
            guard case .newWorkspace(let root, let name, nil) = workspace.place else {
                Issue.record("\(workspace)")
                return
            }
            #expect(PathKey.normalized(root) == PathKey.normalized(mac.repository.url))
            #expect(name == " Fix it " && workspace.text == name && workspace.model == "m1" && workspace.agent == nil)
            #expect(folder.text == nil && scratch.place == .scratch && scratch.text == "Hi")
        }

        @Test func theFirstMessageGoesWithTheFilesOfADevice() async throws {
            let folder = try TempFolder()
            let pastes = PastedFiles(folder: folder.url)
            let mac = try await Mac(files: pastes) { _ in Self.told("p1", nil) }
            let files = [try await mac.upload("../my photo.jpg"), try await mac.upload("log.txt", [2, 3])]
            let new = AgentBeginning.newWorkspace(project: mac.shop.id)
            for (what, text) in [(new, "Fix it"), (.scratch, " "), (new, nil)] {
                let params = AgentBeginParams(what: what, text: text, files: files)
                guard case .begun = try await mac.phone.call(.agentBegin, params) else {
                    Issue.record("\(what)")
                    return
                }
            }
            let paths = pastes.first.named(in: mac.begun[0].text ?? "")
            #expect(paths.map { FileManager.default.contents(atPath: $0) } == [Data([1]), Data([2, 3])])
            #expect(paths.first?.hasSuffix("/my_photo.jpg") == true)
            #expect(mac.begun[0].text == (["Fix it"] + paths).joined(separator: "\n"))
            #expect(mac.begun[1].text.map(pastes.first.named) == paths)
            let names = mac.begun.map { begin -> String? in
                if case .newWorkspace(_, let name, _) = begin.place { name } else { nil }
            }
            #expect(names == ["Fix it", nil, "my_photo.jpg"])
        }

        @Test func aFileThatIsGoneOrTooManyBeginNothing() async throws {
            let folder = try TempFolder()
            let mac = try await Mac(files: PastedFiles(folder: folder.url)) { _ in Self.told("p1", nil) }
            let file = try await mac.upload("a.png")
            let cases: [([UUID], AgentBeginRefusal.Reason)] = [
                ([file, UUID()], .fileGone),
                (Array(repeating: file, count: DeviceRights.mostFirstFiles + 1), .notStarted),
            ]
            for (files, reason) in cases {
                let params = AgentBeginParams(what: .scratch, text: "Hi", files: files)
                guard case .refused(let refusal) = try await mac.phone.call(.agentBegin, params) else {
                    Issue.record("\(reason)")
                    continue
                }
                #expect(refusal.reason == reason)
            }
            #expect(mac.begun.isEmpty)
            await #expect(throws: HostError.refused(.tooLarge)) {
                _ = try await mac.upload("a", [UInt8](repeating: 0, count: TerminalPaste.limit + 1))
            }
        }

        @Test func aMachineRemovesTheFilesNobodyUsedAsItStarts() async throws {
            let folder = try TempFolder()
            let pastes = PastedFiles(folder: folder.url.appending(path: "files"))
            let path = try pastes.keep([1], named: "a")
            let longAgo = timeval(tv_sec: 0, tv_usec: 0)
            #expect(utimes(path, [longAgo, longAgo]) == 0)
            let mac = try await Mac(files: pastes)
            #expect(await eventually { !FileManager.default.fileExists(atPath: path) })
            _ = mac
        }

        @Test func whatCannotBeginIsRefusedInWords() async throws {
            let mac = try await Mac { _ in .agentNotBegun(AgentBeginRefusal(.notStarted, "No room.")) }
            let project = mac.shop.id
            #expect(try await mac.refusal(.newWorkspace(project: project), " \n") == .nothingToDo)
            #expect(try await mac.refusal(.newWorkspace(project: project), "x", model: "--bare") == .notStarted)
            #expect(mac.begun.isEmpty)
            #expect(try await mac.refusal(.newWorkspace(project: project), "x") == .notStarted)
            #expect(mac.begun.count == 1)

            let unknown = ProjectID()
            let absent = AgentSession(agent: .fake, id: "gone")
            let strangers: [AgentBeginning] = [
                .newWorkspace(project: unknown), .chat(in: .main(project: unknown)), .chat(in: .agent("gone")),
                .chat(in: .workspace(project: project, id: UUID())), .backlogTask(project: project, number: 7),
                .session(absent, in: .project(project)), .session(absent, in: .scratch),
                .session(absent, in: .running),
            ]
            for what in strangers {
                await #expect(throws: HostError.notFound, "\(what)") { try await mac.begin(what, "x") }
            }
            #expect(mac.begun.count == 1)
        }

        @Test func aConversationIsFoundOnlyInTheListItWasNamedIn() async throws {
            let session = UUID().uuidString.lowercased()
            let mac = try await Mac(session: session) { _ in Self.told("p1", nil) }
            let named = AgentSession(agent: .fake, id: session)
            for scope in [ConversationScope.scratch, .project(ProjectID()), .running] {
                await #expect(throws: HostError.notFound, "\(scope)") {
                    try await mac.begin(.session(named, in: scope))
                }
            }
            #expect(mac.begun.isEmpty)
            #expect(try await mac.refusal(.session(named, in: .project(mac.shop.id))) == nil)
            #expect(mac.begun.count == 1)
        }

        @Test func aSessionNamedAsAnOptionIsNotContinued() async throws {
            let mac = try await Mac(session: "--bare") { _ in Self.told("p1", nil) }
            let named = AgentBeginning.session(AgentSession(agent: .fake, id: "--bare"), in: .project(mac.shop.id))
            await #expect(throws: HostError.notFound) { try await mac.begin(named) }
            #expect(mac.begun.isEmpty)
        }

        @Test func aRepeatOfOneAskBeginsNothingMore() async throws {
            let mac = try await Mac { _ in Self.told("p1", nil) }
            let params = AgentBeginParams(what: .newWorkspace(project: mac.shop.id), text: "Fix it")
            let key = UUID()
            let first = try await mac.phone.call(.agentBegin, params, requestKey: key)
            let reconnected = try await mac.host.client(as: Self.device)
            #expect(try await reconnected.call(.agentBegin, params, requestKey: key) == first)
            #expect(mac.begun.count == 1)
            _ = try await mac.phone.call(.agentBegin, params)
            #expect(mac.begun.count == 2)
        }

        @Test func aDeviceBeginsOnlySoManyAtOnceAndNoEndlessText() async throws {
            let mac = try await Mac()
            let long = String(repeating: "x", count: DeviceRights.longestText + 1)
            await #expect(throws: HostError.refused(.tooLarge)) { try await mac.begin(.scratch, long) }
            #expect(try await mac.refusal(.newWorkspace(project: mac.shop.id), "\u{0}\u{1B}") == .nothingToDo)
            let asked = (0..<DeviceRights.mostBeginnings).map { _ in Task { try await mac.begin(.scratch) } }
            #expect(await eventually { mac.begun.count == DeviceRights.mostBeginnings })
            await #expect(throws: HostError.refused(.tooMuchAtOnce)) { try await mac.begin(.scratch) }
            for begin in mac.begun {
                let told = WorkspaceToolApplied(id: begin.id, outcome: Self.told("p1", nil))
                _ = try await mac.window.call(.agentApplied, told)
            }
            for ask in asked { _ = try await ask.value }
            #expect(mac.begun.count == DeviceRights.mostBeginnings)
        }

        @Test func textsThatWaitForAnAnswerLeaveRoomToBegin() async throws {
            let mac = try await Mac { begin in
                if case .newWorkspace = begin.place { Self.told(nil, nil) } else { Self.told(begin.id.uuidString, nil) }
            }
            func waiting() async -> Int { await mac.host.engine.isolated { $0.agentActions.waiting } }
            var asked: [Task<AgentBeginAnswer, any Error>] = []
            for count in 1...DeviceRights.mostOpenBeginnings {
                asked.append(Task { try await mac.begin(.inboxItem(UUID()), "Go on") })
                try #require(await eventually { await waiting() == count })
                guard count == DeviceRights.mostBeginnings else { continue }
                #expect(try await mac.refusal(.newWorkspace(project: mac.shop.id), "Fix it") == nil)
            }
            await #expect(throws: HostError.refused(.tooMuchAtOnce)) { try await mac.begin(.scratch) }
            try await mac.host.engine.disconnect(#require(Self.device.device))
            #expect(await eventually { await waiting() == 0 })
            for ask in asked { ask.cancel() }
        }

        @Test func aClosedProjectOrAWindowThatIsNotThereBeginsNothing() async throws {
            let closed = try await Mac(isOpen: false)
            #expect(try await closed.refusal(.newWorkspace(project: closed.shop.id), "x") == .projectClosed)
            #expect(try await closed.refusal(.chat(in: .main(project: closed.shop.id))) == .projectClosed)
            #expect(closed.begun.isEmpty)

            let early = try await Mac(follows: false)
            #expect(try await early.refusal(.scratch) == .windowGone)

            let leaving = try await Mac()
            async let refused = leaving.refusal(.scratch)
            #expect(await eventually { leaving.begun.count == 1 })
            await leaving.window.disconnect()
            #expect(try await refused == .notStarted)
        }

        @Test func onlyTheWindowAskedTellsWhatCameOfIt() async throws {
            let mac = try await Mac()
            let other = try await mac.host.client(as: .socket)
            async let answer = mac.begin(.scratch)
            #expect(await eventually { mac.begun.count == 1 })
            let id = mac.begun[0].id
            let told = WorkspaceToolApplied(id: id, outcome: Self.told("false", nil))
            _ = try await other.call(.agentApplied, told)
            await #expect(throws: HostError.unauthorized) { try await mac.phone.call(.agentApplied, told) }
            _ = try await mac.window.call(
                .agentApplied,
                WorkspaceToolApplied(id: id, outcome: .agentBegun(.init(agentID: "p1", folder: nil, name: nil)))
            )
            #expect(try await answer == .begun(BegunAgent(agentID: "p1")))
        }

        @Test func aTaskInAWorkspaceIsNotGivenTwice() async throws {
            let mac = try await Mac { _ in Self.told(nil, nil) }
            let what = AgentBeginning.backlogTask(project: mac.shop.id, number: 1)
            let method = RPCMethod<BacklogCall, BacklogChangeAnswer>("backlog.change", changesState: true)
            let task = BacklogTask(
                number: 1,
                title: "Cart",
                body: "Empty it",
                createdAt: Date(timeIntervalSince1970: 0)
            )
            let changes = BacklogChanges(tasks: [.added(task, after: nil)], nextNumber: 2)
            _ = try await mac.window.call(
                method,
                .change(project: PathKey.normalized(mac.repository.url), changes: changes)
            )
            let long = String(repeating: "x", count: DeviceRights.longestText)
            #expect(try await mac.refusal(what, long) == .notStarted && mac.begun.isEmpty)
            #expect(try await mac.refusal(what, "Today") == nil)
            let root = mac.repository.url
            guard case .newWorkspace(let project, let name, let number) = mac.begun[0].place else { return }
            #expect(PathKey.normalized(project) == PathKey.normalized(root) && name == "Cart" && number == 1)
            #expect(mac.begun[0].text == "Do task #1 of the backlog: Cart\n\nEmpty it\n\nToday")
        }

        @Test func aSessionBegunTwiceAtOnceGetsOneAgentAndBothTexts() async throws {
            let pane = UUID().uuidString.lowercased()
            let started = try #require(HostSuites.TerminalConformanceTests.agent([]).sessionID)
            let mac = try await Mac(session: started) { _ in Self.told(pane, nil) }
            let what = AgentBeginning.session(AgentSession(agent: .fake, id: started), in: .project(mac.shop.id))
            async let first = mac.begin(what, "One")
            async let second = mac.begin(what, "Two")
            #expect(await eventually { mac.begun.count == 1 })
            try await mac.window.startAgent(.fake, in: pane)
            await mac.tell(.sessionStarted, of: pane, session: started)
            let agents = try await [first, second].map { answer -> String? in
                if case .begun(let agent) = answer { agent.agentID } else { nil }
            }
            #expect(agents == [pane, pane] && mac.begun.count == 1)
            #expect(Set(mac.inbox.texts(of: pane)) == ["One", "Two"])
        }

        @Test func aSessionGoesOnAndHearsTheTextOnceItsAgentRuns() async throws {
            let pane = UUID().uuidString.lowercased()
            let started = try #require(HostSuites.TerminalConformanceTests.agent([]).sessionID)
            let mac = try await Mac(session: started) { _ in Self.told(pane, nil) }
            let session = AgentSession(agent: .fake, id: started)
            let what = AgentBeginning.session(session, in: .project(mac.shop.id))
            async let begun = mac.begin(what, "Go on")
            #expect(await eventually { mac.begun.count == 1 })
            #expect(mac.begun[0].text == nil && mac.begun[0].agent == .fake)
            #expect(mac.inbox.texts(of: pane).isEmpty)
            try await mac.window.startAgent(.fake, in: pane)
            await mac.tell(.sessionStarted, of: pane, session: started)
            guard case .begun(let agent) = try await begun else { return }
            #expect(agent.isTextTaken && mac.inbox.texts(of: pane) == ["Go on"])

            guard case .begun(let same) = try await mac.begin(what, "And this") else { return }
            #expect(same.agentID == pane && same.isTextTaken && mac.begun.count == 1)
            #expect(mac.inbox.texts(of: pane) == ["Go on", "And this"])
            mac.inbox.refuse(true)
            guard case .begun(let deaf) = try await mac.begin(what, "Lost") else { return }
            #expect(!deaf.isTextTaken)
        }

        @Test("A text waits for the answer to what the start asks; refused, it is not taken", arguments: [true, false])
        func aTextWaitsForTheAnswerToWhatTheStartAsks(isAllowed: Bool) async throws {
            let pane = UUID().uuidString.lowercased()
            let started = try #require(HostSuites.TerminalConformanceTests.agent([]).sessionID)
            let mac = try await Mac(session: started) { _ in Self.told(pane, nil) }
            let what = AgentBeginning.session(AgentSession(agent: .fake, id: started), in: .project(mac.shop.id))
            async let begun = mac.begin(what, "Go on")
            #expect(await eventually { mac.begun.count == 1 })
            try await mac.window.startAgent(.fake, in: pane)
            func tell(_ fact: AgentTurnFact) async throws {
                _ = try await mac.window.call(.agentTurn, AgentTurnParams(agentID: pane, fact: fact))
            }
            try await tell(.startAsks("Trust?"))
            try await Task.sleep(for: .milliseconds(100))
            #expect(mac.inbox.texts(of: pane).isEmpty)
            if isAllowed {
                await mac.tell(.sessionStarted, of: pane, session: started)
            } else {
                try await tell(.exited(code: 1))
            }
            guard case .begun(let agent) = try await begun else { return }
            #expect(agent.agentID == pane && agent.isTextTaken == isAllowed)
            #expect(mac.inbox.texts(of: pane) == (isAllowed ? ["Go on"] : []))
        }
    }

    // MARK: - A server

    @Suite(.hangGuard)
    struct ServerAgentBeginningsTests {
        private func device(of server: ToolServer) async throws -> (HostClient, ProjectID) {
            let place = try await HostPlaces(client: server.client).open(
                ProjectID(),
                at: PathKey.plain(server.repository)
            )
            let phone = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .ios, id: "phone", name: "Phone"),
                    requiresExactBuild: false
                )
            )
            _ = try await phone.connect(
                over: await server.engine.connectInMemory(as: AgentBeginningsTests.device)
            )
            return (phone, place.project)
        }

        private func begin(
            _ what: AgentBeginning,
            _ text: String? = nil,
            name: String? = nil,
            model: String? = nil,
            by phone: HostClient
        ) async throws -> BegunAgent {
            let answer = try await phone.call(
                .agentBegin,
                AgentBeginParams(what: what, model: model, text: text, name: name)
            )
            guard case .begun(let begun) = answer else {
                Issue.record("\(answer)")
                throw HostError.internal
            }
            return begun
        }

        @Test func aServerMakesTheWorkspaceItselfAndNumbersATakenName() async throws {
            let server = try await ToolServer()
            let (phone, project) = try await device(of: server)
            let what = AgentBeginning.newWorkspace(project: project)
            let early = try await phone.call(.agentBegin, AgentBeginParams(what: what, text: "Почини"))
            guard case .refused(let refusal) = early else {
                Issue.record("\(early)")
                return
            }
            #expect(refusal.reason == .notStarted && refusal.message.contains("Open it in Drakkar on your Mac"))

            try await server.tell(canCreate: false)
            let first = try await begin(what, "Почини корзину", model: "haiku", by: phone)
            let second = try await begin(what, "Почини корзину", by: phone)
            let third = try await begin(what, "Почини корзину", name: "Fix the cart", by: phone)
            #expect([first, second, third].map(\.name) == ["task", "task-2", "fix-the-cart"])
            #expect([first, second, third].allSatisfy { $0.agentID == nil && !$0.waitsForSetup })
            #expect(await eventually { server.terminals.opened.withLock { $0.count } == 3 })
            let opened = server.terminals.opened.withLock { $0 }
            #expect(opened.allSatisfy { $0.commandLine?.contains("Почини корзину") == true })
            #expect(opened.count { $0.command?.contains("haiku") == true } == 1)

            let again = AgentBeginParams(what: what, text: "Ещё раз", name: "again")
            let key = UUID()
            async let once = phone.call(.agentBegin, again, requestKey: key)
            async let repeated = phone.call(.agentBegin, again, requestKey: key)
            #expect(try await once == repeated)
            #expect(await eventually { server.terminals.opened.withLock { $0.count } == 4 })

            let listed = try await HostProjects(client: phone).workspaces(of: project)
            for begun in [first, second, third] {
                let id = listed.first { $0.name == begun.name }?.id
                #expect(id.map { .workspace(project: project, id: $0) } == begun.workspace)
            }
            await server.finish()
        }

        @Test func aServerOffersAndStartsTheMainAgentFirstWhileItIsReady() async throws {
            let server = try await ToolServer(otherAgents: { [FakeHostAdapter(setup: $0)] })
            let (phone, project) = try await device(of: server)
            let support = server.root.appending(path: "support", directoryHint: .isDirectory)
            let folders = ServerAgentFolders(support: support, home: PathKey.plain(server.root), environment: [:])
            let files = try FakeHostAdapter().writeServerFiles(
                hookURL: "http://127.0.0.1:4100/hook",
                token: "t",
                in: folders,
                env: [:]
            )
            await server.engine.useAgentFiles(files.files, for: .fake)
            let cases: [(main: AgentKind?, offered: [AgentKind])] = [
                (.fake, [.fake, .claude]), (.codex, [.claude, .fake]), (nil, [.claude, .fake]),
            ]
            for (main, offered) in cases {
                try await server.tell(mainAgent: main)
                #expect(try await HostProjects(client: phone).list().agents == offered)
                let chat = try await begin(.chat(in: .main(project: project)), "Hi", by: phone)
                let started = await server.engine.isolated { $0.creations.starts.started }
                #expect(started[chat.agentID ?? ""]?.agent == offered.first)
            }
            await server.finish()
        }

        @Test func aServerStartsChatsInItsFoldersAndInScratch() async throws {
            let server = try await ToolServer()
            let (phone, project) = try await device(of: server)
            try await server.tell()
            let settings = server.root.appending(path: "support/claude-hooks.json")
            await server.engine.useAgentFiles(
                .claude(
                    hookURL: "http://127.0.0.1:4100/hook",
                    token: "t",
                    settings: settings,
                    mcpConfig: nil,
                    cleanSettings: settings
                ),
                for: .claude
            )
            let main = WorkspaceAddress.main(project: project)
            let chat = try await begin(.chat(in: main), "Hi", by: phone)
            #expect(chat.workspace == main && chat.agentID != nil)
            let empty = try await begin(.chat(in: main), by: phone)
            let made = try await begin(.newWorkspace(project: project), "Do it", by: phone)
            #expect(await eventually { server.terminals.opened.withLock { $0.count } == 3 })
            let address = try #require(made.workspace)
            let beside = try await begin(.chat(in: address), by: phone)
            #expect(beside.workspace == address)
            let scratch = try await begin(.scratch, "Think", by: phone)
            #expect(scratch.workspace == nil)

            let opened = server.terminals.opened.withLock { $0 }
            #expect(opened[0].command?.last == "Hi" && opened[1].command?.contains("--") == false)
            #expect(opened[3].cwd == opened[2].cwd && opened[3].environment["DRAKKAR_WORKSPACE"] != nil)
            #expect(opened[0].environment["DRAKKAR_WORKSPACE"] == nil)
            #expect(opened[4].placement?.workspace == nil && opened[4].command?.contains("--permission-mode") == true)

            let started = await server.engine.isolated { $0.creations.starts.started }
            #expect(started.values.allSatisfy { $0.requester == nil })
            let ids = [chat, empty, beside].compactMap(\.agentID)
            #expect(ids.allSatisfy { started[$0]?.outside == nil })
            #expect(started[scratch.agentID ?? ""]?.outside == .scratch)
            await server.finish()
        }
    }
#endif
