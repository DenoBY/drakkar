import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DeviceCallsTests {
    @Test(arguments: [HostEngine.Role.userMac, .server])
    func everyClosedCallIsRefused(role: HostEngine.Role) async throws {
        let calls = try ProtocolNames.calls()
        #expect(DeviceRights.calls.isSubset(of: calls))
        #expect(calls.isSuperset(of: ["host.shutdown", "agentSetup.auth.setToken", "terminal.open", "search.text"]))
        let unknown = [
            "nobody.knows", "Backlog.load", "backlog.Load", "backlog.load.", "backlog", "", "agent.tools",
            " power.status",
            "automation.request.allow", "automation.request.", "automation.reques", "power.status\u{0}",
        ]
        let host = InProcessHost(role: role)
        let device = try await host.client(as: .oneDevice)
        for name in calls.subtracting(DeviceRights.calls).sorted() + unknown {
            await #expect(throws: HostError.unauthorized, "\(name)") {
                _ = try await device.call(RPCMethod<Empty, Empty>(name, changesState: false), Empty())
            }
        }
        _ = try await HostPower(client: device).status()
    }

    @Test func closedCallIsAnsweredBeforeItsParamsCome() async throws {
        let host = InProcessHost()
        let device = try await RawDevice(host)
        var request = RPCRequest<Empty?>(id: RequestID(rawValue: 2), method: "terminal.open", params: nil)
        request.paramsUpload = 77
        #expect(try await device.answer(to: request).error.data == .unauthorized)
    }

    @Test func nothingIsOpenBeforeTheHandshake() async throws {
        let host = InProcessHost()
        let device = try await RawDevice(host, introduced: false)
        let request = RPCRequest(id: RequestID(rawValue: 1), method: "power.status", params: PowerCall.status)
        #expect(try await device.answer(to: request).error.data == .unauthorized)
    }

    @Test func openNameDoesNotCarryTheParamsOfAClosedCall() async throws {
        let host = InProcessHost(automations: .idle())
        let project = try await host.knownProject()
        let device = try await host.client(as: .oneDevice)
        func refused(_ name: String, _ params: some Codable & Sendable) async {
            await #expect(throws: HostError.self, "\(name)") {
                _ = try await device.call(RPCMethod<_, JSONValue>(name, changesState: false), params)
            }
        }
        await refused("review.notes.load", ReviewNotesCall.forget(project: project))
        await refused("backlog.load", BacklogCall.position(project: project))
        await refused("places.list", PlaceCall.info(path: "/"))
        await refused("workspace.list", WorkspaceCall.groupsLoad)
        await refused("automation.list", AutomationCall.mode)
        await refused("inbox.delete", InboxCall.list)
        await refused("power.status", PowerCall.keepAwake(enabled: true))
    }

    @Test func largeRequestIsRefusedAndTheConnectionStays() async throws {
        let host = InProcessHost()
        let project = try await host.knownProject()
        let device = try await host.client(as: .oneDevice)
        let window = try await host.client(as: .window)
        func add(_ bytes: Int, by client: HostClient) async throws {
            let task = BacklogTask(
                number: 1,
                title: "t",
                body: String(repeating: "b", count: bytes),
                createdAt: Date(timeIntervalSince1970: 0)
            )
            let call = BacklogCall.change(
                project: project,
                changes: BacklogChanges(tasks: [.added(task, after: nil)], nextNumber: 2)
            )
            let _: BacklogChangeAnswer = try await client.call(RPCMethod(call.method, changesState: true), call)
        }
        await #expect(throws: HostError.refused(.tooLarge)) {
            try await add(DeviceRights.largestRequest, by: device)
        }
        try await add(DeviceRights.largestRequest / 2, by: device)
        try await add(DeviceRights.largestRequest, by: window)
    }

    @Test func requestKeyGivesNobodyAnothersAnswer() async throws {
        let host = InProcessHost(automations: .idle())
        let window = try await host.client(as: .window)
        let device = try await host.client(as: .oneDevice)
        let again = try await host.client(as: .oneDevice)
        let other = try await host.client(as: .otherDevice)
        let key = UUID()
        func ask(_ client: HostClient) async throws -> UUID {
            let call = AutomationCall.request(.stopAll)
            let method = RPCMethod<AutomationCall, AutomationRequest>(call.method, changesState: true)
            return try await client.call(method, call, requestKey: key).id
        }
        let asked = [try await ask(window), try await ask(device), try await ask(other)]
        #expect(Set(asked).count == 3)
        #expect(try await ask(window) == asked[0])
        #expect(try await ask(again) == asked[1])
        let deletion = InboxCall.delete(id: UUID())
        let deleted: InboxTrashedItem = try await device.call(
            RPCMethod(deletion.method, changesState: true),
            deletion,
            requestKey: key
        )
        #expect(deleted.trashed == nil)
    }

    @Test func connectionOfADeviceIsNotTheOneItNames() {
        let connection = UUID()
        let peers: [HostEngine.Peer] = [
            .window, .oneDevice, .otherDevice,
        ]
        #expect(Set(peers.map { $0.origin(of: connection) }).count == 3)
        #expect(HostEngine.Peer.socket.origin(of: connection) == connection.uuidString)
    }
}

@Suite(.hangGuard)
struct DeviceParamsTests {
    @Test func projectIsOneTheHostKnowsByteForByte() async throws {
        let folder = try TempFolder()
        let root = try folder.folder("app")
        for other in ["app-2", "app/sub", "link-target"] { _ = try folder.folder(other) }
        let link = folder.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let host = InProcessHost()
        let accented = URL(filePath: "/nowhere/caf\u{E9}", directoryHint: .isDirectory)
        let spelled = PathKey.plain(accented)
        let respelled = ["/nowhere/caf\u{E9}", "/nowhere/cafe\u{301}"].first { !$0.utf8.elementsEqual(spelled.utf8) }
        await host.know(root)
        await host.know(accented)
        let device = try await host.client(as: .oneDevice)
        let path = PathKey.plain(root)
        let calls: [@Sendable (String) -> any NamedParams] = [
            { BacklogCall.load(project: $0) },
            { .change(project: $0, changes: BacklogChanges(tasks: [], nextNumber: 1)) as BacklogCall },
            { ReviewNotesCall.load(project: $0) },
            { .change(project: $0, changes: ReviewNotesChanges(from: [:], to: [:])) as ReviewNotesCall },
        ]
        for call in calls {
            for known in Set([path, PathKey.normalized(root), spelled]) {
                try await device.send(call(known))
            }
            for strange in [
                path + "-2", path + "/sub", path + "/", path + "/../app", path + "/.", PathKey.plain(link),
                PathKey.plain(folder.url), "/", "", "~", "app", try #require(respelled), path.uppercased(),
            ] {
                await #expect(throws: HostError.notFound, "\(strange)") { try await device.send(call(strange)) }
            }
        }
        let window = try await host.client(as: .window)
        try await window.send(BacklogCall.load(project: path + "-2"))
    }

    @Test func workspacesAreListedForAKnownProjectAndNoteOnlyItsOwnCopies() async throws {
        let repository = try await TempRepository()
        try repository.write("README.md", "readme")
        _ = try await repository.commitAll("initial")
        let workspace = repository.sibling("ws-1")
        _ = try await TempRepository.git(
            ["worktree", "add", "--quiet", "-b", "ws-1", workspace.path(percentEncoded: false)],
            in: repository.url
        )
        let host = InProcessHost()
        await host.know(repository.url)
        let device = try await host.client(as: .oneDevice)
        let list = { WorkspaceCall.list(project: $0) }
        let opened = try await device.open(
            RPCMethod<WorkspaceCall, StreamedAnswer>("workspace.list", changesState: false),
            list(repository.url)
        )
        #expect(try await StreamedAnswer.read(WorkspaceList.self, from: opened.stream).inventory.entries.count == 2)
        for strange in [workspace, repository.url.deletingLastPathComponent(), repository.url.appending(path: "../x")] {
            await #expect(throws: HostError.notFound) { try await device.send(list(strange)) }
        }

        // Its following is no window's, which would clean merged children up itself.
        let followers = await host.engine.lists.followers(of: repository.url)
        #expect(followers.count == 1)
        for origin in followers { #expect(await !host.engine.appliesWindowActions(origin)) }

        let project = PathKey.normalized(repository.url)
        func note(_ copy: String) -> ReviewNotesCall {
            let note = LineNote(
                note: ReviewNote(path: "README.md", line: 1, code: "readme", text: "why"),
                onRemovedLine: false
            )
            return .change(
                project: project,
                changes: ReviewNotesChanges(from: [:], to: [copy: CopyReviewNotes(notes: [note])])
            )
        }
        try await device.send(note(project))
        try await device.send(note(PathKey.normalized(workspace)))
        for strange in [PathKey.normalized(workspace) + "0", "/etc", PathKey.normalized(workspace) + "/../ws-1"] {
            await #expect(throws: HostError.notFound) { try await device.send(note(strange)) }
        }
    }

    @Test func automationIsAskedReadAndRestoredOnlyAsAllowed() async throws {
        let host = InProcessHost(automations: .idle())
        let device = try await host.client(as: .oneDevice)
        let id = UUID()
        for action: AutomationRequest.Action in [
            .startTask(AutomationTaskRequest(runID: id, title: "t", prompt: "p")), .showItem(id),
            .adoptSchedule(automationID: id, lastRun: nil, since: nil),
        ] {
            await #expect(throws: HostError.unauthorized) { try await device.send(AutomationCall.request(action)) }
        }
        try await device.send(AutomationCall.request(.runNow(automationID: id)))
        let window = try await host.client(as: .window)
        let requests = AutomationCall.requests
        let opened = try await window.open(
            RPCMethod<AutomationCall, StreamedAnswer>(requests.method, changesState: false),
            requests
        )
        let waiting = try await StreamedAnswer.read([AutomationRequest].self, from: opened.stream)
        #expect(waiting.map(\.action) == [.runNow(automationID: id)])

        for path in ["data/token.json", "automation.json", "./PROMPT.md", "../x/PROMPT.md", ""] {
            await #expect(throws: HostError.unauthorized) {
                try await device.send(AutomationCall.read(slug: "daily", path: path))
            }
        }
        await #expect(throws: HostError.automation(.refused(reason: "PROMPT.md can't be opened."))) {
            try await device.send(AutomationCall.read(slug: "daily", path: "PROMPT.md"))
        }
        await #expect(throws: HostError.unauthorized) {
            try await device.send(InboxCall.restore(id: id, trashed: "/trash/link/../item.json"))
        }
    }
}

@Suite(.hangGuard)
struct DeviceEventsTests {
    @Test func subscriptionWithOneClosedTopicTakesNone() async throws {
        let host = InProcessHost()
        let device = try await RawDevice(host)
        let strange = ["nobody", "Backlog", "backlog ", ""].map(EventTopic.init(rawValue:))
        let closed = try ProtocolNames.topics().subtracting(DeviceRights.topics)
        #expect(closed.isSuperset(of: [.connectionBook, .flows, .preferences]))
        for topic in closed.union(strange) {
            for topics: Set<EventTopic> in [[topic], [topic, .backlog]] {
                let request = RPCRequest(
                    id: RequestID(rawValue: 2),
                    method: "events.subscribe",
                    params: EventsSubscribeParams(topics: topics, since: nil)
                )
                #expect(try await device.answer(to: request).error.data == .unauthorized, "\(topic.rawValue)")
            }
        }
        await host.engine.publish(.changed(.backlog, kind: "backlog.change", origin: nil), key: "/p")
        let power = RPCRequest(id: RequestID(rawValue: 3), method: "power.status", params: PowerCall.status)
        // The next message is the answer, not the event.
        #expect(try await device.next(after: power).contains(#""id":3"#))
    }

    @Test func removedFoldersAreToldToWindowsAlone() async throws {
        let host = InProcessHost()
        let device = try await host.client(as: .oneDevice)
        let window = try await host.client(as: .window)
        var heard = await device.events([.workspaces]).makeAsyncIterator()
        var shown = await window.events([.workspaces]).makeAsyncIterator()
        let start = try #require(try await heard.next())
        _ = try await shown.next()
        let purge = HostEventBody.trashPurged(TrashPurge(batches: [UUID()], result: PurgeResult()))
        let change = HostEventBody.changed(.workspaces, kind: "workspace.settings.save", origin: nil)
        await host.engine.publish(purge, key: "a")
        await host.engine.publish(change, key: "b")
        func next(_ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator) async throws
            -> HostEventBody?
        {
            guard case .event(let event) = try await deliveries.next() else { return nil }
            return event.body
        }
        #expect(try await next(&heard) == change)
        #expect(try await next(&shown) == purge)
        let back = try await host.client(as: .oneDevice)
        var missed = await back.events([.workspaces], after: start.position).makeAsyncIterator()
        #expect(try await next(&missed) == change)
    }

    #if DEBUG
        @Test func deviceAnswersAsksAndGetsNoWindowActions() async throws {
            let source = FakeAskSource()
            let host = InProcessHost(
                role: .server,
                platform: RecordingPlatform(),
                agent: .fake.beside(FakeHostAdapter(asks: source, askHooks: nil)),
                liveSessions: { AsyncStream { _ in } }
            )
            let window = try await host.client(as: .window)
            #expect(source.answerable.last == false)
            let device = try await host.client(as: .oneDevice)
            #expect(source.answerable.last == true)
            _ = await host.engine.receiveHook(
                AgentUnderTest.fake.request(.sessionStarted, session: "s-1", pane: "pane-1")
            )
            var asks = await device.events([.pendingAsks, .workspaces]).makeAsyncIterator()
            var shown = await window.events([.workspaces]).makeAsyncIterator()
            _ = try await (asks.next(), shown.next())
            #expect(await host.engine.subscribers(of: .workspaces) == [window.connectionID.uuidString])

            func ask() -> PendingAsk {
                PendingAsk(
                    agent: .fake,
                    seat: AgentSeat(pane: "pane-1", session: "s-1"),
                    receivedAt: Date(timeIntervalSince1970: 0),
                    content: .permission(.init(tool: "Shell", subject: .command(.init("ls")))),
                    offers: [.allow, .deny]
                )
            }
            let (answered, returned) = (ask(), ask())
            let deliveries = [FakeAskDelivery(), FakeAskDelivery()]
            source.tell(answered, to: deliveries[0])
            source.tell(returned, to: deliveries[1])
            for expected in [answered, returned] {
                guard case .event(let event) = try await asks.next(), case .askAppeared(let told) = event.body else {
                    Issue.record("The device heard no ask")
                    return
                }
                #expect(told.id == expected.id)
            }
            #expect(try await device.pendingAsk(answered.id).id == answered.id)
            let answer = PendingAskAnswerParams(id: answered.id, answer: .allow)
            #expect(try await device.call(.agentAnswerAsk, answer) == .accepted)
            #expect(deliveries[0].answers == [.allow])
            let socket = try await host.client(as: .socket)
            _ = try await socket.call(.agentReturnAsk, PendingAskParams(id: returned.id))
            #expect(deliveries[1].releases == 1)
            await device.disconnect()
            #expect(await eventually { source.answerable.last == false })
        }
    #endif
}

extension HostEngine.Peer {
    fileprivate static let oneDevice = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))
    fileprivate static let otherDevice = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "other"))
}

private protocol NamedParams: Codable, Sendable {
    var method: String { get }
}

extension BacklogCall: NamedParams {}
extension ReviewNotesCall: NamedParams {}
extension AutomationCall: NamedParams {}
extension InboxCall: NamedParams {}
extension WorkspaceCall: NamedParams {}

extension HostClient {
    fileprivate func send(_ call: some NamedParams) async throws(HostError) {
        let _: JSONValue = try await self.call(RPCMethod(call.method, changesState: false), call)
    }
}

extension InProcessHost {
    fileprivate func client(as peer: HostEngine.Peer) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: identity.build,
                client: ClientInfo(kind: .ios, id: "device", name: "Device"),
                requiresExactBuild: false
            )
        )
        _ = try await client.connect(over: await engine.connectInMemory(as: peer))
        return client
    }

    fileprivate func know(_ project: URL) async {
        await engine.lists.laidOut(
            project,
            as: WorktreeLayout(root: project.deletingLastPathComponent(), repoKey: "workspaces")
        )
    }

    fileprivate func knownProject() async throws -> String {
        let project = "/nowhere/\(UUID().uuidString)"
        await know(URL(filePath: project, directoryHint: .isDirectory))
        return project
    }
}

private actor RawDevice {
    private let connection: FrameConnection
    private var messages: AsyncStream<[UInt8]>.AsyncIterator

    init(_ host: InProcessHost, introduced: Bool = true) async throws {
        let transport = await host.engine.connectInMemory(as: .oneDevice)
        connection = FrameConnection(transport: transport, role: .client)
        messages = connection.rpcMessages.makeAsyncIterator()
        await connection.start()
        guard introduced else { return }
        let params = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: "device",
            client: ClientInfo(kind: .ios, id: "device", name: "Device"),
            capabilities: [],
            connection: UUID()
        )
        _ = try await next(after: RPCRequest(id: RequestID(rawValue: 1), method: "host.initialize", params: params))
    }

    func next(after request: RPCRequest<some Codable & Sendable>) async throws -> String {
        try #require(String(bytes: try await message(after: request), encoding: .utf8))
    }

    func answer(to request: RPCRequest<some Codable & Sendable>) async throws -> RPCFailure {
        try RPCCoding.decode(RPCFailure.self, from: try await message(after: request))
    }

    private func message(after request: RPCRequest<some Codable & Sendable>) async throws -> [UInt8] {
        try connection.sendRPC(try RPCCoding.encode(request))
        var messages = messages
        let message = await messages.next(isolation: self)
        self.messages = messages
        return try #require(message)
    }
}
