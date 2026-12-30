import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

#if DEBUG
    @Suite("What a device set going stops once it is removed", .hangGuard)
    struct RemovedDeviceWorkTests {
        // MARK: - This Mac

        /// Answers what the engine asks of the window, by hand.
        private final class AskedWindow: Sendable {
            private let asked = Mutex<[WorkspaceToolApply.BeginAgent]>([])

            var begun: [WorkspaceToolApply.BeginAgent] { asked.withLock { $0 } }

            func follow(_ window: HostClient) async -> Task<Void, Never> {
                let (ready, isReady) = AsyncStream<Void>.makeStream()
                let task = Task { [weak self] in
                    for await delivery in window.follow([.agentStarts], afterLag: .fromSnapshots) {
                        isReady.yield()
                        guard case .event(let event) = delivery, case .windowApply(let apply) = event.body,
                            case .beginAgent(let begin) = apply.apply
                        else { continue }
                        self?.asked.withLock { $0.append(begin) }
                    }
                }
                for await _ in ready { break }
                return task
            }
        }

        @Test("The text of a removed device reaches no agent, neither the one being opened nor in the queue behind it")
        func textsOnTheirWay() async throws {
            let repository = try await TempRepository()
            let session = try #require(HostSuites.TerminalConformanceTests.agent([]).sessionID)
            let inbox = FakeInbox()
            let summary = SessionSummary(
                id: session,
                agent: .fake,
                cwd: repository.url,
                title: "Cart",
                titleSource: .custom,
                branch: nil,
                messageCount: nil,
                startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: 0),
                isHeadless: false,
                transcript: repository.url
            )
            let mac = try await MacWithDevices(
                agent: .fake.beside(FakeHostAdapter(summaries: [summary], inbox: inbox)),
                terminals: PlayedAgentTerminals()
            )
            let shop = WindowProjects.Entry(
                id: ProjectID(),
                name: "Shop",
                path: repository.url,
                lastOpened: nil,
                isOpen: true
            )
            try await HostProjects(client: mac.window).tell(WindowProjects(projects: [shop], agents: [.fake]))
            let window = AskedWindow()
            let following = await window.follow(mac.window)
            defer { following.cancel() }
            let gone = try await mac.pair(try mac.phone("Gone"))
            let stays = try await mac.pair(try mac.phone("Stays"))
            let device = { (id: String) in HostEngine.Peer.device(HostEngine.DeviceID(rawValue: id)) }
            let lost = try await MacWithDevices.client(of: mac.host, as: device(gone.id))
            let kept = try await MacWithDevices.client(of: mac.host, as: device(stays.id))
            let what = AgentBeginning.session(AgentSession(agent: .fake, id: session), in: .project(shop.id))

            let first = Task { try await lost.call(.agentBegin, AgentBeginParams(what: what, text: "First")) }
            #expect(await eventually { window.begun.count == 1 })
            #expect(window.begun.first?.device == gone.id)
            let second = Task { try await lost.call(.agentBegin, AgentBeginParams(what: what, text: "Second")) }
            let own = Task { try await kept.call(.agentBegin, AgentBeginParams(what: what, text: "Mine")) }
            for _ in 0..<200 { await Task.yield() }
            try await mac.call(.remove(device: gone.id))

            let pane = UUID().uuidString.lowercased()
            try await mac.window.startAgent(.fake, in: pane)
            let started = AgentUnderTest.fake.request(.sessionStarted, session: session, pane: pane)
            _ = await mac.host.engine.receiveHook(started)
            let begun = WorkspaceToolApplied.BegunInWindow(agentID: pane, folder: nil, name: nil)
            let told = WorkspaceToolApplied(id: try #require(window.begun.first).id, outcome: .agentBegun(begun))
            _ = try await mac.window.call(.agentApplied, told)

            guard case .begun(let agent) = try await own.value else {
                Issue.record("Nothing began for the device that stays")
                return
            }
            #expect(agent.agentID == pane && agent.isTextTaken)
            // Whatever of the removed device was behind it has had its turn once this one ends.
            _ = try await kept.call(.agentBegin, AgentBeginParams(what: what, text: "Last"))
            #expect(inbox.texts(of: pane) == ["Mine", "Last"] && window.begun.count == 1)
            for task in [first, second] { task.cancel() }
        }

        // MARK: - A server

        private static let task = "Fix the cart, then tell me"

        private struct Trusted {
            let files: ServerDeviceFiles
            let mac: TrustedMac
            let devices: [HostEngine.DeviceID]

            init(in folder: URL) throws {
                let cryptography = SwiftCryptography()
                let signing = { try cryptography.publicKey(of: cryptography.newSigningKey()) }
                let agreement = { try cryptography.publicKey(of: cryptography.newAgreementKey()) }
                let macRelay = try signing()
                let mac = TrustedMac(
                    owner: try signing(),
                    devices: try ["Gone", "Stays"].map { name in
                        TrustedMac.Device(
                            name: PlainLine(name),
                            link: try agreement(),
                            relay: try signing(),
                            push: try agreement(),
                            mac: macRelay
                        )
                    }
                )
                self.mac = mac
                devices = mac.devices.map { HostEngine.DeviceID(rawValue: mac.keys(of: $0).room(cryptography).hex) }
                files = ServerDeviceFiles(folder: folder)
                try files.macsFile.write(ServerDeviceFiles.Macs(macs: [mac]))
            }

            func removeFirst(on engine: HostEngine) async throws {
                var left = mac
                left.devices.removeFirst()
                try files.macsFile.write(ServerDeviceFiles.Macs(macs: [left]))
                let gone = devices[0]
                #expect(await eventually { await engine.isolated { $0.isRemoved(gone) } })
            }
        }

        private func setup(on engine: HostEngine) async -> WorkspaceSetup? {
            await engine.isolated { $0.creations.starts.setups.values.first?.setup }
        }

        @Test(
            "A workspace a removed device began keeps its task and starts its agent only by hand",
            arguments: [false, true]
        )
        func waitsForTheUser(restarts: Bool) async throws {
            let folder = try TempFolder()
            let trusted = try Trusted(in: folder.url)
            let command = "echo ready"
            let server = try await ToolServer(
                setupFile: #"{"setup":"echo ready"}"#,
                keepsState: true,
                devices: DeviceParts(trusted: trusted.files, proxy: { nil })
            )
            try await server.tell()
            let gone = trusted.devices[0]
            #expect(await eventually { await server.engine.isolated { !$0.isRemoved(gone) } })
            let place = try await HostPlaces(client: server.client).open(
                ProjectID(),
                at: PathKey.plain(server.repository)
            )
            let phone = try await Self.client(of: server.engine, as: gone)
            let what = AgentBeginning.newWorkspace(project: place.project)
            let params = AgentBeginParams(what: what, text: Self.task, name: "Cart")
            guard case .begun(let begun) = try await phone.call(.agentBegin, params) else {
                Issue.record("Nothing began")
                return
            }
            let workspace = try #require(begun.workspace)
            #expect(await eventually { await setup(on: server.engine)?.state == .waitsForApproval })

            let engine = restarts ? server.restartedEngine() : server.engine
            if restarts {
                await engine.useAgentFiles(
                    .claude(
                        hookURL: "http://127.0.0.1:4100/hook",
                        token: "t",
                        settings: server.root.appending(path: "support/claude-hooks.json"),
                        mcpConfig: nil
                    ),
                    for: .claude
                )
                let other = trusted.devices[1]
                #expect(await eventually { await engine.isolated { !$0.isRemoved(other) } })
            }
            try await trusted.removeFirst(on: engine)
            var allowed = ProjectPreferences(root: server.repository)
            allowed.approvedCommands = [WorkspaceCommands(setup: command, teardown: nil)]
            let window = try await Self.client(of: engine, as: nil)
            _ = try await window.call(
                .agentSettings,
                MacAgentSettings(canCreateWorkspaces: true, branchTypes: [], projects: [allowed])
            )
            let held = WorkspaceSetup(
                .succeeded,
                reason: WorkspaceCommandRun.deviceRemoved,
                agent: .held,
                actions: [.startAgent]
            )
            #expect(await eventually { await setup(on: engine) == held })
            #expect(server.terminals.opened.withLock { $0.isEmpty })

            let other = try await Self.client(of: engine, as: trusted.devices[1])
            try await HostProjects(client: other).act(.startAgent, onSetupOf: workspace)
            #expect(await eventually { server.terminals.opened.withLock { $0.count } == 1 })
            #expect(server.terminals.opened.withLock { $0.first?.command?.last } == Self.task)
            await server.finish()
        }

        @Test("What a device asked to run again is its own: removed meanwhile, the agent waits")
        func ranAgain() async throws {
            let folder = try TempFolder()
            let trusted = try Trusted(in: folder.url)
            let command = "test -e ../go || exit 7; while test ! -e ../end; do sleep 0.05; done"
            let server = try await ToolServer(devices: DeviceParts(trusted: trusted.files, proxy: { nil }))
            var preferences = ProjectPreferences(root: server.repository)
            preferences.setupCommand = command
            try await server.tell(preferences: preferences)
            _ = await server.create(#"[{"task":"\#(Self.task)","name":"cart"}]"#)
            #expect(await eventually { await setup(on: server.engine)?.agent == .held })
            let key = try #require(await server.engine.isolated { $0.creations.starts.setups.keys.first })
            let beside = URL(filePath: key).deletingLastPathComponent()
            try Data().write(to: beside.appending(path: "go"))
            let gone = trusted.devices[0]
            #expect(await eventually { await server.engine.isolated { !$0.isRemoved(gone) } })
            try await server.engine.isolated { engine in
                Result { () throws(HostError) in
                    try engine.creations.act(.runAgain, onSetupAt: key, by: gone, on: engine)
                }
            }.get()
            #expect(await eventually { await setup(on: server.engine)?.state == .running })
            try await trusted.removeFirst(on: server.engine)
            try Data().write(to: beside.appending(path: "end"))
            #expect(
                await eventually { await setup(on: server.engine)?.reason == WorkspaceCommandRun.deviceRemoved }
            )
            #expect(server.terminals.opened.withLock { $0.isEmpty })
            await server.finish()
        }

        private static func client(of engine: HostEngine, as device: HostEngine.DeviceID?) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: "test-build",
                    client: ClientInfo(kind: .ios, id: "phone", name: "Phone"),
                    requiresExactBuild: false
                )
            )
            _ = try await client.connect(over: await engine.connectInMemory(as: device.map { .device($0) } ?? .window))
            return client
        }
    }
#endif
