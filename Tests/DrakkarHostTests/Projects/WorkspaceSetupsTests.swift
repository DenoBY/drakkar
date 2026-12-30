import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite(.hangGuard)
    struct WorkspaceSetupsTests {
        private static let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
        private static let task = "Fix the cart, then tell me"

        private final class Phone {
            let server: ToolServer
            let engine: HostEngine
            let client: HostClient
            let project: ProjectID
            private var news: AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator
            private(set) var heard: [JSONValue] = []
            let first: [SetupOfWorkspace]

            init(_ server: ToolServer, engine: HostEngine? = nil, project known: ProjectID? = nil) async throws {
                self.server = server
                self.engine = engine ?? server.engine
                if let known {
                    project = known
                } else {
                    let opened = try await HostPlaces(client: server.client).open(
                        ProjectID(),
                        at: PathKey.plain(server.repository)
                    )
                    project = opened.project
                }
                client = HostClient(
                    identity: HostClient.Identity(
                        build: "test-build",
                        client: ClientInfo(kind: .ios, id: "phone", name: "Phone"),
                        requiresExactBuild: false
                    )
                )
                _ = try await client.connect(over: await self.engine.connectInMemory(as: WorkspaceSetupsTests.device))
                var news = await client.events([.setups]).makeAsyncIterator()
                guard case .snapshot(_, let snapshots)? = try await news.next(),
                    let payload = snapshots.first?.payload
                else { throw HostError.internal }
                first = try payload.decode([SetupOfWorkspace].self)
                heard = [payload]
                self.news = news
            }

            func hear(until isLast: (WorkspaceSetup) -> Bool) async throws -> [WorkspaceSetup] {
                var told: [WorkspaceSetup] = []
                while case .event(let event)? = try await news.next() {
                    heard.append(try event.body.payload())
                    guard case .setup(let news) = event.body else { continue }
                    #expect(news.project == project && event.key == news.id.uuidString)
                    told.append(news.setup)
                    if isLast(news.setup) { break }
                }
                return told
            }

            func hearGone() async throws -> Bool {
                while case .event(let event)? = try await news.next() {
                    if case .setupGone = event.body { return true }
                }
                return false
            }

            func begin() async throws -> WorkspaceAddress {
                let what = AgentBeginning.newWorkspace(project: project)
                let params = AgentBeginParams(what: what, text: WorkspaceSetupsTests.task, name: "Cart")
                guard case .begun(let begun) = try await client.call(.agentBegin, params) else {
                    throw HostError.internal
                }
                return try #require(begun.workspace)
            }

            func act(_ action: WorkspaceSetup.Action, on workspace: WorkspaceAddress) async throws(HostError) {
                try await HostProjects(client: client).act(action, onSetupOf: workspace)
            }
        }

        private static func allows(_ server: ToolServer, _ command: String) -> ProjectPreferences {
            var preferences = ProjectPreferences(root: server.repository)
            preferences.approvedCommands = [WorkspaceCommands(setup: command, teardown: nil)]
            return preferences
        }

        private static func server(setup: String, keepsState: Bool = false) async throws -> ToolServer {
            let file = String(bytes: try JSONEncoder().encode(["setup": setup]), encoding: .utf8)
            return try await ToolServer(setupFile: file, keepsState: keepsState)
        }

        private static func agents(of server: ToolServer) -> [TerminalOpenParams] {
            server.terminals.opened.withLock { $0 }
        }

        private static func requireNoLeak(in heard: [JSONValue], of server: ToolServer, command: [String]) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            let words = try #require(String(bytes: try encoder.encode(heard), encoding: .utf8))
            #expect(words.contains("state"))
            for secret in command + ["/", server.root.lastPathComponent, "DRAKKAR", "cart, then"] {
                #expect(!words.contains(secret), "\(secret) reached the device")
            }
        }

        private static let held = WorkspaceSetup(
            .failed,
            reason: "It exited with code 7.",
            agent: .held,
            actions: [.runAgain, .startAgent]
        )

        // MARK: - A server

        @Test func aFailedSetupIsToldAndRunAgainStartsTheAgentWithItsTask() async throws {
            let command = "echo SECRET-$PWD; test -e ../go || exit 7"
            let server = try await Self.server(setup: command)
            try await server.tell(preferences: Self.allows(server, command))
            let phone = try await Phone(server)
            #expect(phone.first.isEmpty)
            let workspace = try await phone.begin()
            let told = try await phone.hear { $0.agent == .held }
            #expect(told.last == Self.held)
            #expect(told.dropLast().allSatisfy { $0.agent == .comes })
            #expect(Self.agents(of: server).isEmpty)

            let late = try await Phone(server, project: phone.project)
            let kept = late.first
            #expect(kept.map(\.address) == [workspace] && kept.map(\.setup) == [Self.held])

            let folder = try #require(await server.engine.isolated { $0.creations.starts.setups.keys.first })
            let go = URL(filePath: folder).deletingLastPathComponent().appending(path: "go")
            try Data().write(to: go)
            let call = ProjectsCall.actOnSetup(workspace, .runAgain)
            let method = RPCMethod<ProjectsCall, Empty>(call.method, changesState: call.changesState)
            let key = UUID()
            for _ in 0..<2 { _ = try await phone.client.call(method, call, requestKey: key) }
            let again = try await phone.hear { $0.agent == nil }
            #expect(again.last == WorkspaceSetup(.succeeded))
            let agents = Self.agents(of: server)
            #expect(agents.count == 1 && agents.first?.command?.last == Self.task)

            try Self.requireNoLeak(
                in: phone.heard + late.heard,
                of: server,
                command: ["SECRET", "echo", "exit 7", "../go"]
            )
            await server.finish()
        }

        @Test func startAgentGoesOnWithoutTheSetupOnce() async throws {
            let server = try await Self.server(setup: "exit 7")
            try await server.tell(preferences: Self.allows(server, "exit 7"))
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            _ = try await phone.hear { $0.agent == .held }
            try await phone.act(.startAgent, on: workspace)
            await #expect(throws: HostError.refused(.setupMovedOn)) { try await phone.act(.startAgent, on: workspace) }
            await #expect(throws: HostError.refused(.setupMovedOn)) { try await phone.act(.runAgain, on: workspace) }
            let told = try await phone.hear { $0.agent == nil }
            #expect(told.last?.state == .failed && told.last?.actions == [])
            #expect(Self.agents(of: server).map { $0.command?.last } == [Self.task])
            await server.finish()
        }

        @Test func aStoppedSetupHoldsTheAgentAndADeletedWorkspaceIsGone() async throws {
            let server = try await Self.server(setup: "sleep 600")
            try await server.tell(preferences: Self.allows(server, "sleep 600"))
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            #expect(try await phone.hear { $0.state == .running }.last?.actions == [.stop])
            try await phone.act(.stop, on: workspace)
            let stopped = WorkspaceSetup(.stopped, agent: .held, actions: [.runAgain, .startAgent])
            #expect(try await phone.hear { $0.agent == .held }.last == stopped)
            #expect(Self.agents(of: server).isEmpty)

            let folder = try #require(await server.engine.isolated { $0.creations.starts.setups.keys.first })
            await server.engine.isolated {
                $0.creations.forgetWaitingSetup(at: URL(filePath: folder, directoryHint: .isDirectory), on: $0)
            }
            #expect(try await phone.hearGone())
            await server.finish()
        }

        @Test(arguments: [true, false])
        func aSetupWaitsForTheMacAndNoDeviceAllowsIt(isAllowed: Bool) async throws {
            let command = "echo SECRET"
            let server = try await Self.server(setup: command)
            try await server.tell()
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            let waits = WorkspaceSetup(.waitsForApproval, agent: .comes)
            #expect(try await phone.hear { $0.state == .waitsForApproval }.last == waits)
            for action in [WorkspaceSetup.Action.runAgain, .startAgent, .stop, .init(rawValue: "approve")] {
                await #expect(throws: HostError.refused(.setupMovedOn)) { try await phone.act(action, on: workspace) }
            }
            let answers = MacAgentSettings(
                canCreateWorkspaces: true,
                branchTypes: [],
                projects: [Self.allows(server, command)]
            )
            await #expect(throws: HostError.unauthorized) { try await phone.client.call(.agentSettings, answers) }
            #expect(await server.engine.isolated { $0.creations.starts.waiting.count } == 1)
            #expect(Self.agents(of: server).isEmpty)
            var answered = Self.allows(server, command)
            if !isAllowed { swap(&answered.approvedCommands, &answered.skippedCommands) }
            try await server.tell(preferences: answered)
            let state: WorkspaceSetup.State = isAllowed ? .succeeded : .skipped
            #expect(try await phone.hear { $0.agent == nil }.last == WorkspaceSetup(state))
            #expect(Self.agents(of: server).map { $0.command?.last } == [Self.task])
            try Self.requireNoLeak(in: phone.heard, of: server, command: ["SECRET", "echo"])
            await server.finish()
        }

        @Test func aSetupCutShortByARestartHoldsTheAgentWithItsTask() async throws {
            let server = try await Self.server(setup: "test -e ../go || sleep 600", keepsState: true)
            try await server.tell(preferences: Self.allows(server, "test -e ../go || sleep 600"))
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            _ = try await phone.hear { $0.state == .running }

            let restarted = server.restartedEngine()
            await restarted.useAgentFiles(
                .claude(
                    hookURL: "http://127.0.0.1:4100/hook",
                    token: "t",
                    settings: server.root.appending(path: "support/claude-hooks.json"),
                    mcpConfig: nil
                ),
                for: .claude
            )
            #expect(await eventually { await restarted.isolated { !$0.setups.shown.isEmpty } })
            let back = try await Phone(server, engine: restarted, project: phone.project)
            let kept = back.first
            #expect(kept.map(\.address) == [workspace])
            #expect(kept.first?.setup == .cutShort(holdsAgent: true))
            #expect(kept.first?.setup.state == .stopped && kept.first?.setup.actions == [.runAgain, .startAgent])
            try await back.act(.startAgent, on: workspace)
            _ = try await back.hear { $0.agent == nil }
            #expect(Self.agents(of: server).map { $0.command?.last } == [Self.task])
            await server.finish()
        }

        @Test func anAgentThatGoesOnWithoutACommandLeavesNoSetupBehind() async throws {
            let server = try await ToolServer()
            var asked = ProjectPreferences(root: server.repository)
            asked.ask([.setup: "true"])
            try await server.tell(preferences: asked)
            let phone = try await Phone(server)
            _ = try await phone.begin()
            _ = try await phone.hear { $0.state == .waitsForApproval }
            try await server.tell(preferences: ProjectPreferences(root: server.repository))
            #expect(try await phone.hearGone())
            #expect(Self.agents(of: server).map { $0.command?.last } == [Self.task])
            await server.finish()
        }

        @Test func runAgainOfASetupTakenAwayLeavesNoSetupBehind() async throws {
            let server = try await ToolServer()
            var preferences = ProjectPreferences(root: server.repository)
            preferences.setupCommand = "exit 7"
            try await server.tell(preferences: preferences)
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            _ = try await phone.hear { $0.agent == .held }
            preferences.setupCommand = nil
            try await server.tell(preferences: preferences)
            try await phone.act(.runAgain, on: workspace)
            #expect(try await phone.hearGone())
            #expect(Self.agents(of: server).count == 1)
            await server.finish()
        }

        @Test func aSetupAnAgentRunsThereKeepsTheDeviceFromASecond() async throws {
            let command = "test -e ../go && sleep 600; exit 7"
            let server = try await Self.server(setup: command)
            try await server.tell(preferences: Self.allows(server, command))
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            _ = try await phone.hear { $0.agent == .held }
            let folder = try #require(await server.engine.isolated { $0.creations.starts.setups.keys.first })
            try Data().write(to: URL(filePath: folder).deletingLastPathComponent().appending(path: "go"))
            async let ran = server.call("run_workspace_setup", #"{"workspace":"cart"}"#)
            #expect(await eventually { await server.engine.isolated { $0.runningSetups()[folder] != nil } })
            for action in [WorkspaceSetup.Action.runAgain, .startAgent] {
                await #expect(throws: HostError.busy(.setupRunning)) { try await phone.act(action, on: workspace) }
            }
            await server.engine.isolated { $0.stopSetup(at: folder) }
            #expect(await ran.isError == false)
            #expect(Self.agents(of: server).isEmpty)
            await server.finish()
        }

        @Test func aFolderOfSeveralNamesTheProjectsThatFailed() async throws {
            let server = try await ToolServer(projects: ["api": #"{"setup":"exit 7"}"#, "web": #"{"setup":"true"}"#])
            let members = [("api", "exit 7"), ("web", "true")].map { name, command in
                var preferences = ProjectPreferences(
                    root: server.repository.appending(path: name, directoryHint: .isDirectory)
                )
                preferences.approvedCommands = [WorkspaceCommands(setup: command, teardown: nil)]
                return preferences
            }
            try await server.tell(also: members)
            let made = await server.create(#"[{"task":"\#(Self.task)","name":"cart","projects":["api","web"]}]"#)
            #expect(!made.isError, "\(made.text)")
            var expected = Self.held
            expected.projects = ["api"]
            let setup = { await server.engine.isolated { $0.creations.starts.setups.first } }
            #expect(await eventually { await setup()?.value.setup.agent == .held })
            #expect(await setup()?.value.setup == expected)
            let folder = try #require(await setup()?.key)
            let isTaken = await server.engine.isolated {
                (try? $0.creations.act(.startAgent, onSetupAt: folder, by: nil, on: $0)) != nil
            }
            #expect(isTaken)
            #expect(await eventually { await setup()?.value.setup.agent == nil })
            #expect(Self.agents(of: server).map { $0.command?.last } == [Self.task])
            await server.finish()
        }

        @Test func whatIsNoWorkspaceOfTheMachineIsNotFound() async throws {
            let server = try await Self.server(setup: "exit 7")
            try await server.tell(preferences: Self.allows(server, "exit 7"))
            let phone = try await Phone(server)
            let workspace = try await phone.begin()
            _ = try await phone.hear { $0.agent == .held }
            guard case .workspace(let project, let id) = workspace else { return }
            let others: [WorkspaceAddress] = [
                .workspace(project: project, id: UUID()), .workspace(project: ProjectID(), id: id),
                .main(project: project), .agent("main"), .agent("elsewhere"),
            ]
            for other in others {
                await #expect(throws: HostError.notFound) { try await phone.act(.startAgent, on: other) }
            }
            await #expect(throws: HostError.unauthorized) { try await HostProjects(client: phone.client).tell([]) }
            #expect(Self.agents(of: server).isEmpty)
            await server.finish()
        }

        // MARK: - This Mac

        @Test func theWindowOfThisMacTellsAndActs() async throws {
            let server = try await ToolServer(role: .userMac)
            let project = WindowProjects.Entry(
                id: ProjectID(),
                name: "Shop",
                path: server.repository,
                lastOpened: nil,
                isOpen: true
            )
            let window = HostProjects(client: server.client)
            try await window.tell(WindowProjects(projects: [project], agents: [.claude]))
            let made = try await HostWorkspaceMaker(client: server.client).create(
                WorkspaceOptions(name: "ws-1", base: "main"),
                in: server.repository,
                layout: try await HostWorkspaceMaker(client: server.client).layout(
                    for: server.repository,
                    root: server.root.appending(path: "workspaces", directoryHint: .isDirectory),
                    inRepositoryFolder: ".worktrees",
                    isRepository: true
                ),
                preferences: ProjectPreferences(root: server.repository),
                events: { _ in }
            )
            let phone = try await Phone(server, project: project.id)
            #expect(phone.first.isEmpty)
            let told = ToldSetup(project: project.id, folder: made.workspace.path, id: nil, setup: Self.held)
            let nowhere = ToldSetup(project: project.id, folder: server.root, id: nil, setup: Self.held)
            try await window.tell([told, nowhere])
            #expect(try await phone.hear { _ in true } == [Self.held])
            let id = try #require(await server.engine.isolated { $0.setups.shown.keys.first })
            let workspace = WorkspaceAddress.workspace(project: project.id, id: id)

            await #expect(throws: HostError.refused(.windowGone)) { try await phone.act(.runAgain, on: workspace) }
            await #expect(throws: HostError.refused(.setupMovedOn)) { try await phone.act(.stop, on: workspace) }
            let (ready, isReady) = AsyncStream<Void>.makeStream()
            let asked = Mutex<[WorkspaceToolApply.ActOnSetup]>([])
            let answers = Task { [client = server.client] in
                for await delivery in client.follow([.agentStarts], afterLag: .fromSnapshots) {
                    isReady.yield()
                    guard case .event(let event) = delivery, case .windowApply(let apply) = event.body,
                        case .actOnSetup(let act) = apply.apply
                    else { continue }
                    let isDone = asked.withLock { asked in
                        asked.append(act)
                        return asked.count == 1
                    }
                    _ = try? await client.call(
                        .agentApplied,
                        WorkspaceToolApplied(id: act.id, outcome: .setupActedOn(isDone))
                    )
                }
            }
            for await _ in ready { break }
            try await phone.act(.runAgain, on: workspace)
            await #expect(throws: HostError.refused(.setupMovedOn)) { try await phone.act(.startAgent, on: workspace) }
            let acts = asked.withLock { $0 }
            #expect(acts.map(\.action) == [.runAgain, .startAgent])
            #expect(acts.allSatisfy { PathKey.normalized($0.workspace) == PathKey.normalized(made.workspace.path) })

            answers.cancel()
            try await window.tell([ToldSetup]())
            #expect(try await phone.hearGone())
            await server.finish()
        }
    }
#endif
