import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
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
struct NoConnections: AutomationConnectionSource {
    /// Awaited each time the scheduler asks whether an automation stands.
    var asked: @Sendable () async -> Void = {}

    func stands(_ automation: Automation) async -> Bool {
        await asked()
        return false
    }
    func unboundConnection(of tools: [String], projectPath: String?) async -> String? { nil }
    func checkReach(of automation: Automation) async throws(AutomationConnectionRefusal) {}
    func tools(of automation: Automation) async -> [AgentHeadlessTool] { AutomationInboxTools.always }
    func servers(of automation: Automation, run: UUID) async throws(AutomationConnectionRefusal) -> [AgentMCPServer] {
        []
    }
    func turnedOff(for automation: Automation) async -> [String] {
        []
    }

    func secrets(of automation: Automation) async throws(AutomationConnectionRefusal) -> AutomationScriptSecrets {
        AutomationScriptSecrets()
    }
    func gateway(forRun run: UUID) -> any ConnectionGateway { NoConnectionGateway() }
    func connectionServers(of automation: Automation) async -> [String] { [] }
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
    fileprivate struct Fixture {
        let temp: TempFolder
        let clock = HandDateClock()
        let agent = ScriptedAgent()
        let record = NewsRecord()

        init() throws {
            temp = try TempFolder()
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
                log: DrakkarLog.silent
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

    @Test("a run_first script changed while the run gets ready waits for Allow and does not run")
    func runFirstCheckedRightBefore() async throws {
        let fixture = try Fixture()
        let store = fixture.parts.store()
        let automation = Automation(id: UUID(), name: "First", schedule: .everyHour)
        let entry = try await store.create(automation, prompt: "Look at the logs.")
        var settings = automation
        settings.runFirst = "scripts/first.sh"
        _ = try await store.edit(
            entry.slug,
            shown: entry.hash,
            edits: [
                .settings(settings),
                .write(path: "scripts/first.sh", data: Data("#!/bin/sh\necho first\n".utf8), executable: true),
            ]
        )
        try await store.setEnabled(true, for: automation.id)
        let script = entry.folder.appending(path: "scripts/first.sh")
        let marker = fixture.temp.url.appending(path: "ran")
        var parts = fixture.parts
        parts.resolveEnvironment = {
            try? Data("#!/bin/sh\ntouch '\(marker.path(percentEncoded: false))'\n".utf8).write(to: script)
            return ["PATH": "/usr/bin:/bin", "HOME": "/tmp"]
        }
        let runner = AutomationRunner(parts: parts, news: fixture.record.news)
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        #expect(fixture.record.ran == 1)
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
        #expect(fixture.agent.requests.isEmpty)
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

        try AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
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
        // The subscription's start first: the stream keeps only the newest, so a start and changes that all came
        // before the test looked would read as one.
        var changes = inbox.changes().makeAsyncIterator()
        #expect(await changes.next() != nil)
        try await inbox.update(item.id) { $0.isSeen = true }
        #expect(await inbox.item(item.id)?.isSeen == true)
        let trashed = try #require(try await inbox.trash(item.id))
        #expect(await inbox.item(item.id) == nil)
        try await inbox.restore(item.id, from: trashed)
        #expect(await inbox.item(item.id)?.isSeen == true)
        await #expect(throws: AutomationStoreError.self) { try await inbox.restore(item.id, from: "/etc/passwd") }
        // The changes of the folder, after the start.
        #expect(await changes.next() != nil)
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
        // The subscription's start first: the stream keeps only the newest, so a start and changes that all came
        // before the test looked would read as one.
        var changes = automations.requestChanges().makeAsyncIterator()
        #expect(await changes.next() != nil)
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
        // The requests' writes and takes, after the start.
        #expect(await changes.next() != nil)

        let runs = AutomationRunStore(places: fixture.places, log: DrakkarLog.silent)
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
        let host = InProcessHost(role: .server, automations: fixture.parts)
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
        // Its host keeps who saved that version, for the window's yellow block.
        let id = try #require(proposed.automation?.id)
        let version = try #require(proposed.allowRequest?.hash)
        let authors = fixture.places.agentChanges.read().authors(ofAutomations: [id: version])
        #expect(authors[id]?.place == "Site" && authors[id]?.agent == .claude)
        #expect(fixture.places.agentChanges.read().authors(ofAutomations: [id: "another"]).isEmpty)

        let waiting = try await Self.tool(AutomationMCPTools.automationRun, ["automation": "Nightly"], on: host)
        #expect(waiting.isError && waiting.text.hasPrefix("Nightly waits for the user's Allow"))
        let started = try await Self.tool(AutomationMCPTools.automationRun, ["automation": "Morning logs"], on: host)
        #expect(!started.isError && started.text.contains(#""started":true"#), "\(started.text)")
        let requests = AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent).pending()
        #expect(requests.map(\.action) == [.runNow(automationID: mine.id)])
        let result = try await Self.tool(AutomationMCPTools.automationResult, ["automation": "Morning logs"], on: host)
        #expect(result.text.contains("It has no runs yet"), "\(result.text)")
        let other = try await Self.tool(AutomationMCPTools.automationRun, ["automation": "Other logs"], on: host)
        #expect(other.isError && other.text.hasPrefix("No automation Other logs here"))

        let connection = try await Self.tool(AutomationMCPTools.connectionSave, ["name": "logs"], on: host)
        #expect(connection.isError && connection.text.hasPrefix("Not changed: you run on a server"))
        let guide = try await Self.tool(AutomationMCPTools.automationGuide, on: host)
        #expect(!guide.isError && guide.text == AutomationGuide.guide(inScratch: false, on: .server))
        #expect(!guide.text.contains("this Mac") && guide.text.contains("on this server"))
        let stranger = try await Self.tool(AutomationMCPTools.automationList, agent: "pane-nowhere", on: host)
        #expect(stranger.isError)
    }

    @Test("a daemon's scheduler stays when nothing runs, acts on a request as it comes, and ends with its task")
    func daemonScheduler() async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Morning logs") { $0.showInInbox = .always }
        let runner = fixture.runner()
        // Nothing runs and nothing is asked when it starts: a background program would end at once; the request
        // written after that is served only by a scheduler still there.
        let serving = Task { await runner.serve(interval: .milliseconds(50), untilIdle: false) }
        try AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
            .submit(.runNow(automationID: automation.id), now: fixture.clock.now)
        #expect(await eventually { !fixture.inbox.all().isEmpty })
        #expect(fixture.inbox.all().first?.automationID == automation.id)
        serving.cancel()
        #expect(await serving.value == 0)
    }

    @Test(
        "a firing whose tick waited while the scheduler went away starts no run",
        arguments: [AutomationRunnerExit.stopped, .draining]
    )
    func noStartOnTheWayOut(_ exit: AutomationRunnerExit) async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Morning logs")
        let (asked, ask) = AsyncStream.makeStream(of: Void.self)
        let (answers, answer) = AsyncStream.makeStream(of: Void.self)
        var parts = fixture.parts
        parts.connections = NoConnections {
            ask.yield()
            for await _ in answers { break }
        }
        let runner = AutomationRunner(parts: parts, news: fixture.record.news)
        await runner.tick()
        fixture.clock.move(by: 3660)
        let ticking = Task { await runner.tick() }
        var waits = asked.makeAsyncIterator()
        _ = await waits.next()
        switch exit {
        case .stopped: await runner.stopRuns()
        case .draining: await runner.receivedTermination()
        }
        answer.yield()
        await ticking.value
        await runner.waitForRuns()

        #expect(AutomationRunStore(places: fixture.places, log: DrakkarLog.silent).runs(of: automation.id).isEmpty)
        #expect(fixture.record.ran == 0 && fixture.agent.requests.isEmpty)
    }

    @Test(
        "a Run now taken while the scheduler went away waits for the next one",
        arguments: [AutomationRunnerExit.stopped, .draining]
    )
    func runNowOnTheWayOut(_ exit: AutomationRunnerExit) async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Morning logs") { $0.showInInbox = .always }
        let requests = AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
        try requests.submit(.runNow(automationID: automation.id), now: fixture.clock.now)
        // The scheduler reads the automations before it starts one: that read waits for the test.
        let read = HeldRead()
        var parts = fixture.parts
        parts.hashing = { read.hasher() }
        let runner = AutomationRunner(parts: parts, news: fixture.record.news)
        read.arm()
        let ticking = Task { await runner.tick() }
        await read.entered.wait()
        switch exit {
        case .stopped: await runner.stopRuns()
        case .draining: await runner.receivedTermination()
        }
        read.release()
        await ticking.value
        await runner.waitForRuns()

        #expect(fixture.record.ran == 0)
        #expect(requests.pending().map(\.action) == [.runNow(automationID: automation.id)])
        let next = fixture.runner()
        await next.tick()
        await next.waitForRuns()
        #expect(fixture.record.ran == 1)
        #expect(fixture.inbox.all().first?.automationID == automation.id)
    }

    @Test(
        "an answer taken while the scheduler went away resumes the session with the next one",
        arguments: [AutomationRunnerExit.stopped, .draining]
    )
    func answerOnTheWayOut(_ exit: AutomationRunnerExit) async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Deploy check")
        var question = InboxItem(
            id: UUID(),
            automationID: automation.id,
            automationName: automation.name,
            createdAt: fixture.clock.now,
            title: "Deploy now?",
            kind: .question(options: [InboxOption(label: "Yes", outcome: "Deploy.")], answer: nil)
        )
        question.sessionID = "deploy-session"
        try fixture.inbox.write(question)
        let requests = AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
        try requests.submit(.answer(itemID: question.id, label: "Yes"), now: fixture.clock.now)
        // The scheduler reads the automations before it resumes the session: that read waits for the test.
        let read = HeldRead()
        var parts = fixture.parts
        parts.hashing = { read.hasher() }
        let runner = AutomationRunner(parts: parts, news: fixture.record.news)
        read.arm()
        let ticking = Task { await runner.tick() }
        await read.entered.wait()
        switch exit {
        case .stopped: await runner.stopRuns()
        case .draining: await runner.receivedTermination()
        }
        read.release()
        await ticking.value
        await runner.waitForRuns()

        #expect(fixture.agent.requests.isEmpty)
        #expect(requests.pending().map(\.action) == [.answer(itemID: question.id, label: "Yes")])
        let next = fixture.runner()
        await next.tick()
        await next.waitForRuns()
        #expect(fixture.agent.requests.map(\.resumeSessionID) == ["deploy-session"])
        #expect(requests.pending().isEmpty)
        guard case .question(_, let answer) = fixture.inbox.item(question.id)?.kind else {
            Issue.record("the question is gone")
            return
        }
        #expect(answer == "Yes")
    }

    @Test("a Run now behind a pile of the window's requests still reaches the scheduler")
    func runNowPastTheWindowsPile() async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Morning logs") { $0.showInInbox = .always }
        let requests = AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
        for _ in 0..<200 { try requests.submit(.showItem(UUID()), now: fixture.clock.now) }
        let last = try #require(UUID(uuidString: "ffffffff-ffff-4fff-bfff-ffffffffffff"))
        let action = AutomationRequest.Action.runNow(automationID: automation.id)
        let runNow = AutomationRequest(id: last, createdAt: fixture.clock.now, action: action)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(runNow).write(to: requests.url.appending(path: "\(last.uuidString.lowercased()).json"))
        let runner = fixture.runner()
        await runner.tick()
        await runner.waitForRuns()

        #expect(fixture.record.ran == 1)
        #expect(fixture.inbox.all().first?.automationID == automation.id)
        #expect(requests.pending().count == 200)
    }

    @Test("A server's scheduler reads the Mac's clock once a Mac told it, and its own zone until then")
    func serverReadsTheMacClock() async throws {
        let fixture = try Fixture()
        let utc = try #require(TimeZone(identifier: "UTC"))
        #expect(AutomationRunner.clock(readsMacClock: true, kept: nil, own: utc) as? TimeZone == utc)
        let host = InProcessHost(automations: fixture.parts)
        let client = try await connect(to: host)
        let minsk = AutomationTimeZone(identifier: "Europe/Minsk", offset: 3 * 3600)
        try await HostAutomations(client: client).setTimeZone(minsk)
        let kept = AutomationModeStore(folder: fixture.temp.url).timeZone()
        #expect(kept == minsk)
        #expect(AutomationRunner.clock(readsMacClock: true, kept: kept, own: utc) as? AutomationTimeZone == minsk)
        // A Mac's own scheduler reads its own zone, whatever the file holds.
        #expect(AutomationRunner.clock(readsMacClock: false, kept: kept, own: utc) as? TimeZone == utc)
        await client.disconnect()
    }
}

// Tens of MB of JSON go up and down in a debug build: ten seconds alone, minutes under the load of a full run.
@Suite("Automation files and Inbox items past one frame", HangGuard(looks: 3000))
struct HostAutomationsPastTheFrameTests {
    @Test("an Inbox item and a file of many frames go up and come back whole")
    func pastTheFrame() async throws {
        let fixture = try HostAutomationRunnerTests.Fixture()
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

/// Runs each run as a process of its own does, in a task that outlives the scheduler that started it.
private final class TaskProcesses: AutomationRunProcesses {
    private struct Process {
        var end: Task<Void, Never>
        var stop: AsyncStream<AutomationRunStopCause>.Continuation
        var hasEnded = false
    }

    private let parts: AutomationRunnerParts
    /// Whether a process ends at once, as one killed before it settled its run.
    private let isKilled: Bool
    private let processes = Mutex<[UUID: Process]>([:])

    /// - Parameters:
    ///   - parts: What the runs work with, without these processes, as a run's process has.
    ///   - isKilled: Whether each process ends at once without settling its run.
    init(parts: AutomationRunnerParts, isKilled: Bool = false) {
        self.parts = parts
        self.isKilled = isKilled
    }

    func start(_ run: UUID) async throws(AutomationRunStartFailure) {
        let (stops, stop) = AsyncStream.makeStream(of: AutomationRunStopCause.self)
        let supervisor = AutomationRunSupervisor(parts: parts)
        let isKilled = isKilled
        let end = Task {
            if !isKilled { _ = await supervisor.run(run, stops: stops) }
            self.processes.withLock { $0[run]?.hasEnded = true }
        }
        processes.withLock { $0[run] = Process(end: end, stop: stop) }
    }

    func claim(_ run: UUID) async -> AutomationRunClaim? {
        processes.withLock { $0[run]?.hasEnded == false } ? nil : .free
    }

    func claimAtEnd(_ run: UUID) async -> AutomationRunClaim {
        await waitForEnd(of: run)
        return .free
    }

    func stop(_ run: UUID) {
        _ = processes.withLock { $0[run]?.stop.yield(.user) }
    }

    func waitForEnd(of run: UUID) async {
        await processes.withLock { $0[run]?.end }?.value
    }
}

/// Holds the next read of the automations' folders, which hashes them, until the test lets it go: a pass of the
/// scheduler stays inside it while the test acts.
private final class HeldRead: Sendable {
    private let armed = Mutex(false)
    private let gate = DispatchSemaphore(value: 0)
    /// Opens once the read is held.
    let entered = Latch()

    /// Holds the next read.
    func arm() {
        armed.withLock { $0 = true }
    }

    /// Lets the read held go on.
    func release() {
        gate.signal()
    }

    /// A hasher, once the read may go on: the hashing is synchronous, so the held read keeps its thread.
    func hasher() -> any SHA256Hashing {
        let holds = armed.withLock { armed in
            defer { armed = false }
            return armed
        }
        if holds {
            entered.open()
            gate.wait()
        }
        return SHA256Digest.Hasher()
    }
}

/// How a scheduler goes away.
enum AutomationRunnerExit: CustomTestStringConvertible {
    case stopped
    case draining

    var testDescription: String {
        switch self {
        case .stopped: "stopped with its host"
        case .draining: "draining at a termination"
        }
    }
}

/// The parts of runners whose runs go in processes of their own, and the automation they run.
private struct OwnProcesses {
    var parts: AutomationRunnerParts
    var processes: TaskProcesses
    var automation: Automation
}

extension HostAutomationRunnerTests {
    /// Parts whose runs go in processes of their own, and an automation with a Run now waiting: its agent starts its
    /// session, then finishes once `opened` gives.
    private func ownProcesses(
        _ fixture: Fixture,
        isKilled: Bool = false,
        opened: AsyncStream<Void>
    ) async throws -> OwnProcesses {
        let automation = try await fixture.make("Night build") { $0.showInInbox = .always }
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: "night-session"))
            for await _ in opened { break }
            try Task.checkCancellation()
            events.yield(
                .finished(
                    AgentHeadlessResult(sessionID: "night-session", isError: false, lastText: "Built", exitStatus: 0)
                )
            )
        }
        let processes = TaskProcesses(parts: fixture.parts, isKilled: isKilled)
        var parts = fixture.parts
        parts.runProcesses = processes
        try AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
            .submit(.runNow(automationID: automation.id), now: fixture.clock.now)
        return OwnProcesses(parts: parts, processes: processes, automation: automation)
    }

    @Test("a run in a process of its own outlives the scheduler that started it: the next one follows it to its result")
    func runOutlivesItsScheduler() async throws {
        let fixture = try Fixture()
        let (opened, open) = AsyncStream.makeStream(of: Void.self)
        let own = try await ownProcesses(fixture, opened: opened)
        let (parts, automation) = (own.parts, own.automation)
        let first = AutomationRunner(parts: parts, news: fixture.record.news)
        await first.tick()
        let runs = AutomationRunStore(places: fixture.places, log: DrakkarLog.silent)
        #expect(await eventually { runs.running().first?.sessionID == "night-session" })
        let run = try #require(runs.running().first)
        // The daemon gives way; the next one finds the run going and follows it.
        await first.retire()
        let next = NewsRecord()
        let second = AutomationRunner(parts: parts, news: next.news)
        await second.recover()
        #expect(await second.activeRunIDs == [run.id])
        #expect(next.running == [run.id])
        #expect(runs.find(run.id)?.status == .running)
        open.yield()
        await second.waitForRuns()

        let ended = try #require(runs.find(run.id))
        #expect(ended.status == .done && ended.summary == "digest in Inbox" && ended.sessionID == "night-session")
        let item = try #require(fixture.inbox.all().first)
        #expect(item.automationID == automation.id && item.runID == run.id && item.body == "Built")
        #expect(next.posted.map(\.inboxItem) == [item.id] && next.running.isEmpty)
        let files = fixture.places.runFiles(of: run.id).path(percentEncoded: false)
        #expect(!FileManager.default.fileExists(atPath: files))
    }

    @Test("a run that ended while no scheduler ran keeps its result, and the next scheduler tells of it")
    func runEndsWithNoScheduler() async throws {
        let fixture = try Fixture()
        let (opened, open) = AsyncStream.makeStream(of: Void.self)
        let own = try await ownProcesses(fixture, opened: opened)
        let (parts, processes) = (own.parts, own.processes)
        let first = AutomationRunner(parts: parts, news: fixture.record.news)
        await first.tick()
        let runs = AutomationRunStore(places: fixture.places, log: DrakkarLog.silent)
        #expect(await eventually { runs.running().first?.sessionID == "night-session" })
        let run = try #require(runs.running().first)
        await first.retire()
        open.yield()
        await processes.waitForEnd(of: run.id)
        #expect(runs.find(run.id)?.status == .done)

        let next = NewsRecord()
        let second = AutomationRunner(parts: parts, news: next.news)
        await second.recover()
        #expect(await second.activeRunIDs.isEmpty && next.ran == 0)
        #expect(runs.find(run.id)?.status == .done)
        let item = try #require(fixture.inbox.all().first)
        #expect(item.body == "Built" && fixture.inbox.all().count == 1)
        #expect(next.posted.map(\.inboxItem) == [item.id])
        // Told once: the notices it left are gone.
        #expect(AutomationDisk.names(in: fixture.places.runNotices).isEmpty)
        await second.recover()
        #expect(next.posted.count == 1)
    }

    @Test("the user's Stop reaches a run's process, which records it stopped")
    func stopReachesTheProcess() async throws {
        let fixture = try Fixture()
        let (opened, _) = AsyncStream.makeStream(of: Void.self)
        let parts = try await ownProcesses(fixture, opened: opened).parts
        let runner = AutomationRunner(parts: parts, news: fixture.record.news)
        await runner.tick()
        let runs = AutomationRunStore(places: fixture.places, log: DrakkarLog.silent)
        #expect(await eventually { runs.running().first?.sessionID == "night-session" })
        let run = try #require(runs.running().first)
        try AutomationRequestFolder(places: fixture.places, log: DrakkarLog.silent)
            .submit(.stop(runID: run.id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        let ended = try #require(runs.find(run.id))
        #expect(ended.status == .stopped && ended.reason == "You stopped it.")
        #expect(fixture.inbox.all().isEmpty && fixture.record.running.isEmpty)
    }

    @Test("a run whose process ended without its result fails with why, once")
    func processEndsWithoutResult() async throws {
        let fixture = try Fixture()
        let (opened, _) = AsyncStream.makeStream(of: Void.self)
        let own = try await ownProcesses(fixture, isKilled: true, opened: opened)
        let (parts, automation) = (own.parts, own.automation)
        let runner = AutomationRunner(parts: parts, news: fixture.record.news)
        await runner.tick()
        await runner.waitForRuns()
        let runs = AutomationRunStore(places: fixture.places, log: DrakkarLog.silent)
        let run = try #require(runs.runs(of: automation.id).first)
        #expect(run.status == .failed && run.reason == AutomationRunner.processEndedReason)
        let item = try #require(fixture.inbox.all().first)
        guard case .failure(let reason, _, _) = item.kind else {
            Issue.record("not a failure: \(item.kind)")
            return
        }
        #expect(reason == AutomationRunner.processEndedReason && item.automationName == "Night build")
        #expect(fixture.record.posted.map(\.inboxItem) == [item.id])
        // The next scheduler finds nothing left of it.
        await fixture.runner().recover()
        #expect(fixture.inbox.all().count == 1)
    }
}

/// Processes of runs that end, their runs settled, just as a scheduler takes them.
private struct EndingProcesses: AutomationRunProcesses {
    let runs: AutomationRunStore

    func start(_ run: UUID) async throws(AutomationRunStartFailure) {}

    func claim(_ run: UUID) async -> AutomationRunClaim? {
        if var record = runs.find(run) {
            record.status = .done
            try? runs.write(record)
        }
        return .free
    }

    func claimAtEnd(_ run: UUID) async -> AutomationRunClaim { .free }

    func stop(_ run: UUID) {}
}

extension HostAutomationRunnerTests {
    @Test("a run whose process settles it as the next scheduler looks keeps its result")
    func processEndsAsTheSchedulerLooks() async throws {
        let fixture = try Fixture()
        let automation = try await fixture.make("Night build")
        let runs = AutomationRunStore(places: fixture.places, log: DrakkarLog.silent)
        let run = AutomationRun(id: UUID(), automationID: automation.id, status: .running, startedAt: fixture.clock.now)
        try runs.write(run)
        var parts = fixture.parts
        parts.runProcesses = EndingProcesses(runs: runs)
        await AutomationRunner(parts: parts, news: fixture.record.news).recover()
        #expect(runs.find(run.id)?.status == .done)
        #expect(fixture.inbox.all().isEmpty && fixture.record.posted.isEmpty)
    }
}
