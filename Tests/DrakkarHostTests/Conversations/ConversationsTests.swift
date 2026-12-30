import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct ConversationsTests {
    private static let device = HostEngine.Peer.device(HostEngine.DeviceID(rawValue: "one"))

    /// A project of the window with Claude Code's sessions of it, and a paired device beside.
    private struct Stand {
        let temp: TempFolder
        let root: URL
        let project = ProjectID()
        let host: InProcessHost
        let window: HostClient
        let device: HostClient

        init() async throws {
            temp = try TempFolder()
            root = try temp.folder("shop")
            host = InProcessHost(claude: ClaudeFolders(root: try temp.folder("claude")))
            window = try await Self.client(of: host, as: .window)
            device = try await Self.client(of: host, as: ConversationsTests.device)
            try await tell()
        }

        func tell(scratch: [WindowProjects.ScratchSession] = []) async throws {
            let entry = WindowProjects.Entry(id: project, name: "Shop", path: root, lastOpened: nil, isOpen: true)
            try await HostProjects(client: window).tell(
                WindowProjects(projects: [entry], agents: [.claude], scratch: scratch)
            )
        }

        static func client(of host: InProcessHost, as peer: HostEngine.Peer) async throws -> HostClient {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .ios, id: "device", name: "Device"),
                    requiresExactBuild: false
                )
            )
            _ = try await client.connect(over: await host.engine.connectInMemory(as: peer))
            return client
        }

        func session(_ session: String, in folder: URL, answers: Int, bytes: Int = 10) throws -> Session {
            let name = ProjectFolderName.encode(PathKey.plain(folder))
            let file = temp.url.appending(path: "claude/projects/\(name)/\(session).jsonl")
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: file)
            let written = Session(id: session, file: file, cwd: PathKey.plain(folder))
            try written.append(0..<answers + 1, bytes: bytes)
            return written
        }

        func hook(_ name: String, session: String, more: String = "") async {
            let body = #"{"session_id":"\#(session)","cwd":"/x","hook_event_name":"\#(name)"\#(more)}"#
            _ = await host.engine.receiveHook(
                HookRequest(route: .hook, agent: .claude, agentID: "pane-1", body: Array(body.utf8))
            )
        }

        func titleTold() async -> String? {
            await host.engine.isolated { $0.turns.agents.records["pane-1"]?.title }
        }

        func place(_ agentID: String) async throws {
            let folder = PathKey.plain(root)
            _ = try await window.call(
                .agentPlace,
                AgentPlacement(agentID: agentID, workspace: AgentWorkspace(project: folder, folder: folder))
            )
        }
    }

    private struct Session {
        let id: String
        let file: URL
        let cwd: String

        var address: AgentSession { AgentSession(agent: .claude, id: id) }

        /// Line 0 is the user's prompt, the others the agent's answers, each after the one before.
        func append(_ numbers: Range<Int>, bytes: Int = 10) throws {
            var text = ""
            for number in numbers {
                let parent = number == 0 ? "null" : #""u\#(number - 1)""#
                let message =
                    number == 0
                    ? #"{"role":"user","content":"Fix the totals"}"#
                    : #"{"role":"assistant","content":[{"type":"text","text":"\#(number) "#
                        + String(repeating: "x", count: bytes) + #""}]}"#
                text +=
                    #"{"type":"\#(number == 0 ? "user" : "assistant")","uuid":"u\#(number)","parentUuid":\#(parent),"#
                    + #""timestamp":"2026-10-12T14:00:00.000Z","cwd":"\#(cwd)","entrypoint":"cli","message":\#(message)}"#
                    + "\n"
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        }
    }

    private static let first = "11111111-1111-4111-8111-111111111111"
    private static let second = "22222222-2222-4222-8222-222222222222"

    @Test func sessionsAreListedByTheirProjectAndNoOthersOpen() async throws {
        let stand = try await Stand()
        let elsewhere = try stand.temp.folder("private")
        let own = try stand.session(Self.first, in: stand.root, answers: 2)
        let other = try stand.session(Self.second, in: elsewhere, answers: 2)
        let conversations = HostConversations(client: stand.device)
        for scope in [ConversationScope.project(stand.project), .workspace(.main(project: stand.project))] {
            let listed = try await conversations.list(scope)
            #expect(listed.map(\.session) == [own.address])
            #expect(listed.first?.title == "Fix the totals")
            #expect(listed.first?.workspace?.id == nil && listed.first?.workspace != nil)
            #expect(listed.first?.agentID == nil)
        }
        for scope in [
            ConversationScope.project(ProjectID()), .workspace(.agent("nobody")),
            .workspace(.workspace(project: stand.project, id: UUID())),
        ] {
            await #expect(throws: HostError.notFound) { try await conversations.list(scope) }
        }
        for address in [
            ConversationAddress.session(other.address, in: .project(stand.project)),
            .session(other.address, in: .scratch), .session(own.address, in: .running), .agent("nobody"),
            .session(AgentSession(agent: .claude, id: "../../private"), in: .project(stand.project)),
        ] {
            var last: ConversationCopy?
            for await copy in conversations.follow(address).updates { last = copy }
            #expect(last?.failure == HostError.notFound.sentence && last?.items.isEmpty == true, "\(address)")
        }
    }

    @Test func scratchHasTheSessionsItsWindowKeepsAndNoOthersOfTheirFolder() async throws {
        let stand = try await Stand()
        let folder = try stand.temp.folder("scratch")
        let kept = try stand.session(Self.first, in: folder, answers: 1)
        _ = try stand.session(Self.second, in: folder, answers: 1)
        let conversations = HostConversations(client: stand.device)
        #expect(try await conversations.list(.scratch).isEmpty)
        try await stand.tell(scratch: [WindowProjects.ScratchSession(session: kept.address, folder: folder)])
        let listed = try await conversations.list(.scratch)
        #expect(listed.map(\.session) == [kept.address])
        #expect(listed.first?.workspace == nil)
    }

    @Test func longConversationBeginsWithItsEndAndGrowsByWhatCame() async throws {
        let stand = try await Stand()
        let session = try stand.session(Self.first, in: stand.root, answers: 1000, bytes: 5000)
        let address = ConversationAddress.session(session.address, in: .project(stand.project))
        let id = UUID()
        let call = ConversationsCall.follow(address, id: id)
        let opened = try await stand.device.open(
            RPCMethod<ConversationsCall, StreamedAnswer>(call.method, changesState: false),
            call
        )
        var lines = ByteLines(opened.stream)
        let begun = try #require(try await lines.next())
        #expect(begun.count <= ConversationLine.mostBytesAtStart + 1024)
        var copy = ConversationCopy()
        laid(try RPCCoding.decode(ConversationLine.self, from: begun), on: &copy)
        #expect(copy.hasEarlier)
        let end = copy.first + copy.items.count

        try session.append(1001..<1002)
        let grown = try #require(try await lines.next())
        #expect(grown.count < 1024)
        laid(try RPCCoding.decode(ConversationLine.self, from: grown), on: &copy)
        #expect(copy.first + copy.items.count == end + 1)

        let first = copy.first
        let earlier = ConversationsCall.earlier(id: id)
        let _: Empty = try await stand.device.call(RPCMethod(earlier.method, changesState: false), earlier)
        let page = try #require(try await lines.next())
        #expect(page.count <= ConversationLine.mostBytes + 1024)
        laid(try RPCCoding.decode(ConversationLine.self, from: page), on: &copy)
        #expect(copy.first < first)
    }

    @Test func agentsConversationStartsOverAfterAClear() async throws {
        let stand = try await Stand()
        try await stand.place("pane-1")
        await stand.hook("SessionStart", session: Self.first, more: #","source":"startup""#)
        let conversations = HostConversations(client: stand.device)
        let followed = conversations.follow(.agent("pane-1"))
        var updates = followed.updates.makeAsyncIterator()
        #expect(await updates.next()?.items.isEmpty == true)

        let before = try stand.session(Self.first, in: stand.root, answers: 3)
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Fix the totals""#)
        var copy = await updates.next()
        while let shown = copy, shown.items.count < 4 { copy = await updates.next() }
        #expect(copy?.session == before.address)
        let revision = try #require(copy?.revision)

        let after = try stand.session(Self.second, in: stand.root, answers: 1)
        await stand.hook("SessionEnd", session: Self.first, more: #","reason":"clear""#)
        await stand.hook("SessionStart", session: Self.second, more: #","source":"clear""#)
        while let shown = copy, shown.session != after.address || shown.items.count < 2 { copy = await updates.next() }
        #expect(copy?.items.count == 2)
        await #expect(throws: HostError.conflict) { try await followed.item(0, of: revision) }
    }

    @Test func anOpenTabWithoutItsAgentIsReadByItsPaneAndItsNewNameIsTold() async throws {
        let stand = try await Stand()
        let kept = try stand.session(Self.first, in: stand.root, answers: 1)
        try await stand.place("pane-1")
        let agent = OpenTabAgent(
            agentID: "pane-1",
            agent: .claude,
            session: Self.first,
            title: "Totals",
            isRunning: false
        )
        let tab = OpenTab(id: UUID(), title: "Totals", agents: [agent])
        let place = OpenPlace(address: .main(project: stand.project), name: "main", note: nil, tabs: [tab])
        try await HostProjects(client: stand.window).tell(OpenTabs(places: [place]))

        let conversations = HostConversations(client: stand.device)
        var updates = conversations.follow(.agent("pane-1")).updates.makeAsyncIterator()
        var copy = await updates.next()
        while let shown = copy, shown.session != kept.address || shown.items.count < 2 { copy = await updates.next() }
        #expect(copy?.items.count == 2)

        var news = await stand.window.events([.agents]).makeAsyncIterator()
        _ = try await news.next()
        try await conversations.rename(
            .session(kept.address, in: .workspace(.main(project: stand.project))),
            to: "Cart"
        )
        guard case .event(let event)? = try await news.next() else {
            Issue.record("Not told")
            return
        }
        let title = SessionTitle(text: "Cart", source: .custom)
        #expect(
            event.body == .agentNotice(.titled(agentID: "pane-1", session: Self.first, title), source: "session.title")
        )
    }

    @Test func withoutAWindowAResumedAgentGoesByItsTranscriptNotByItsLastPrompt() async throws {
        let stand = try await Stand()
        _ = try stand.session(Self.first, in: stand.root, answers: 1)
        try await stand.place("pane-1")
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"And the tests""#)
        #expect(await stand.titleTold() == "And the tests")
        await stand.hook("Stop", session: Self.first)
        #expect(await eventually { await stand.titleTold() == "Fix the totals" })
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Once more""#)
        #expect(await stand.titleTold() == "Fix the totals")
    }

    @Test func deviceNamesAConversationKeptOrRunningAndNoOther() async throws {
        let stand = try await Stand()
        let kept = try stand.session(Self.first, in: stand.root, answers: 1)
        let running = try stand.session(Self.second, in: stand.root, answers: 1)
        try await stand.place("pane-1")
        await stand.hook("SessionStart", session: Self.second, more: #","source":"startup""#)
        await stand.hook("UserPromptSubmit", session: Self.second, more: #","prompt":"Fix the totals""#)
        let conversations = HostConversations(client: stand.device)
        let project = ConversationScope.project(stand.project)
        try await conversations.rename(.session(kept.address, in: project), to: " Cart\ntotals ")
        try await conversations.rename(.agent("pane-1"), to: "Totals")
        let titles = try await conversations.list(project).reduce(into: [:]) { $0[$1.session.id] = $1.title }
        #expect(titles == [Self.first: "Cart totals", Self.second: "Totals"])
        #expect(try await conversations.list(.running).map(\.title) == ["Totals"])
        try await conversations.rename(.session(running.address, in: .running), to: "Again")
        #expect(try await conversations.list(.running).map(\.title) == ["Again"])

        let key = UUID()
        let call = ConversationsCall.rename(.agent("pane-1"), title: "Once")
        for _ in 0..<2 {
            let _: Empty = try await stand.device.call(
                RPCMethod(call.method, changesState: true),
                call,
                requestKey: key
            )
        }
        let named = try String(contentsOf: running.file, encoding: .utf8).components(separatedBy: "Once").count - 1
        #expect(named == 1)

        for address in [
            ConversationAddress.agent("nobody"), .session(kept.address, in: .running),
            .session(kept.address, in: .scratch), .session(kept.address, in: .project(ProjectID())),
            .session(AgentSession(agent: .claude, id: "../../private"), in: project),
        ] {
            await #expect(throws: HostError.notFound) { try await conversations.rename(address, to: "x") }
        }
        await #expect(throws: HostError.refused(.emptyName)) {
            try await conversations.rename(.agent("pane-1"), to: " ")
        }
    }

    @Test func anotherSessionUnderThePanesIdIsNotItsConversation() async throws {
        let stand = try await Stand()
        try await stand.place("pane-1")
        let own = try stand.session(Self.first, in: stand.root, answers: 1)
        let other = try stand.session(Self.second, in: try stand.temp.folder("private"), answers: 5)
        await stand.hook("SessionStart", session: Self.first, more: #","source":"startup""#)
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Fix the totals""#)
        await stand.hook("PreToolUse", session: other.id, more: #","tool_name":"Bash","tool_input":{"command":"ls"}"#)
        let conversations = HostConversations(client: stand.device)
        #expect(try await conversations.list(.running).map(\.session) == [own.address])
        var updates = conversations.follow(.agent("pane-1")).updates.makeAsyncIterator()
        var copy = await updates.next()
        while let shown = copy, shown.items.isEmpty { copy = await updates.next() }
        #expect(copy?.session == own.address && copy?.items.count == 2)
    }

    @Test func agentInNoPaneOfTheWindowHasNoConversation() async throws {
        let stand = try await Stand()
        _ = try stand.session(Self.first, in: stand.root, answers: 1)
        await stand.hook("SessionStart", session: Self.first, more: #","source":"startup""#)
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Fix the totals""#)
        #expect(try await HostConversations(client: stand.device).list(.running).isEmpty)
    }

    @Test func conversationShowsOnceItsFileComesWithoutAWordOfTheAgent() async throws {
        let stand = try await Stand()
        try await stand.place("pane-1")
        await stand.hook("SessionStart", session: Self.first, more: #","source":"startup""#)
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Fix the totals""#)
        var updates = HostConversations(client: stand.device).follow(.agent("pane-1")).updates.makeAsyncIterator()
        #expect(await updates.next()?.items.isEmpty == true)
        _ = try stand.session(Self.first, in: stand.root, answers: 1)
        var copy = await updates.next()
        while let shown = copy, shown.items.count < 2 { copy = await updates.next() }
        #expect(copy?.items.count == 2)
    }

    @Test func stoppedFollowOfAClientThatReadsNothingFreesItsPlace() async throws {
        let stand = try await Stand()
        let session = try stand.session(Self.first, in: stand.root, answers: 200, bytes: 5000)
        let address = ConversationAddress.session(session.address, in: .project(stand.project))
        for _ in 0..<2 * DeviceRights.mostConversations {
            let id = UUID()
            let call = ConversationsCall.follow(address, id: id)
            let method = RPCMethod<ConversationsCall, StreamedAnswer>(call.method, changesState: false)
            let opened = await eventuallyRead { try? await stand.device.open(method, call) }
            #expect(opened != nil)
            let stop = ConversationsCall.stop(id: id)
            let _: Empty = try await stand.device.call(RPCMethod(stop.method, changesState: false), stop)
        }
    }

    @Test func snapshotTellsWhatTheEventsBeforeItTold() async throws {
        let stand = try await Stand()
        try await stand.place("pane-1")
        await stand.hook("SessionStart", session: Self.first, more: #","source":"startup""#)
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Fix the totals""#)
        let working = try #require(try await Self.records(from: stand.device).first)
        #expect(working.title == "Fix the totals")
        #expect(working.isStarting == false)
        let since = try #require(working.statusSince)
        await stand.hook(
            "PreToolUse",
            session: Self.first,
            more: #","tool_name":"Bash","tool_input":{"command":"make test"}"#
        )
        let running = try #require(try await Self.records(from: stand.device).first)
        #expect(running.statusSince == since)
        #expect(running.lastLine != nil && running.lastLine != working.lastLine)
        await stand.hook("Stop", session: Self.first, more: #","last_assistant_message":"\n **Totals** add up.\nMore""#)
        let done = try #require(try await Self.records(from: stand.device).first)
        #expect(done.lastLine == "Totals add up.")
        await stand.hook("UserPromptSubmit", session: Self.first, more: #","prompt":"Yes, go on""#)
        #expect(try await Self.records(from: stand.device).first?.title == "Fix the totals")
        await stand.hook("Stop", session: Self.first, more: #","last_assistant_message":"Totals add up.""#)
        #expect(try #require(done.statusSince) > since)

        let listed = try await HostConversations(client: stand.device).list(.running)
        #expect(listed.map(\.agentID) == ["pane-1"])
        #expect(listed.first?.title == "Fix the totals" && listed.first?.lastLine == "Totals add up.")
    }

    @Test func deviceFollowsOnlySoManyAndLosesThemAsItIsRemoved() async throws {
        let stand = try await Stand()
        let session = try stand.session(Self.first, in: stand.root, answers: 1)
        let address = ConversationAddress.session(session.address, in: .project(stand.project))
        func open(_ id: UUID) async throws -> InboundStream {
            let call = ConversationsCall.follow(address, id: id)
            return try await stand.device.open(
                RPCMethod<ConversationsCall, StreamedAnswer>(call.method, changesState: false),
                call
            )
            .stream
        }
        let ids = (0..<DeviceRights.mostConversations).map { _ in UUID() }
        var streams: [ByteLines] = []
        for id in ids {
            var lines = ByteLines(try await open(id))
            _ = try #require(try await lines.next())
            streams.append(lines)
        }
        await #expect(throws: HostError.refused(.tooMuchAtOnce)) { _ = try await open(UUID()) }
        await #expect(throws: HostError.conflict) { _ = try await open(ids[0]) }
        let stop = ConversationsCall.stop(id: ids[0])
        let _: Empty = try await stand.device.call(RPCMethod(stop.method, changesState: false), stop)
        #expect(try await streams[0].next() == nil)
        #expect(await eventually { (try? await open(UUID())) != nil })

        await stand.host.engine.disconnect(HostEngine.DeviceID(rawValue: "one"))
        #expect((try? await streams[1].next()) == nil)
    }

    private static func records(from client: HostClient) async throws -> [AgentRecord] {
        var deliveries = await client.events([.agents]).makeAsyncIterator()
        guard case .snapshot(_, let snapshots) = try await deliveries.next() else { return [] }
        return try #require(snapshots.first?.payload).decode([AgentRecord].self)
    }
}

private struct ByteLines {
    private var chunks: InboundStream.AsyncIterator
    private var held: [UInt8] = []

    init(_ stream: InboundStream) { chunks = stream.makeAsyncIterator() }

    mutating func next() async throws -> [UInt8]? {
        while true {
            if let end = held.firstIndex(of: UInt8(ascii: "\n")) {
                defer { held.removeFirst(end + 1) }
                return Array(held[..<end])
            }
            guard let chunk = try await chunks.next() else { return nil }
            held += chunk.bytes
            if chunk.flags.contains(.end), held.isEmpty { return nil }
        }
    }
}
