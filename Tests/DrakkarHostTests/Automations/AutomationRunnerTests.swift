import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost

/// An agent whose runs do what the test says, and which starts no program.
private final class ScriptedAgent: AgentHeadlessRunning {
    typealias Run =
        @Sendable (AgentHeadlessRequest, AsyncThrowingStream<AgentHeadlessEvent, any Error>.Continuation)
        async throws -> Void

    private let state = Mutex<(requests: [AgentHeadlessRequest], plan: [Run])>(([], []))

    var requests: [AgentHeadlessRequest] { state.withLock { $0.requests } }

    func plan(_ runs: Run...) {
        state.withLock { $0.plan.append(contentsOf: runs) }
    }

    static func finishing(text: String, session: String = UUID().uuidString) -> Run {
        { _, events in
            events.yield(.started(sessionID: session))
            events.yield(
                .finished(AgentHeadlessResult(sessionID: session, isError: false, lastText: text, exitStatus: 0))
            )
        }
    }

    func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        let run = state.withLock { state -> Run in
            state.requests.append(request)
            return state.plan.isEmpty ? Self.finishing(text: "All done") : state.plan.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request, continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {}
}

/// A machine whose automations reach no connection.
private struct NoConnections: AutomationConnectionSource {
    func stands(_ automation: Automation) async -> Bool { false }
    func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {}
    func tools(of automation: Automation) async -> [AgentHeadlessTool] { AutomationInboxTools.always }
    func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal) -> [AgentMCPServer] {
        []
    }
    func turnedOff(for automation: Automation) async -> [String] {
        []
    }

    func scriptSecrets(of automation: Automation) async throws(AutomationConnectionRefusal) -> AutomationScriptSecrets?
    {
        nil
    }
    func sshNames(of automation: Automation) async -> [String] { [] }
    func writeSSHCommand(for names: [String], in folder: URL) throws {}
    func removeLeftovers(olderThan moment: Date) {}
}

/// What a runner told: its runs going and the notices it posted and dismissed.
private final class NewsRecord: Sendable {
    private struct Told {
        var running: Set<UUID> = []
        var ran = 0
        var posted: [HostNotice] = []
        var dismissed: [String] = []
    }

    private let state = Mutex(Told())

    var news: AutomationRunnerNews {
        AutomationRunnerNews(
            running: { run, isRunning in
                self.state.withLock { state in
                    if isRunning {
                        state.running.insert(run)
                        state.ran += 1
                    } else {
                        state.running.remove(run)
                    }
                }
            },
            post: { notice in self.state.withLock { $0.posted.append(notice) } },
            dismiss: { subject in self.state.withLock { $0.dismissed.append(subject) } }
        )
    }

    var running: Set<UUID> { state.withLock { $0.running } }
    var ran: Int { state.withLock { $0.ran } }
    var posted: [HostNotice] { state.withLock { $0.posted } }
    var dismissed: [String] { state.withLock { $0.dismissed } }
}

@Suite("The host's scheduler of automations", .hangGuard)
struct HostAutomationRunnerTests {
    private final class Clock: Sendable {
        private let moment: Mutex<Date>
        init(_ start: Date) { moment = Mutex(start) }
        var now: Date { moment.withLock { $0 } }
        func move(by interval: TimeInterval) { moment.withLock { $0 += interval } }
    }

    private struct Fixture {
        let temp: TempFolder
        let clock: Clock
        let agent = ScriptedAgent()
        let record = NewsRecord()

        init() throws {
            temp = try TempFolder()
            // On a whole hour in the future of the moments ticks are written at.
            let hour = 3600.0
            clock = Clock(
                Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / hour).rounded(.up) * hour + 86400)
            )
        }

        var parts: AutomationRunnerParts {
            AutomationRunnerParts(
                folder: temp.url,
                agents: [.claude: agent],
                sessions: [ClaudeAgent.sessionVariables],
                connections: NoConnections(),
                processes: InProcessHost.systemPlatform.processes,
                loading: ClaudeLoadCommands(),
                hashing: { SHA256Digest.Hasher() },
                watcher: nil,
                trash: { $0 },
                fold: { $0.lowercased() },
                banners: { _ in },
                leftBehind: MachineProcesses(table: UnknownProcessTable(), probes: [:]),
                allPIDs: { [] },
                resolveEnvironment: { ["PATH": "/usr/bin:/bin", "HOME": "/tmp"] },
                appIsRunning: { false },
                program: "/usr/bin/false",
                now: { [clock] in clock.now },
                timeZone: TimeZone(identifier: "UTC") ?? .current,
                log: SilentLog()
            )
        }

        var places: AutomationPlaces { AutomationPlaces(folder: temp.url) }
        var inbox: InboxFolder { InboxFolder(places: places) }

        func runner() -> AutomationRunner {
            AutomationRunner(parts: parts, news: record.news)
        }

        /// An automation made as the form makes it, allowed and ticked.
        func make(_ name: String, change: (inout Automation) -> Void = { _ in }) async throws -> Automation {
            var automation = Automation(id: UUID(), name: name, schedule: .everyHour)
            change(&automation)
            let store = parts.store()
            try await store.create(automation, prompt: "Look at the logs.")
            try await store.setEnabled(true, for: automation.id)
            return automation
        }

        /// Ticks at a whole hour after the start, past its first firing: the first tick only remembers the moment.
        func tickUntilFiring(_ runner: AutomationRunner) async {
            await runner.tick()
            clock.move(by: 3660)
            await runner.tick()
        }
    }

    @Test("a scheduled run with no window there leaves its digest in the Inbox and its notice in the journal")
    func scheduledRun() async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Morning logs") { $0.showInInbox = .always }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let item = try #require(fixture.inbox.all().first)
        #expect(item.automationID == automation.id && item.body == "All done")
        #expect(fixture.record.ran == 1 && fixture.record.running.isEmpty)
        let notice = try #require(fixture.record.posted.last)
        #expect(notice.kind == .automation && notice.inboxItem == item.id)
        #expect(notice.subject == HostNotice.subject(ofInboxItem: item.id) && notice.title == "Morning logs")
        let request = try #require(fixture.agent.requests.first)
        #expect(request.prompt == "Look at the logs.")
        #expect(request.tools == AutomationInboxTools.always)
    }

    @Test("a question waits for its answer, which resumes the session and dismisses the notice")
    func questionWaits() async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Deploy check")
        let session = UUID().uuidString
        let inbox = fixture.inbox
        let clock = fixture.clock
        fixture.agent.plan { request, events in
            events.yield(.started(sessionID: session))
            // The run's Inbox tool writes the question while the agent runs.
            let runID = try #require(request.marks[DrakkarEnvironment.automationRun].flatMap(UUID.init(uuidString:)))
            try inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: automation.id,
                    automationName: automation.name,
                    runID: runID,
                    createdAt: clock.now,
                    title: "Deploy now?",
                    kind: .question(options: [InboxOption(label: "Yes", outcome: "Deploy.")], answer: nil)
                )
            )
            events.yield(
                .finished(AgentHeadlessResult(sessionID: session, isError: false, lastText: "", exitStatus: 0))
            )
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let question = try #require(inbox.all().first)
        #expect(fixture.record.posted.contains { $0.inboxItem == question.id })
        // Nobody answered: the question waits, and nothing else starts.
        await runner.tick()
        #expect(fixture.agent.requests.count == 1)

        try AutomationRequestFolder(places: fixture.places, log: SilentLog())
            .submit(.answer(itemID: question.id, label: "Yes"), now: clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 2)
        #expect(fixture.agent.requests.last?.resumeSessionID == session)
        #expect(fixture.record.dismissed == [HostNotice.subject(ofInboxItem: question.id)])
        guard case .question(_, let answer) = inbox.item(question.id)?.kind else {
            Issue.record("the question is gone")
            return
        }
        #expect(answer == "Yes")
    }

    /// A client of an engine that serves the fixture's automations, connected in memory.
    private func connect(to host: InProcessHost) async throws -> HostClient {
        let client = HostClient(
            identity: HostClient.Identity(
                build: host.identity.build,
                client: ClientInfo(kind: .mac, id: "mac", name: "mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await host.connect())
        return client
    }

    @Test("through automation.* and inbox.* a client makes, runs and reads an automation, and changes its Inbox")
    func calls() async throws {
        let fixture = try Fixture()
        var parts = fixture.parts
        let trash = try fixture.temp.folder("trash")
        parts.trash = { file in
            let kept = trash.appending(path: file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: kept)
            return kept
        }
        let host = InProcessHost(automations: parts)
        let client = try await connect(to: host)
        let automations = HostAutomations(client: client)
        let inbox = HostInbox(client: client)
        var automation = Automation(id: UUID(), name: "Morning logs", schedule: .everyHour)
        automation.showInInbox = .always
        let entry = try await automations.create(automation, prompt: "Look at the logs.")
        #expect(await automations.list().map(\.slug) == [entry.slug])
        guard case .ready = await automations.check(automation.id, inFolder: entry.slug) else {
            Issue.record("the automation does not run")
            return
        }
        #expect(try await automations.files(of: entry.slug).contains { $0.path == "PROMPT.md" })
        #expect(try await automations.read("PROMPT.md", in: entry.slug) == Data("Look at the logs.".utf8))
        await #expect(throws: AutomationStoreError.noSuchFolder(slug: "gone")) {
            _ = try await automations.edit("gone", shown: nil, edits: [])
        }
        try await automations.setMode(.whileOpen)
        #expect(await automations.mode() == .whileOpen)

        _ = try await automations.request(.runNow(automationID: automation.id))
        let runner = fixture.runner()
        await runner.tick()
        await runner.waitForRuns()
        let run = try #require(await automations.runs(of: automation.id).first)
        #expect(run.status == .done)
        #expect(await automations.running() == [])
        #expect(await automations.result(of: run) == "All done")

        let item = try #require(await inbox.all()?.first)
        #expect(item.automationID == automation.id)
        let changes = inbox.changes()
        try await inbox.update(item.id) { $0.isSeen = true }
        #expect(await inbox.item(item.id)?.isSeen == true)
        let trashed = try #require(try await inbox.trash(item.id))
        #expect(await inbox.item(item.id) == nil)
        try await inbox.restore(item.id, from: trashed)
        #expect(await inbox.item(item.id)?.isSeen == true)
        await #expect(throws: AutomationStoreError.self) { try await inbox.restore(item.id, from: "/etc/passwd") }
        // The subscription's start, then the changes of the folder.
        var told = 0
        for await _ in changes {
            told += 1
            if told == 2 { break }
        }
        #expect(told == 2)
        await client.disconnect()
    }

    /// A host whose trash is a folder of the fixture's, as a machine's.
    private func trashing(_ fixture: Fixture) throws -> AutomationRunnerParts {
        var parts = fixture.parts
        let trash = try fixture.temp.folder("trash")
        parts.trash = { file in
            let kept = trash.appending(path: "\(UUID().uuidString)-\(file.lastPathComponent)")
            try FileManager.default.moveItem(at: file, to: kept)
            return kept
        }
        return parts
    }

    @Test("an Inbox item and a file of many frames go up and come back whole")
    func pastTheFrame() async throws {
        let fixture = try Fixture()
        let host = InProcessHost(automations: fixture.parts)
        let client = try await connect(to: host)
        defer { Task { await client.disconnect() } }
        let automations = HostAutomations(client: client)
        let inbox = HostInbox(client: client)
        // An item under the 8 MiB an Inbox file may have, many frames; a file of a folder of a few.
        let big = String(repeating: "0123456789abcdef", count: 7 << 16)
        #expect(big.utf8.count > 16 * Frame.maximumRPCBytes)
        let file = Data(big.utf8.prefix(1 << 20))
        #expect(file.count > 2 * Frame.maximumRPCBytes)

        let entry = try await automations.create(
            Automation(id: UUID(), name: "Large", schedule: .everyHour),
            prompt: "Look at the logs."
        )
        try await automations.writeData(file, path: "data/large.txt", in: entry.slug)
        #expect(try await automations.read("data/large.txt", in: entry.slug) == file)
        let edited = try await automations.edit(
            entry.slug,
            shown: entry.hash,
            edits: [.write(path: "notes.md", data: file)]
        )
        #expect(edited.slug == entry.slug)
        #expect(try await automations.read("notes.md", in: entry.slug) == file)

        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Large",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            title: "A long digest",
            body: big,
            kind: .digest
        )
        try await inbox.write(item)
        #expect(await inbox.item(item.id) == item)
        // `update` reads the item and replaces it, two items up and the one written down.
        try await inbox.update(item.id) { $0.isSeen = true }
        #expect(await inbox.all()?.map(\.isSeen) == [true])
    }

    @Test("a deleted automation and Inbox item come back after the host starts again, and nothing else does")
    func restoreAfterRestart() async throws {
        let fixture = try Fixture()
        let parts = try trashing(fixture)
        let first = InProcessHost(automations: parts)
        let before = try await connect(to: first)
        let entry = try await HostAutomations(client: before).create(
            Automation(id: UUID(), name: "Morning logs", schedule: .everyHour),
            prompt: "Look at the logs."
        )
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Morning logs",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            title: "Digest",
            kind: .digest
        )
        try await HostInbox(client: before).write(item)
        let deletion = try await HostAutomations(client: before).delete(entry.slug)
        let trashed = try #require(try await HostInbox(client: before).trash(item.id))
        await before.disconnect()

        let again = InProcessHost(automations: parts)
        let client = try await connect(to: again)
        defer { Task { await client.disconnect() } }
        let automations = HostAutomations(client: client)
        let inbox = HostInbox(client: client)
        // Only what the host trashed: not another item's path, nor a folder under another slug.
        await #expect(throws: AutomationStoreError.self) { try await inbox.restore(UUID(), from: trashed) }
        var elsewhere = deletion
        elsewhere.slug = "elsewhere"
        await #expect(throws: AutomationStoreError.self) { try await automations.restore(elsewhere) }

        // A restore that fails leaves the Undo standing.
        let taken = fixture.places.automation(entry.slug)
        try FileManager.default.createDirectory(at: taken, withIntermediateDirectories: true)
        await #expect(throws: AutomationStoreError.self) { try await automations.restore(deletion) }
        try FileManager.default.removeItem(at: taken)
        try await automations.restore(deletion)
        #expect(await automations.list().map(\.slug) == [entry.slug])
        try await inbox.restore(item.id, from: trashed)
        #expect(await inbox.item(item.id) == item)
        // Each comes back once.
        await #expect(throws: AutomationStoreError.self) { try await inbox.restore(item.id, from: trashed) }
        await #expect(throws: AutomationStoreError.self) { try await automations.restore(deletion) }
    }

    @Test("a client reads the requests, takes the window's, finds a run, follows its output, asks of its session")
    func requestsAndRuns() async throws {
        let fixture = try Fixture()
        var parts = fixture.parts
        let alive = Mutex(true)
        parts.schedulerIsAlive = { alive.withLock { $0 } }
        let host = InProcessHost(automations: parts)
        let client = try await connect(to: host)
        defer { Task { await client.disconnect() } }
        let automations = HostAutomations(client: client)
        let item = UUID()
        let changes = automations.requestChanges()
        let answer = try await automations.request(.answer(itemID: item, label: "Yes"))
        let show = try await automations.request(.showItem(item))
        // Both at the scheduler's same moment: their order is the files'.
        #expect(Set(await automations.pendingRequests()?.map(\.id) ?? []) == [answer.id, show.id])
        // The scheduler's are its own to take.
        #expect(await automations.take(answer.id) == false)
        // Of two takes at once, one gets the request.
        async let first = automations.take(show.id)
        async let second = automations.take(show.id)
        #expect([await first, await second].filter { $0 } == [true])
        #expect(await automations.take(show.id) == false)
        #expect(await automations.pendingRequests()?.map(\.id) == [answer.id])
        var told = 0
        for await _ in changes {
            told += 1
            if told == 2 { break }
        }
        #expect(told == 2)

        let runs = AutomationRunStore(places: fixture.places, log: SilentLog())
        let run = AutomationRun(
            id: UUID(),
            automationID: UUID(),
            status: .running,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000),
            sessionID: "session"
        )
        try runs.write(run)
        try runs.createOutput(of: run)
        runs.appendOutput(Data("first ".utf8), of: run)
        #expect(await automations.find(run.id) == run)
        #expect(await automations.find(UUID()) == nil)
        #expect(await automations.sessionInUse(run: run.id, session: "session") == true)
        alive.withLock { $0 = false }
        #expect(await automations.sessionInUse(run: run.id, session: "session") == false)

        var printed = Data()
        for try await data in automations.followOutput(of: run) {
            printed += data
            if printed == Data("first ".utf8) { runs.appendOutput(Data("second".utf8), of: run) }
            if printed.count >= 12 { break }
        }
        #expect(printed == Data("first second".utf8))

        // A host that does not answer says nothing, rather than "not in use" or "nothing runs".
        await client.disconnect()
        #expect(await automations.sessionInUse(run: run.id, session: "session") == nil)
        #expect(await automations.running() == nil)
        #expect(await automations.pendingRequests() == nil)
    }

    /// Calls Drakkar's tool `tool` as the agent of the pane `agent` does on its machine, through `/mcp`.
    private static func tool(
        _ tool: String,
        _ arguments: JSONValue = [:],
        agent: String = "pane",
        on host: InProcessHost
    ) async throws -> (text: String, isError: Bool) {
        let message: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": .string(tool), "arguments": arguments],
        ]
        let body = Array(try JSONEncoder().encode(message))
        let answer = await host.engine.receiveHook(HookRequest(route: .mcp, agent: .claude, agentID: agent, body: body))
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(answer.body))
        let result = try #require(json["result"])
        return (result["content"]?.arrayValue?.first?["text"]?.stringValue ?? "", result["isError"] == true)
    }

    @Test("a server's agent reaches its project's automations through /mcp; what it saves waits for Allow")
    func agentTools() async throws {
        let fixture = try Fixture()
        let project = try fixture.temp.folder("project")
        let path = AutomationToolAnswers.projectPath(of: project)
        let mine = try await fixture.make("Morning logs") { $0.projectPath = path }
        _ = try await fixture.make("Other logs") { $0.projectPath = "/elsewhere" }
        let host = InProcessHost(automations: fixture.parts)
        let client = try await connect(to: host)
        let place = AgentWorkspace(project: path, folder: path, projectName: "Site")
        _ = try await client.call(.agentPlace, AgentPlacement(agentID: "pane", workspace: place))
        await client.disconnect()

        let list = try await Self.tool(AutomationMCPTools.automationList, on: host)
        #expect(list.text.contains(#""name":"Morning logs""#) && list.text.contains(#""project":"Site""#))
        #expect(!list.text.contains("Other logs"), "\(list.text)")

        let saved = try await Self.tool(
            AutomationMCPTools.automationSave,
            ["name": "Nightly", "prompt": "Check the build."],
            on: host
        )
        #expect(!saved.isError, "\(saved.text)")
        #expect(saved.text.contains(#""waits_for_allow":true"#) && saved.text.contains("on this server"))
        let proposed = try #require(await fixture.parts.store().list().first { $0.displayName == "Nightly" })
        #expect(proposed.automation?.projectPath == path && proposed.allowRequest != nil)

        let waiting = try await Self.tool(AutomationMCPTools.automationRun, ["automation": "Nightly"], on: host)
        #expect(waiting.isError && waiting.text.hasPrefix("Nightly waits for the user's Allow"))
        let started = try await Self.tool(AutomationMCPTools.automationRun, ["automation": "Morning logs"], on: host)
        #expect(!started.isError && started.text.contains(#""started":true"#), "\(started.text)")
        let requests = AutomationRequestFolder(places: fixture.places, log: SilentLog()).pending()
        #expect(requests.map(\.action) == [.runNow(automationID: mine.id)])
        let result = try await Self.tool(AutomationMCPTools.automationResult, ["automation": "Morning logs"], on: host)
        #expect(result.text.contains("It has no runs yet"), "\(result.text)")
        let other = try await Self.tool(AutomationMCPTools.automationRun, ["automation": "Other logs"], on: host)
        #expect(other.isError && other.text.hasPrefix("No automation Other logs here"))

        let connection = try await Self.tool(AutomationMCPTools.connectionSave, ["name": "logs"], on: host)
        #expect(connection.isError && connection.text.hasPrefix("Not changed: you run on a server"))
        let guide = try await Self.tool(AutomationMCPTools.automationGuide, on: host)
        #expect(!guide.isError && guide.text == AutomationGuide.guide(inScratch: false))
        let stranger = try await Self.tool(AutomationMCPTools.automationList, agent: "pane-nowhere", on: host)
        #expect(stranger.isError)
    }

    @Test("a daemon's scheduler stays when nothing runs, acts on a request as it comes, and ends with its task")
    func daemonScheduler() async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Morning logs") { $0.showInInbox = .always }
        let runner = fixture.runner()
        let serving = Task { await runner.serve(interval: .milliseconds(50), untilIdle: false) }
        // Nothing runs and nothing is asked: a background program would have ended by now.
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.inbox.all().isEmpty)
        try AutomationRequestFolder(places: fixture.places, log: SilentLog())
            .submit(.runNow(automationID: automation.id), now: fixture.clock.now)
        let deadline = ContinuousClock.now + .seconds(30)
        while fixture.inbox.all().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(fixture.inbox.all().first?.automationID == automation.id)
        serving.cancel()
        #expect(await serving.value == 0)
    }
}
