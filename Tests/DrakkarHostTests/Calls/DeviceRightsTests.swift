import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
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

    @Test func outcomesAreKeptOfTheCallsThatChangeSomething() {
        let id = UUID()
        let run = AutomationRun(id: id, automationID: id, status: .done, startedAt: .distantPast)
        var changes: [String: Bool] = [
            RPCMethod.initialize.name: RPCMethod.initialize.changesState,
            RPCMethod.eventsSubscribe.name: RPCMethod.eventsSubscribe.changesState,
            RPCMethod.eventsUnsubscribe.name: RPCMethod.eventsUnsubscribe.changesState,
            RPCMethod.pushSettings.name: RPCMethod.pushSettings.changesState,
            RPCMethod.agentPendingAsk.name: RPCMethod.agentPendingAsk.changesState,
            RPCMethod.agentAnswerAsk.name: RPCMethod.agentAnswerAsk.changesState,
            RPCMethod.agentReturnAsk.name: RPCMethod.agentReturnAsk.changesState,
            RPCMethod.agentBegin.name: RPCMethod.agentBegin.changesState,
            RPCMethod.agentFileUpload.name: RPCMethod.agentFileUpload.changesState,
            RPCMethod.agentModelSet.name: RPCMethod.agentModelSet.changesState,
            RPCMethod.agentSay.name: RPCMethod.agentSay.changesState,
            RPCMethod.agentInterrupt.name: RPCMethod.agentInterrupt.changesState,
            RPCMethod.agentQueueSend.name: RPCMethod.agentQueueSend.changesState,
            RPCMethod.agentClose.name: RPCMethod.agentClose.changesState,
            RPCMethod.agentModels.name: RPCMethod.agentModels.changesState,
            // `StoreChanges` sends them so: the calls themselves do not say.
            "backlog.load": false, "backlog.change": true, "review.notes.load": false, "review.notes.change": true,
        ]
        changes.merge(
            [
                RPCMethod.terminalList.name: RPCMethod.terminalList.changesState,
                RPCMethod.terminalAttach.name: RPCMethod.terminalAttach.changesState,
                RPCMethod.terminalDetach.name: RPCMethod.terminalDetach.changesState,
                RPCMethod.terminalControlTake.name: RPCMethod.terminalControlTake.changesState,
                RPCMethod.terminalResize.name: RPCMethod.terminalResize.changesState,
                RPCMethod.terminalSnapshot.name: RPCMethod.terminalSnapshot.changesState,
                RPCMethod.terminalSignal.name: RPCMethod.terminalSignal.changesState,
                RPCMethod.terminalPasteUpload.name: RPCMethod.terminalPasteUpload.changesState,
            ]
        ) { $1 }
        for call in [AgentSetupCall.authStatus] { changes[call.method] = call.changesState }
        for call in [WorkspaceCall.list(project: URL(filePath: "/"))] { changes[call.method] = call.changesState }
        for call in [PlaceCall.list] { changes[call.method] = call.changesState }
        for call in [
            ConversationsCall.list(.running), .follow(.agent(""), id: id), .earlier(id: id),
            .item(id: id, revision: 0, number: 0), .stop(id: id), .rename(.agent(""), title: ""),
        ] { changes[call.method] = call.changesState }
        for call in [
            ChangesCall.summary(address: .agent("")), .list(address: .agent("")),
            .diff(address: .agent(""), path: ""), .content(address: .agent(""), path: ""),
        ] { changes[call.method] = call.changesState }
        for call in [
            ProjectsCall.list, .workspaces(project: ProjectID()), .agentWorktrees(under: .agent("")),
            .deleteFacts(.agent("")),
            .deleteWorkspace(.agent(""), agreed: WorkspaceDeleteAgreement(key: "")), .undoDelete(id: id),
            .renameWorkspace(.agent(""), name: ""), .actOnSetup(.agent(""), .stop),
        ] { changes[call.method] = call.changesState }
        for call in [
            InboxCall.list, .get(id: id), .delete(id: id), .restore(id: id, trashed: ""),
            .archive(id: id, isArchived: true), .markSeen(id: id), .rows(list: .inbox, after: nil),
            .takePoint(id: id, point: 0, by: .agent(at: .agent(""))), .freePoint(id: id, point: 0, backlogTask: 0),
        ] { changes[call.method] = call.changesState }
        for call in [NoticesCall.list(after: nil), .dismiss(ids: [])] { changes[call.method] = call.changesState }
        for call in [PowerCall.status] { changes[call.method] = call.changesState }
        for call in [
            AutomationCall.list, .read(slug: "", path: ""), .runs(id: id), .running, .find(run: id), .output(run: run),
            .result(run: run), .follow(run: run, id: id), .stopFollowing(id: id), .request(.stopAll),
        ] { changes[call.method] = call.changesState }
        #expect(Set(changes.keys) == DeviceRights.calls)
        #expect(Set(changes.filter { $0.value }.keys) == DeviceRights.changes)
    }

    @Test func readOfADeviceIsAnsweredAnewWhateverItsKey() async throws {
        let host = InProcessHost()
        let project = try await host.knownProject()
        let device = try await host.client(as: .oneDevice)
        let key = UUID()
        func titles() async throws -> [String] {
            let call = BacklogCall.load(project: project)
            let method = RPCMethod<BacklogCall, StreamedAnswer>(call.method, changesState: true)
            let opened = try await device.open(method, call, requestKey: key)
            return try await StreamedAnswer.read(Backlog.self, from: opened.stream).tasks.map(\.title)
        }
        #expect(try await titles().isEmpty)
        try await host.addTask("t", to: project)
        #expect(try await titles() == ["t"])
    }

    @Test func removedDeviceLeavesNoAnswersBehind() async throws {
        let host = InProcessHost(automations: .idle())
        let key = UUID()
        func ask(_ client: HostClient) async throws -> UUID {
            let call = AutomationCall.request(.stopAll)
            let method = RPCMethod<AutomationCall, AutomationRequest>(call.method, changesState: true)
            return try await client.call(method, call, requestKey: key).id
        }
        let first = try await ask(try await host.client(as: .oneDevice))
        #expect(try await ask(try await host.client(as: .oneDevice)) == first)
        await host.engine.disconnect(HostEngine.DeviceID(rawValue: "one"))
        #expect(try await ask(try await host.client(as: .oneDevice)) != first)
    }

    @Test func secondHandshakeOfADeviceIsRefused() async throws {
        let host = InProcessHost()
        let device = try await RawDevice(host)
        let other = UUID()
        #expect(try await device.answer(to: RawDevice.hello(2, as: other)).error.data == .unauthorized)
        #expect(await !host.engine.isConnected("one/\(other.uuidString)"))
        #expect(await host.engine.isConnected("one/\(device.name.uuidString)"))
        let power = RPCRequest(id: RequestID(rawValue: 3), method: "power.status", params: PowerCall.status)
        #expect(try await device.next(after: power).contains(#""id":3"#))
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
struct DeviceWorkTests {
    private static let running = RPCRequest(
        id: RequestID(rawValue: 1001),
        method: "automation.running",
        params: AutomationCall.running
    )

    private static func upload(_ number: Int) -> RPCRequest<Empty?> {
        let id = RequestID(rawValue: Int64(number))
        var request = RPCRequest<Empty?>(id: id, method: "automation.running", params: nil)
        request.paramsUpload = UInt32(number)
        return request
    }

    @Test func deviceHasOnlySoMuchUnderWayAndTheConnectionStays() async throws {
        let host = InProcessHost(automations: .idle())
        let device = try await RawDevice(host)
        for number in 0..<DeviceRights.mostWork { try await device.send(Self.upload(100 + number)) }
        for _ in 0..<2 {
            #expect(try await device.answer(to: Self.running).error.data == .refused(.tooMuchAtOnce))
        }
        let power = RPCRequest(id: RequestID(rawValue: 1000), method: "power.status", params: PowerCall.status)
        #expect(try await device.next(after: power).contains(#""id":1000"#))

        try await device.upload([UInt8](repeating: 32, count: DeviceRights.largestRequest + 1), on: 100)
        let refused = try RPCCoding.decode(RPCFailure.self, from: try await device.message())
        #expect(refused.error.data == .refused(.tooLarge))
        #expect(try await device.next(after: Self.running).contains("result"))
        try await device.upload(try RPCCoding.encode(Self.running), on: 101)
        #expect(try await device.text().contains("result"))
        for _ in 0..<2 * DeviceRights.mostWork {
            #expect(try await device.next(after: Self.running).contains("result"))
        }

        let window = try await RawDevice(host, as: .window)
        for number in 0...DeviceRights.mostWork { try await window.send(Self.upload(100 + number)) }
        #expect(try await window.next(after: Self.running).contains("result"))
    }

    @Test func deviceSendsOnlySoManyFilesAtOnceAndNoneToAShell() async throws {
        let pane = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
        let (session, shell) = (TerminalSessionID(rawValue: pane), TerminalSessionID(rawValue: "shell"))
        let terminals = PlayedAgentTerminals()
        terminals.running.withLock { running in
            running = [session, shell].map {
                TerminalSessionInfo(sessionId: $0, startedAt: Timestamp(Date(timeIntervalSince1970: 0)))
            }
        }
        let host = InProcessHost(
            platform: RecordingPlatform(terminals: terminals),
            liveSessions: { AsyncStream { _ in } }
        )
        try await host.client(as: .window).startAgent(in: pane)
        #expect(await eventually { await host.engine.isolated { !$0.agentTerminals.states.isEmpty } })
        let device = try await RawDevice(host)
        func paste(_ number: Int, into session: TerminalSessionID = session) -> RPCRequest<TerminalPasteParams> {
            RPCRequest(
                id: RequestID(rawValue: Int64(number)),
                method: RPCMethod.terminalPasteUpload.name,
                params: TerminalPasteParams(sessionId: session, name: "../a b.png", upload: UInt32(number))
            )
        }
        #expect(try await device.answer(to: paste(100, into: shell)).error.data == .notFound)
        var waiting = Set(101...101 + DeviceRights.mostFilesOnTheirWay)
        for number in waiting { try await device.send(paste(number)) }
        let refused = try RPCCoding.decode(RPCFailure.self, from: try await device.message())
        #expect(refused.error.data == .refused(.tooMuchAtOnce))
        waiting = waiting.filter { RequestID(rawValue: Int64($0)) != refused.id }
        for number in waiting.sorted() {
            try await device.upload([1, 2, 3], on: UInt32(number))
            let answer = try RPCCoding.decode(RPCSuccess<TerminalPaste>.self, from: try await device.message())
            #expect(answer.id == RequestID(rawValue: Int64(number)))
            #expect(answer.result.path == "/sessions/\(pane)/a_b.png")
        }
        try await device.send(paste(200))
        try await device.upload([4], on: 200)
        #expect(try await device.text().contains("a_b.png"))
        #expect(terminals.pasted.withLock { $0 } == [session: [[1, 2, 3], [1, 2, 3], [4]]])
    }

    @Test func answersTheDeviceDoesNotTakeCount() async throws {
        let host = InProcessHost()
        let project = try await host.knownProject()
        try await host.addTask("t", body: String(repeating: "b", count: 40_000), to: project)
        var configuration = FrameConnection.Configuration.inMemory
        // Else what nobody opened counts as taken after a while.
        configuration.orphanTimeout = .seconds(3600)
        let device = try await RawDevice(host, configuration: configuration)
        func load(_ number: Int) async throws -> UInt32? {
            let request = RPCRequest(
                id: RequestID(rawValue: Int64(number)),
                method: "backlog.load",
                params: BacklogCall.load(project: project)
            )
            let answer = try await device.message(after: request)
            return (try? RPCCoding.decode(RPCSuccess<StreamedAnswer>.self, from: answer))?.result.streamId
        }
        let extra = 20
        var streams: [UInt32] = []
        for number in 0..<DeviceRights.mostWork + extra {
            if let stream = try await load(10 + number) { streams.append(stream) }
        }
        #expect((DeviceRights.mostWork...DeviceRights.mostWork + 2).contains(streams.count))
        for stream in streams { await device.discard(stream) }
        #expect(await eventually { try await load(5000) != nil })
    }

    @Test func largeAnswersTheDeviceDoesNotTakeAreFew() async throws {
        let host = InProcessHost()
        let project = try await host.knownProject()
        let size = 9 << 20
        try await host.addTask("t", body: String(repeating: "b", count: size), to: project)
        var configuration = FrameConnection.Configuration.inMemory
        configuration.orphanTimeout = .seconds(3600)
        let devices = [
            try await RawDevice(host, configuration: configuration),
            try await RawDevice(host, configuration: configuration),
        ]
        func load(_ number: Int, by device: RawDevice) async throws -> UInt32? {
            let request = RPCRequest(
                id: RequestID(rawValue: Int64(number)),
                method: "backlog.load",
                params: BacklogCall.load(project: project)
            )
            let answer = try await device.message(after: request)
            if let refused = try? RPCCoding.decode(RPCFailure.self, from: answer) {
                #expect(refused.error.data == .refused(.tooMuchAtOnce))
                return nil
            }
            return try RPCCoding.decode(RPCSuccess<StreamedAnswer>.self, from: answer).result.streamId
        }
        let most = DeviceRights.mostUnreadBytes / size
        var streams: [(device: RawDevice, id: UInt32)] = []
        for number in 0..<most + 3 {
            let device = devices[number % 2]
            if let stream = try await load(10 + number, by: device) { streams.append((device, stream)) }
        }
        #expect(streams.count == most)
        let other = try await RawDevice(host, as: .otherDevice, configuration: configuration)
        #expect(try await load(50, by: other) != nil)
        for stream in streams { await stream.device.discard(stream.id) }
        #expect(await eventually { try await load(60, by: devices[0]) != nil })
    }

    @Test(arguments: [true, false])
    func callBegunBeforeItsDeviceWentIsNotRun(hasKey: Bool) async throws {
        let git = HeldGit()
        let host = InProcessHost(
            platform: RecordingPlatform(processes: git),
            liveSessions: { AsyncStream { _ in } }
        )
        let project = try await host.knownProject()
        func note(_ text: String) -> ReviewNotesCall {
            let note = LineNote(note: ReviewNote(path: "a", line: 1, code: "c", text: text), onRemovedLine: false)
            return .change(
                project: project,
                changes: ReviewNotesChanges(from: [:], to: [project: CopyReviewNotes(notes: [note])])
            )
        }
        let device = try await RawDevice(host)
        let late = note("late")
        try await device.send(
            RPCRequest(
                id: RequestID(rawValue: 2),
                method: late.method,
                params: late,
                requestKey: hasKey ? UUID() : nil
            )
        )
        #expect(await eventually { git.askCount > 0 })
        await host.engine.disconnect(HostEngine.DeviceID(rawValue: "one"))
        git.gate.open()

        let other = try await host.client(as: .otherDevice)
        try await other.send(note("in time"))
        let kept = await HostReviewNotesStore(client: other).load(project: project)
        #expect(kept?.values.flatMap(\.notes).map(\.note.text) == ["in time"])
    }
}

private final class HeldGit: ProcessRunner {
    let gate = Latch()
    private let asks = Atomic(0)

    var askCount: Int { asks.load(ordering: .relaxed) }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        if request.arguments.contains("worktree") {
            asks.add(1, ordering: .relaxed)
            await gate.wait()
        }
        return try await TestProcesses().run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        TestProcesses().stream(request)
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

    @Test func deviceArchivesAnItemMarksItSeenAndPutsItBack() async throws {
        let automations = AutomationRunnerParts.idle()
        let host = InProcessHost(automations: automations)
        let device = try await host.client(as: .oneDevice)
        let inbox = InboxFolder(places: automations.places)
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Night logs",
            createdAt: Date(timeIntervalSince1970: 0),
            title: "Restart the service?",
            kind: .question(options: [InboxOption(label: "Yes", outcome: "It restarts.")], answer: nil)
        )
        try inbox.write(item)
        try await device.send(InboxCall.markSeen(id: item.id))
        #expect(inbox.item(item.id)?.isSeen == true && inbox.item(item.id)?.archivedAt == nil)
        try await device.send(InboxCall.archive(id: item.id, isArchived: true))
        let archivedAt = try #require(inbox.item(item.id)?.archivedAt)
        try await device.send(InboxCall.archive(id: item.id, isArchived: true))
        #expect(inbox.item(item.id)?.archivedAt == archivedAt)
        #expect(inbox.item(item.id)?.kind == item.kind)
        try await device.send(InboxCall.archive(id: item.id, isArchived: false))
        #expect(inbox.item(item.id)?.archivedAt == nil)
        await #expect(throws: HostError.notFound) {
            try await device.send(InboxCall.archive(id: UUID(), isArchived: true))
        }
        await #expect(throws: HostError.notFound) { try await device.send(InboxCall.markSeen(id: UUID())) }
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

    @Test func deviceIsToldOfTheChangesOfOthersAlone() async throws {
        let host = InProcessHost()
        let (own, others) = (try await host.knownProject(), try await host.knownProject())
        let storage = HostBacklogStorage(client: try await host.client(as: .oneDevice), delay: .zero)
        var changes = storage.changes().makeAsyncIterator()
        #expect(await changes.next() == .some(nil))
        var backlog = try #require(await storage.load(project: own))
        let before = backlog
        try backlog.add(title: "Of the device", at: Date(timeIntervalSince1970: 0))
        storage.keep(backlog, project: own, previous: before)
        await storage.flush()
        try await host.addTask("Of the window", to: own)
        try await host.addTask("Of the window", to: others)
        #expect(await changes.next() == own)
        #expect(await changes.next() == others)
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
        let folder = URL(filePath: "/w/", directoryHint: .isDirectory)
        let restored = HostEventBody.trashRestored(
            TrashRestored(batch: UUID(), projects: [folder], folders: [folder], isWhole: true)
        )
        let change = HostEventBody.changed(.workspaces, kind: "workspace.settings.save", origin: nil)
        await host.engine.publish(purge, key: "a")
        await host.engine.publish(restored, key: "a")
        await host.engine.publish(change, key: "b")
        func next(_ deliveries: inout AsyncThrowingStream<EventDelivery, any Error>.AsyncIterator) async throws
            -> HostEventBody?
        {
            guard case .event(let event) = try await deliveries.next() else { return nil }
            return event.body
        }
        #expect(try await next(&heard) == change)
        #expect(try await next(&shown) == purge)
        #expect(try await next(&shown) == restored)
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
    func client(as peer: HostEngine.Peer) async throws -> HostClient {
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

    fileprivate func addTask(_ title: String, body: String = "", to project: String) async throws {
        let task = BacklogTask(number: 1, title: title, body: body, createdAt: Date(timeIntervalSince1970: 0))
        let call = BacklogCall.change(
            project: project,
            changes: BacklogChanges(tasks: [.added(task, after: nil)], nextNumber: 2)
        )
        let window = try await client(as: .window)
        let _: BacklogChangeAnswer = try await window.call(RPCMethod(call.method, changesState: true), call)
    }

    fileprivate func knownProject() async throws -> String {
        let project = "/nowhere/\(UUID().uuidString)"
        await know(URL(filePath: project, directoryHint: .isDirectory))
        return project
    }
}

private actor RawDevice {
    let name = UUID()
    private let connection: FrameConnection
    private var messages: AsyncStream<[UInt8]>.AsyncIterator

    init(
        _ host: InProcessHost,
        as peer: HostEngine.Peer = .oneDevice,
        introduced: Bool = true,
        configuration: FrameConnection.Configuration = FrameConnection.Configuration()
    ) async throws {
        let transport = await host.engine.connectInMemory(as: peer)
        connection = FrameConnection(transport: transport, role: .client, configuration: configuration)
        messages = connection.rpcMessages.makeAsyncIterator()
        await connection.start()
        guard introduced else { return }
        _ = try await next(after: Self.hello(1, as: name))
    }

    static func hello(_ id: Int64, as connection: UUID) -> RPCRequest<InitializeParams> {
        let params = InitializeParams(
            protocolVersion: ProtocolVersion.current,
            build: "device",
            client: ClientInfo(kind: .ios, id: "device", name: "Device"),
            capabilities: [],
            connection: connection
        )
        return RPCRequest(id: RequestID(rawValue: id), method: "host.initialize", params: params)
    }

    func next(after request: RPCRequest<some Codable & Sendable>) async throws -> String {
        try send(request)
        return try await text()
    }

    func answer(to request: RPCRequest<some Codable & Sendable>) async throws -> RPCFailure {
        try RPCCoding.decode(RPCFailure.self, from: try await message(after: request))
    }

    func message(after request: RPCRequest<some Codable & Sendable>) async throws -> [UInt8] {
        try send(request)
        return try await message()
    }

    func send(_ request: RPCRequest<some Codable & Sendable>) throws {
        try connection.sendRPC(try RPCCoding.encode(request))
    }

    func upload(_ bytes: [UInt8], on stream: UInt32) async throws {
        for chunk in StreamedAnswer.chunks(of: bytes, on: stream) { try await connection.write(chunk) }
    }

    func discard(_ stream: UInt32) async {
        await connection.discard(stream)
    }

    func text() async throws -> String {
        try #require(String(bytes: try await message(), encoding: .utf8))
    }

    func message() async throws -> [UInt8] {
        var messages = messages
        let message = await messages.next(isolation: self)
        self.messages = messages
        return try #require(message)
    }
}
