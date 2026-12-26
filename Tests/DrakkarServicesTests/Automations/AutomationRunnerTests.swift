import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("The background program's runs")
struct AutomationRunnerTests {
    // MARK: - The schedule

    @Test("A firing during a run starts nothing, and once after the run ends if still within its limit")
    func overlap() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let finish = AsyncStream<Void>.makeStream()
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: "first"))
            for await _ in finish.stream {}
            events.yield(.finished(AgentHeadlessResult(isError: false, exitStatus: 0)))
        }
        let runner = fixture.runner()

        await fixture.tickUntilFiring(runner)
        #expect(await eventually { fixture.agent.requests.count == 1 })

        // Past the next firing, and still within the run's limit.
        fixture.clock.move(by: 3570)
        await runner.tick()
        await runner.tick()
        #expect(await runner.activeRunIDs.count == 1)
        #expect(fixture.agent.requests.count == 1)

        finish.continuation.finish()
        #expect(await eventually { await runner.activeRunIDs.isEmpty })
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 2)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 2)
        #expect(try fixture.records(of: entry).count == 2)
    }

    @Test("An automation whose connection is gone stands; the schedule goes on when it is back")
    func standsWithoutConnection() async throws {
        let fixture = try AutomationRunnerFixture()
        _ = try await fixture.make { $0.tools = ["tracker.search"] }
        let runner = fixture.runner()

        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(fixture.agent.requests.isEmpty)

        let tracker = Connection(name: "tracker", kind: .mcpHTTP(MCPHTTPServer(url: "https://x.dev/mcp")))
        _ = try await fixture.connections.saveFromForm(tracker, replacing: nil)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 1)
    }

    @Test("A firing past its limit starts nothing, leaves a row, and is not asked about again")
    func missedPastLimit() async throws {
        let fixture = try AutomationRunnerFixture()
        let firing = fixture.clock.now
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let time = try #require(AutomationTime(hour: calendar.component(.hour, from: firing), minute: 0))
        let entry = try await fixture.make(schedule: .daily(time)) { $0.missedWithinHours = 1 }
        let runner = fixture.runner()

        fixture.clock.set(firing.addingTimeInterval(-1800))
        await runner.tick()
        // A Mac asleep over the firing wakes 2 hours after it: beyond the limit of 1.
        fixture.clock.set(firing.addingTimeInterval(7200))
        await runner.tick()
        #expect(fixture.agent.requests.isEmpty)
        let rows = try fixture.records(of: entry)
        #expect(rows.map(\.status) == [.skipped])
        #expect(rows.first?.reason?.contains("past its limit") == true)
        await runner.tick()
        #expect(try fixture.records(of: entry).count == 1)
    }

    @Test("A new automation doesn't start at once for a firing from before it was first seen")
    func firstSeen() async throws {
        let fixture = try AutomationRunnerFixture()
        try await fixture.make()
        let runner = fixture.runner()
        fixture.clock.move(by: 600)
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
        #expect(fixture.agent.requests.isEmpty)
    }

    @Test(
        "A tick set long after the last run moves the schedule forward; the same schedule without it would run",
        arguments: [1800, 3599, 1]
    )
    func tickingMovesForward(secondsPastTheHour: Int) async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let schedule = FileAutomationScheduleStore(places: AutomationPlaces(folder: fixture.support.url))
        let hour = fixture.clock.now
        // Mid-hour, and a second before and after an hour's firing.
        let moment = hour.addingTimeInterval(TimeInterval(secondsPastTheHour))
        // The last run was days ago, and an hour's firing has passed since then.
        try await schedule.recordRun(of: id, at: moment.addingTimeInterval(-86400 * 3))
        let runner = fixture.runner()

        try await fixture.store { moment }.setEnabled(true, for: id)
        let ticked = try #require(await fixture.catalog.list().first { $0.slug == entry.slug })
        #expect(ticked.enabledAt == moment)
        fixture.clock.set(moment)
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
        #expect(fixture.agent.requests.isEmpty)

        // The next firing is one the user wants.
        fixture.clock.set(hour.addingTimeInterval(3601))
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 1)
    }

    @Test("A run counts its start as the moment the schedule goes on from")
    func runStartMovesSince() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let started = try #require(try fixture.records(of: entry).first?.startedAt)
        #expect(
            try await FileAutomationScheduleStore(places: AutomationPlaces(folder: fixture.support.url)).since(
                of: fixture.id(of: entry),
                now: Date()
            )
                == started
        )
    }

    @Test("Off runs nothing by a schedule, While Drakkar is open only while it is")
    func modes() async throws {
        let fixture = try AutomationRunnerFixture()
        try await fixture.make()
        let runner = fixture.runner()
        await runner.tick()
        fixture.clock.move(by: 3660)

        try fixture.modes.write(.off)
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)

        try fixture.modes.write(.whileOpen)
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)

        fixture.isAppRunning = true
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 1)
    }

    @Test("An automation not ticked never fires, and Run now works with no tick in any mode")
    func runNowWithoutTick() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        try fixture.modes.write(.off)
        let runner = fixture.runner()
        await runner.tick()
        fixture.clock.move(by: 3660)
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)

        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 1)
        #expect(fixture.requests.pending().isEmpty)
    }

    @Test("What an agent asks to change keeps the version allowed on its schedule, and one banner tells of it")
    func agentsRequest() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let runner = fixture.runner()
        await runner.tick()
        let author = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: fixture.clock.now)
        let asked = try await fixture.store.ask(
            entry.slug,
            settings: try #require(entry.automation),
            files: [.write(path: "PROMPT.md", data: Data("Another.".utf8))],
            by: FileAutomationStore.Asker(author: author)
        )
        #expect(asked.isRunnable && asked.asked != nil)
        fixture.clock.move(by: 3660)
        await runner.tick()
        await runner.tick()
        #expect(await eventually { fixture.agent.requests.count == 1 })
        #expect(
            fixture.banners.banners.map(\.title).filter { $0.contains("wants") } == [
                "Claude wants to change an automation · Morning logs"
            ]
        )
    }

    @Test("A folder that waits for Allow does not run: a row in Runs and one banner per change")
    func waitsForAllow() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let runner = fixture.runner()
        await runner.tick()
        try fixture.changeOutside(entry)
        fixture.clock.move(by: 3660)
        await runner.tick()
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
        let rows = try fixture.records(of: entry)
        #expect(rows.map(\.status) == [.waitsForAllow])
        #expect(try fixture.items(of: entry).isEmpty)
        #expect(fixture.banners.banners.map(\.title) == ["Morning logs changed"])

        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
    }

    @Test(
        "A project that is gone fails a firing in Runs with the reason, once, nothing in the Inbox, and the automation stays"
    )
    func projectGone() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.projectPath = "/no/such/project" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.tick()
        #expect(fixture.agent.requests.isEmpty)
        #expect(try fixture.items(of: entry).isEmpty)
        let rows = try fixture.records(of: entry)
        #expect(rows.map(\.status) == [.failed])
        #expect(rows.first?.reason?.contains("/no/such/project") == true)
        #expect(FileManager.default.fileExists(atPath: fixture.folder(of: entry).path(percentEncoded: false)))
    }

    // MARK: - After a crash

    @Test("A new copy marks a hung run failed, tells the Inbox, stops its marked processes and clears its files")
    func crashedRun() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.showInInbox = .never }
        let id = try fixture.id(of: entry)
        let stale = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: fixture.clock.now)
        try fixture.runs.write(stale)
        let leftover = AutomationPlaces(folder: fixture.support.url).runFiles(of: stale.id)
        try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: leftover.appending(path: "mcp.json"))

        await fixture.runner().recover()

        let record = try #require(fixture.runs.find(stale.id))
        #expect(record.status == .failed)
        #expect(record.reason?.isEmpty == false)
        #expect(fixture.leftBehind.stoppedMarks == [[stale.id.uuidString.lowercased()]])
        #expect(!FileManager.default.fileExists(atPath: leftover.path(percentEncoded: false)))
        let items = try fixture.items(of: entry)
        #expect(items.count == 1)
        guard case .failure? = items.first?.kind else {
            Issue.record("No failure item")
            return
        }
    }

    @Test("A process of a hung run stops, one whose environment says otherwise stays: the pid is someone else's")
    func foreignProcessStays() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let stale = AutomationRun(
            id: UUID(),
            automationID: try fixture.id(of: entry),
            status: .running,
            startedAt: fixture.clock.now
        )
        try fixture.runs.write(stale)
        let mark = stale.id.uuidString.lowercased()

        func spawn(mark: String?) throws -> Process {
            let process = Process()
            process.executableURL = ResignedSleep.url
            process.arguments = ["60"]
            process.environment = mark.map { [DrakkarEnvironment.automationRun: $0] } ?? [:]
            try process.run()
            return process
        }
        let ours = try spawn(mark: mark)
        let otherRun = try spawn(mark: UUID().uuidString.lowercased())
        let unmarked = try spawn(mark: nil)
        defer {
            otherRun.terminate()
            unmarked.terminate()
            ours.terminate()
        }
        // The environment shows up only once the copy has replaced the forked process.
        let ourPID = ours.processIdentifier
        #expect(
            await eventually {
                guard
                    case .value(let value) = DarwinProcessTable()
                        .environmentValue(DrakkarEnvironment.automationRun, of: ourPID)
                else { return false }
                return value == mark
            }
        )

        let runner = fixture.runner(
            leftBehind: MachineProcesses(table: DarwinProcessTable()),
            allPIDs: [ourPID, otherRun.processIdentifier, unmarked.processIdentifier]
        )
        await runner.recover()

        #expect(await eventually { kill(ourPID, 0) != 0 })
        #expect(otherRun.isRunning)
        #expect(unmarked.isRunning)
    }

    // MARK: - Limits and stopping

    @Test("A run past the limit stops as a failure with the reason, also with Never, and its processes go")
    func timeout() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.showInInbox = .never }
        fixture.agent.plan(FakeHeadlessAgent.hanging)
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        #expect(await eventually { fixture.agent.requests.count == 1 })
        #expect(fixture.agent.requests.first?.timeout == AutomationRunner.runLimit)

        fixture.passAwake(3599)
        await runner.tick()
        #expect(await runner.activeRunIDs.count == 1)
        fixture.passAwake(2)
        await runner.tick()
        await runner.waitForRuns()

        // The hourly firing that came during the run starts once it ended, in this tick when the stopped run ends
        // while the tick waits: the run that went past the limit is the first one, the last of the newest-first list.
        let record = try #require(try fixture.records(of: entry).last)
        #expect(record.status == .failed)
        #expect(record.reason == AutomationRunner.timeoutReason)
        #expect(fixture.leftBehind.stoppedMarks == [[record.id.uuidString.lowercased()]])
        guard case .failure(let reason, _, let code)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item")
            return
        }
        #expect(reason == AutomationRunner.timeoutReason)
        #expect(code == RunFailureCode.timeout)
        #expect(code.flatMap(RunFailureExplanation.ofDrakkar)?.title == "Stopped: no result after 1 hour")
    }

    @Test("The time the Mac slept through a run does not count toward its limit")
    func sleepIsNotCounted() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        fixture.agent.plan(FakeHeadlessAgent.hanging)
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        #expect(await eventually { fixture.agent.requests.count == 1 })
        let run = try #require(await runner.activeRunIDs.first)

        // Two hours with the lid closed, a few minutes of them awake.
        fixture.clock.move(by: 7200)
        fixture.awakeClock.advance(by: .seconds(300))
        await runner.tick()
        #expect(await runner.activeRunIDs == [run])
        #expect(fixture.agent.requests.count == 1)

        fixture.passAwake(3299)
        await runner.tick()
        #expect(await runner.activeRunIDs == [run])
        fixture.passAwake(2)
        await runner.tick()
        await runner.waitForRuns()
        let record = try #require(try fixture.records(of: entry).last)
        #expect(record.id == run)
        #expect(record.status == .failed)
        #expect(record.reason == AutomationRunner.timeoutReason)
    }

    @Test("A scheduled run that falls due in a dark wake starts at the first tick of a full one")
    func darkWake() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let runner = fixture.runner()
        fixture.wake.isFullyAwake = false
        await fixture.tickUntilFiring(runner)
        fixture.passAwake(30)
        await runner.tick()
        #expect(fixture.agent.requests.isEmpty)
        #expect(try fixture.records(of: entry).isEmpty)

        fixture.wake.isFullyAwake = true
        fixture.passAwake(60)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == 1)
        #expect(try fixture.records(of: entry).first?.status == .done)
    }

    @Test("The agent's own timeout reads the same, with the same code")
    func processTimeout() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        fixture.agent.plan { _, _ in throw ProcessError.timedOut(executable: "claude") }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.reason == AutomationRunner.timeoutReason)
        guard case .failure(_, _, let code)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item")
            return
        }
        #expect(code == RunFailureCode.timeout)
    }

    // MARK: - Failure codes and output

    @Test("The real 403 of a blocked network: the item keeps the agent's code, which Claude explains")
    func blockedNetwork() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        fixture.agent.plan(FakeHeadlessAgent.streaming(Array(ClaudeStreamSamples.blockedNetwork.dropFirst())))
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        guard case .failure(let reason, let output, let code)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item")
            return
        }
        #expect(reason == ClaudeStreamSamples.blockedText)
        #expect(code == "network_edge_blocked")
        #expect(code.flatMap(ClaudeFailureExplanation.of) != nil)
        #expect(output?.contains(#""api_error":"network_edge_blocked""#) == true)
        #expect(try fixture.records(of: entry).first?.sessionID == ClaudeStreamSamples.blockedSession)
    }

    @Test("A code neither Drakkar nor the agent knows is kept, and nothing explains it")
    func unknownCode() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        fixture.agent.plan(FakeHeadlessAgent.failing(reason: "Something new", code: "some_new_gate"))
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        guard case .failure(let reason, _, let code?)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item with a code")
            return
        }
        #expect(reason == "Something new")
        #expect(code == "some_new_gate")
        #expect(RunFailureExplanation.ofDrakkar(code) == nil)
        #expect(ClaudeFailureExplanation.of(code) == nil)
    }

    @Test("Output cut in the middle of a line keeps only whole lines")
    func wholeLinesOfTail() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let padding = String(repeating: "x", count: 1500)
        let lines = (0..<6).map { index in
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"\#(index) \#(padding)"}]}}"#
        }
        let output = lines.map { $0 + "\n" }.joined()
        fixture.agent.plan { _, events in
            // Pieces of odd sizes, so that the cut falls inside a line.
            var rest = Data(output.utf8)
            while !rest.isEmpty {
                events.yield(.output(Data(rest.prefix(777))))
                rest = Data(rest.dropFirst(777))
            }
            events.yield(.finished(AgentHeadlessResult(isError: true, failureReason: "Broke", exitStatus: 1)))
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        guard case .failure(_, let tail?, _)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item with output")
            return
        }
        let kept = tail.split(separator: "\n").map(String.init)
        #expect(!kept.isEmpty)
        #expect(kept.allSatisfy { lines.contains($0) })
        #expect(kept.last == lines.last)
    }

    @Test("Stop stops only this run; Stop all the rest; neither leaves an Inbox item")
    func stop() async throws {
        let fixture = try AutomationRunnerFixture()
        let first = try await fixture.make("First", ticked: false)
        let second = try await fixture.make("Second", ticked: false)
        let third = try await fixture.make("Third", ticked: false)
        fixture.agent.plan(FakeHeadlessAgent.hanging, FakeHeadlessAgent.hanging, FakeHeadlessAgent.hanging)
        let runner = fixture.runner()
        for entry in [first, second, third] {
            try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        }
        await runner.tick()
        #expect(await eventually { fixture.agent.requests.count == 3 })
        #expect(fixture.hold.isHeld)

        let firstRun = try #require(try fixture.records(of: first).first)
        try fixture.requests.submit(.stop(runID: firstRun.id), now: fixture.clock.now)
        try fixture.requests.submit(.stop(runID: UUID()), now: fixture.clock.now)
        await runner.tick()
        #expect(await eventually { await runner.activeRunIDs.count == 2 })
        #expect(try fixture.records(of: first).first?.status == .stopped)
        #expect(try fixture.records(of: second).first?.status == .running)

        try fixture.requests.submit(.stopAll, now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: second).first?.status == .stopped)
        #expect(try fixture.records(of: third).first?.status == .stopped)
        #expect(fixture.inbox.all().isEmpty)
        // The last run to end lets go of the guard after its record is gone, which ends the wait above.
        #expect(await eventually { !fixture.hold.isHeld })
        #expect(fixture.hold.holds > 0)
    }

    @Test("The Mac may sleep when the setting says so")
    func keepAwakeSetting() async throws {
        let fixture = try AutomationRunnerFixture()
        try await fixture.make()
        fixture.changeSettings { $0.keepAwakeWhileWorking = false }
        fixture.agent.plan(FakeHeadlessAgent.hanging)
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        #expect(!fixture.hold.isHeld)
        try fixture.requests.submit(.stopAll, now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
    }

    // MARK: - SIGTERM

    @Test("SIGTERM While Drakkar is open: nothing new starts, the running run finishes, the copy leaves")
    func terminationWhileOpen() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let second = try await fixture.make("Second", ticked: false)
        fixture.isAppRunning = true
        try fixture.modes.write(.whileOpen)
        let finish = AsyncStream<Void>.makeStream()
        fixture.agent.plan { _, events in
            for await _ in finish.stream {}
            events.yield(.finished(AgentHeadlessResult(isError: false, lastText: "Fine", exitStatus: 0)))
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        #expect(await eventually { fixture.agent.requests.count == 1 })

        await runner.receivedTermination()
        #expect(await runner.activeRunIDs.count == 1)
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: second)), now: fixture.clock.now)
        fixture.clock.move(by: 3570)
        await runner.tick()
        #expect(await runner.activeRunIDs.count == 1)

        finish.continuation.finish()
        #expect(await eventually { await runner.activeRunIDs.isEmpty })
        #expect(try fixture.records(of: entry).first?.status == .done)
        #expect(fixture.requests.pending().count == 1)
        #expect(await runner.serve() == 0)
    }

    @Test("SIGTERM in Always is a logout or a shutdown: runs stop at once and say why")
    func terminationAlways() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        fixture.agent.plan(FakeHeadlessAgent.hanging)
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        #expect(await eventually { fixture.agent.requests.count == 1 })

        await runner.receivedTermination()
        await runner.waitForRuns()
        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .failed)
        #expect(record.reason?.contains("shut down") == true)
    }

    @Test("SIGTERM in Off stops what runs")
    func terminationOff() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        fixture.agent.plan(FakeHeadlessAgent.hanging)
        try fixture.modes.write(.off)
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        #expect(await eventually { fixture.agent.requests.count == 1 })

        await runner.receivedTermination()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.status == .stopped)
    }

    // MARK: - The copy

    @Test("schedule:run exits with 0 when nothing runs, also on an empty folder")
    func exitsWhenIdle() async throws {
        let fixture = try AutomationRunnerFixture()
        #expect(await fixture.backgroundProgram() == 0)
    }

    @Test("A second copy leaves at once with 0 while the first holds the lock")
    func secondCopy() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let lock = try #require(try AutomationBackgroundLock.claim(fixture.support))
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        #expect(await fixture.backgroundProgram() == 0)
        #expect(fixture.agent.requests.isEmpty)
        withExtendedLifetime(lock) {}
    }

    @Test("A copy lives through a run it was started for, then leaves")
    func servesARun() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        #expect(await fixture.runner().serve(interval: .milliseconds(20)) == 0)
        #expect(fixture.agent.requests.count == 1)
        #expect(try fixture.records(of: entry).first?.status == .done)
    }

    @Test("The shell's environment isn't read until there is something to run; a failure reaches the Inbox")
    func environmentFailure() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.showInInbox = .never }
        fixture.setEnvironment(nil)
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(fixture.agent.requests.isEmpty)
        guard case .failure(let reason, _, _)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item")
            return
        }
        #expect(reason.contains("environment"))
    }

    // MARK: - The agent's request

    @Test("The agent gets the request of the run: tools, servers with the data folder, marks, folders, environment")
    func agentRequest() async throws {
        let fixture = try AutomationRunnerFixture()
        let project = try fixture.temp.folder("project")
        _ = try await fixture.connections.saveFromForm(
            Connection(name: "logs", kind: .mcpStdio(MCPStdioServer(command: "logs-server"))),
            replacing: nil
        )
        _ = try await fixture.connections.saveFromForm(
            Connection(name: "off", kind: .mcpStdio(MCPStdioServer(command: "off-server"))),
            replacing: nil
        )
        // An automation of a project takes only what is bound to it.
        let binding = ConnectionBinding(projects: [project.path(percentEncoded: false)])
        try await fixture.connections.bind(connection: "logs", to: binding)
        let entry = try await fixture.make {
            $0.projectPath = project.path(percentEncoded: false)
            $0.tools = ["logs.search", "bash", AutomationInboxTools.startTaskName]
            $0.model = "haiku"
        }
        fixture.changeSettings { $0.agentPaths[.claude] = "/opt/claude" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let request = try #require(fixture.agent.requests.first)
        let record = try #require(try fixture.records(of: entry).first)
        #expect(request.prompt == "Look at the logs.")
        #expect(request.folder == fixture.folder(of: entry))
        #expect(request.dataFolder.lastPathComponent == AutomationHashParts.dataFolder)
        #expect(request.model == "haiku")
        #expect(request.configuredProgram == "/opt/claude")
        #expect(request.project?.path(percentEncoded: false) == project.path(percentEncoded: false))
        #expect(request.marks == [DrakkarEnvironment.automationRun: record.id.uuidString.lowercased()])
        #expect(request.environment["PYTHONDONTWRITEBYTECODE"] == "1")
        #expect(request.tools.contains(.shell))
        #expect(!request.tools.contains(.mcp(server: "logs", tool: "search")))
        #expect(request.tools.contains(.mcp(server: AutomationInboxTools.serverName, tool: "connection_call")))
        #expect(
            request.tools.contains(.mcp(server: AutomationInboxTools.serverName, tool: AutomationInboxTools.report))
        )
        #expect(
            request.tools.contains(.mcp(server: AutomationInboxTools.serverName, tool: AutomationInboxTools.startTask))
        )
        #expect(!request.filesFolder.path(percentEncoded: false).hasPrefix(request.folder.path(percentEncoded: false)))

        #expect(request.mcpServers.map(\.name) == [AutomationInboxTools.serverName])
        for server in request.mcpServers {
            guard case .stdio(let stdio) = server.transport else {
                Issue.record("\(server) isn't stdio")
                continue
            }
            #expect(stdio.command == "/Applications/Drakkar.app/Contents/MacOS/Drakkar")
            #expect(
                stdio.env[DrakkarEnvironment.supportFolder]
                    == fixture.support.url.path(percentEncoded: false).dropLastSlash
            )
        }
        guard case .stdio(let own) = request.mcpServers[0].transport else { return }
        #expect(own.args == ["mcp:run", "--run", record.id.uuidString.lowercased()])
    }

    @Test("A connection that can't be used fails the run with its reason")
    func connectionRefused() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.tools = ["nothing.search"] }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.isEmpty)
        #expect(try fixture.records(of: entry).first?.reason?.contains("no connection nothing") == true)
    }

    @Test("data/last-run.txt holds the previous run, and the record's output what the run printed")
    func lastRunAndOutput() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let data = fixture.folder(of: entry).appending(path: "data/last-run.txt", directoryHint: .notDirectory)
        #expect(try Data(contentsOf: data).isEmpty)
        let first = try #require(try fixture.records(of: entry).first)
        let output = try String(contentsOf: fixture.runs.outputFile(of: first), encoding: .utf8)
        #expect(output.contains("output of the agent"))

        fixture.clock.move(by: 3600)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try String(contentsOf: data, encoding: .utf8) == first.startedAt.formatted(.iso8601))
    }

    @Test("A run shown as running can be followed before it prints anything, and what it prints later comes")
    func outputFollowedBeforeItsFirstWords() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let speak = AsyncStream<Void>.makeStream()
        fixture.agent.plan { _, events in
            for await _ in speak.stream {}
            events.yield(.output(Data("first words\n".utf8)))
            try await Task.sleep(for: .seconds(3600))
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        let run = try #require(try fixture.records(of: entry).first)
        #expect(run.status == .running)

        let output = fixture.runs.outputFile(of: run)
        var chunks = SystemFileWatcher(folders: FakeFileWatcher()).appends(to: output, from: 0).makeAsyncIterator()
        #expect(fixture.runs.output(of: run).isEmpty)
        speak.continuation.finish()
        #expect(try await chunks.next() == .appended(Data("first words\n".utf8), offset: 0))

        // Older than the record: the app learns of a run from its record, so it never finds the file missing.
        let record = fixture.runs.folder(of: run).appending(path: AutomationRun.fileName)
        #expect(try Self.creationDate(of: output) <= Self.creationDate(of: record))

        try fixture.requests.submit(.stop(runID: run.id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
    }

    private static func creationDate(of file: URL) throws -> Date {
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        return try #require(attributes[.creationDate] as? Date)
    }

    // MARK: - Through the real adapter

    private static let fakeClaude = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Scripts/fake-claude.sh")
        .path(percentEncoded: false)

    /// Claude without a terminal as the background program runs it, which finds `claude` as the app does.
    private func realAgent() -> ClaudeHeadlessRunner {
        let locator = LoginShellAgentLocator.claude(runner: FakeProcessRunner())
        // The fake `claude` is a script, slower to start under a loaded parallel run than the real one.
        return ClaudeHeadlessRunner(runner: SystemProcessRunner(), versionTimeout: .seconds(600)) {
            await locator.locate(configuredPath: $0)
        }
    }

    @Test("Through the adapter a run's tools go under Drakkar's server name, its files stay outside the folder and go")
    func throughAdapter() async throws {
        let fixture = try AutomationRunnerFixture()
        let record = try fixture.temp.folder("record")
        fixture.setEnvironment(["PATH": "/usr/bin:/bin", "FAKE_CLAUDE_RECORD": record.path(percentEncoded: false)])
        fixture.changeSettings { $0.agentPaths[.claude] = Self.fakeClaude }
        let entry = try await fixture.make(prompt: "-starts with a dash") {
            $0.tools = [AutomationInboxTools.startTaskName]
            $0.showInInbox = .always
        }
        let runner = fixture.runner(agent: realAgent())
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let run = try #require(try fixture.records(of: entry).first)
        #expect(run.status == .done)
        #expect(run.sessionID != nil)
        let arguments = try String(contentsOf: record.appending(path: "args"), encoding: .utf8)
        #expect(arguments.contains("mcp__drakkar__inbox_report"))
        #expect(arguments.contains("mcp__drakkar__inbox_ask"))
        #expect(arguments.contains("mcp__drakkar__start_task"))
        #expect(try String(contentsOf: record.appending(path: "stdin"), encoding: .utf8) == "-starts with a dash")
        let config = try String(contentsOf: record.appending(path: "mcp-config"), encoding: .utf8)
        #expect(config.contains(DrakkarEnvironment.supportFolder))
        #expect(config.contains(run.id.uuidString.lowercased()))
        #expect(try String(contentsOf: record.appending(path: "mcp-config-mode"), encoding: .utf8).hasPrefix("600"))

        let files = AutomationPlaces(folder: fixture.support.url).runFiles
        let left = try? FileManager.default.contentsOfDirectory(atPath: files.path(percentEncoded: false))
        #expect(left?.isEmpty != false)
        // The folder stays what was allowed, so the next run needs no Allow.
        let current = try #require(await fixture.catalog.list().first { $0.slug == entry.slug })
        #expect(current.status == .runnable)
    }

    @Test("Stop ends the agent's program")
    func stopThroughAdapter() async throws {
        let fixture = try AutomationRunnerFixture()
        fixture.setEnvironment(["PATH": "/usr/bin:/bin", "FAKE_CLAUDE_HANG": "1"])
        fixture.changeSettings { $0.agentPaths[.claude] = Self.fakeClaude }
        let entry = try await fixture.make(ticked: false)
        let runner = fixture.runner(agent: realAgent())
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        let run = try #require(try fixture.records(of: entry).first)
        #expect(
            await eventually {
                let output = try? String(contentsOf: fixture.runs.outputFile(of: run), encoding: .utf8)
                return output?.isEmpty == false
            }
        )
        try fixture.requests.submit(.stop(runID: run.id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.status == .stopped)
    }

    // MARK: - Run first

    @Test("Run first without output: the agent doesn't start and no item with the default rule")
    func runFirstEmpty() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.runFirst = nil }
        try await fixture.addScript("#!/bin/sh\nprintf '  \\n'\n", as: "first.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(fixture.agent.requests.isEmpty)
        #expect(try fixture.records(of: entry).first?.status == .nothingToDo)
        #expect(try fixture.items(of: entry).isEmpty)
    }

    @Test("Run first's output goes to the agent; a script gets LAST_RUN and DRAKKAR_DATA, not a secret of the shell")
    func runFirstOutput() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        fixture.setEnvironment(["PATH": "/usr/bin:/bin", "MY_API_TOKEN": "shhh", "DRAKKAR_HOOK_URL": "x"])
        try await fixture.addScript(
            """
            #!/bin/sh
            echo "fresh errors"
            pwd -P > "$DRAKKAR_DATA/cwd"
            env > "$DRAKKAR_DATA/env"

            """,
            as: "first.sh",
            to: entry
        )
        try await fixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let request = try #require(fixture.agent.requests.first)
        #expect(request.prompt.hasPrefix("Look at the logs."))
        #expect(request.prompt.contains("fresh errors"))

        let data = fixture.folder(of: entry).appending(path: "data", directoryHint: .isDirectory)
        let env = try String(contentsOf: data.appending(path: "env"), encoding: .utf8)
        #expect(env.contains("LAST_RUN="))
        #expect(env.contains("DRAKKAR_DATA="))
        #expect(env.contains("PYTHONDONTWRITEBYTECODE=1"))
        #expect(!env.contains("MY_API_TOKEN"))
        #expect(!env.contains("DRAKKAR_HOOK_URL"))
        let cwd = try String(contentsOf: data.appending(path: "cwd"), encoding: .utf8)
        #expect(
            cwd.trimmingCharacters(in: .newlines) == fixture.folder(of: entry).path(percentEncoded: false).dropLastSlash
        )
    }

    @Test("Run first failing goes to the Inbox with the end of its output, and the agent doesn't start")
    func runFirstFails() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.addScript("#!/bin/sh\necho 'no such table' >&2\nexit 3\n", as: "first.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(fixture.agent.requests.isEmpty)
        guard case .failure(let reason, let output, _)? = try fixture.items(of: entry).first?.kind else {
            Issue.record("No failure item")
            return
        }
        #expect(reason.contains("status 3"))
        #expect(output?.contains("no such table") == true)
    }

    // MARK: - The hash during a run

    @Test("A file changed during the run: Run after doesn't go, and the record says why")
    func changedDuringRun() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.addScript("#!/bin/sh\ntouch \"$DRAKKAR_DATA/after-ran\"\n", as: "after.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runAfter = "after.sh" }
        let folder = fixture.folder(of: entry)
        fixture.agent.plan { _, events in
            try Data("Changed.".utf8).write(to: folder.appending(path: "PROMPT.md"))
            events.yield(.finished(AgentHeadlessResult(isError: false, lastText: "Done", exitStatus: 0)))
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        #expect(fixture.agent.requests.count == 1)
        #expect(
            !FileManager.default.fileExists(
                atPath: folder.appending(path: "data/after-ran").path(percentEncoded: false)
            )
        )
        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .waitsForAllow)
        #expect(record.reason?.contains("Run after") == true)
    }

    @Test("A file changed by Run first: the agent doesn't start")
    func changedBeforeAgent() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.addScript("#!/bin/sh\necho x\ntouch new-file\n", as: "first.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(fixture.agent.requests.isEmpty)
        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .waitsForAllow)
        #expect(record.reason?.contains("The agent") == true)
    }

    @Test("A script told not to leave bytecode leaves nothing that calls for Allow")
    func pycache() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        // What Python does: writes `__pycache__` next to what it imports unless this variable is set.
        try await fixture.addScript(
            """
            #!/bin/sh
            echo x
            if [ -z "$PYTHONDONTWRITEBYTECODE" ]; then mkdir __pycache__; touch __pycache__/helper.pyc; fi

            """,
            as: "first.sh",
            to: entry
        )
        try await fixture.addScript("#!/bin/sh\ntouch \"$DRAKKAR_DATA/after-ran\"\n", as: "after.sh", to: entry)
        try await fixture.editSettings(entry) {
            $0.runFirst = "first.sh"
            $0.runAfter = "after.sh"
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.status == .done)
        #expect(fixture.agent.requests.count == 1)
        let folder = fixture.folder(of: entry)
        #expect(
            !FileManager.default.fileExists(atPath: folder.appending(path: "__pycache__").path(percentEncoded: false))
        )
        #expect(
            FileManager.default.fileExists(atPath: folder.appending(path: "data/after-ran").path(percentEncoded: false))
        )
        let current = try #require(await fixture.catalog.list().first { $0.slug == entry.slug })
        #expect(current.status == .runnable)
    }

    @Test("A folder renamed during the run refuses the next step with the reason")
    func renamedDuringRun() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.addScript("#!/bin/sh\ntrue\n", as: "after.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runAfter = "after.sh" }
        let folder = fixture.folder(of: entry)
        let renamed = folder.deletingLastPathComponent().appending(path: "other", directoryHint: .isDirectory)
        fixture.agent.plan { _, events in
            try FileManager.default.moveItem(at: folder, to: renamed)
            events.yield(.finished(AgentHeadlessResult(isError: false, exitStatus: 0)))
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .failed)
        #expect(record.reason?.contains("renamed or removed") == true)
    }

    // MARK: - Run after

    @Test("Run after gets the result as a file, and of secrets only those of Secret from; its output hides them")
    func runAfter() async throws {
        let fixture = try AutomationRunnerFixture()
        try await fixture.keychain.store("the-deploy-value", for: "DEPLOY_KEY/DEPLOY_KEY")
        try await fixture.keychain.store("the-other-value", for: "OTHER/OTHER")
        _ = try await fixture.connections.saveFromForm(try Connection.secret(name: "DEPLOY_KEY"), replacing: nil)
        _ = try await fixture.connections.saveFromForm(try Connection.secret(name: "OTHER"), replacing: nil)
        let entry = try await fixture.make()
        try await fixture.addScript(
            """
            #!/bin/sh
            cat "$DRAKKAR_RESULT" > "$DRAKKAR_DATA/result-copy"
            env > "$DRAKKAR_DATA/env"
            echo "value is $DEPLOY_KEY"

            """,
            as: "after.sh",
            to: entry
        )
        try await fixture.editSettings(entry) {
            $0.runAfter = "after.sh"
            $0.tools.append("secret(DEPLOY_KEY)")
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .done)
        let data = fixture.folder(of: entry).appending(path: "data", directoryHint: .isDirectory)
        #expect(try String(contentsOf: data.appending(path: "result-copy"), encoding: .utf8) == "All done")
        let env = try String(contentsOf: data.appending(path: "env"), encoding: .utf8)
        #expect(env.contains("DEPLOY_KEY=the-deploy-value"))
        #expect(!env.contains("the-other-value"))
        let output = try String(contentsOf: fixture.runs.outputFile(of: record), encoding: .utf8)
        #expect(!output.contains("the-deploy-value"))
        #expect(output.contains("value is ••••"))
        #expect(!fixture.keychain.reads.contains("OTHER/OTHER"))
    }

    @Test("Run first gets the secret as env, and a value it printed reaches neither the prompt nor the output")
    func runFirstSecret() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.keychain.store("the-deploy-value", for: "DEPLOY_KEY/DEPLOY_KEY")
        _ = try await fixture.connections.saveFromForm(try Connection.secret(name: "DEPLOY_KEY"), replacing: nil)
        try await fixture.addScript(
            """
            #!/bin/sh
            env > "$DRAKKAR_DATA/env"
            echo "value is $DEPLOY_KEY"
            echo "and to stderr $DEPLOY_KEY" >&2

            """,
            as: "first.sh",
            to: entry
        )
        try await fixture.editSettings(entry) {
            $0.runFirst = "first.sh"
            $0.tools.append("secret(DEPLOY_KEY)")
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let prompt = try #require(fixture.agent.requests.first?.prompt)
        #expect(prompt.contains("value is ••••"))
        #expect(!prompt.contains("the-deploy-value"))
        let data = fixture.folder(of: entry).appending(path: "data", directoryHint: .isDirectory)
        #expect(try String(contentsOf: data.appending(path: "env"), encoding: .utf8).contains("DEPLOY_KEY=the-deploy"))
        let record = try #require(try fixture.records(of: entry).first)
        let output = try String(contentsOf: fixture.runs.outputFile(of: record), encoding: .utf8)
        #expect(!output.contains("the-deploy-value"))
    }

    @Test("A plain secret in a folder reaches a script under its own name")
    func folderSecretEnv() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.keychain.store("the-folder-value", for: "drakkar-site.API_KEY/API_KEY")
        _ = try await fixture.connections.saveFromForm(
            try Connection.secret(name: "drakkar-site.API_KEY"),
            replacing: nil
        )
        try await fixture.addScript("#!/bin/sh\nenv > \"$DRAKKAR_DATA/env\"\necho data\n", as: "first.sh", to: entry)
        try await fixture.editSettings(entry) {
            $0.runFirst = "first.sh"
            $0.tools.append("secret(drakkar-site.API_KEY)")
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()

        let data = fixture.folder(of: entry).appending(path: "data", directoryHint: .isDirectory)
        let env = try String(contentsOf: data.appending(path: "env"), encoding: .utf8)
        #expect(env.contains("\nAPI_KEY=the-folder-value"))
        #expect(!env.contains("DRAKKAR_SITE_API_KEY="))
    }

    @Test("A run of another project takes nothing of a folder bound to one: no script, no agent, the reason why")
    func boundFolderRefused() async throws {
        let fixture = try AutomationRunnerFixture()
        let primrose = try fixture.temp.folder("primrose").path(percentEncoded: false)
        let drakkar = try fixture.temp.folder("drakkar").path(percentEncoded: false)
        let entry = try await fixture.make { $0.projectPath = drakkar }
        _ = try await fixture.connections.saveFromForm(try Connection.secret(name: "API_KEY"), replacing: nil)
        try await fixture.connections.addFolder("primrose", moving: "API_KEY")
        try await fixture.connections.bind(folder: "primrose", to: ConnectionBinding(projects: [primrose]))
        try await fixture.addScript("#!/bin/sh\ntouch \"$DRAKKAR_DATA/ran\"\necho data\n", as: "first.sh", to: entry)
        try await fixture.editSettings(entry) {
            $0.runFirst = "first.sh"
            $0.tools.append("secret(primrose.API_KEY)")
        }
        let runner = fixture.runner()

        // On its schedule it stands, as Settings says why.
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).isEmpty)

        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .failed)
        #expect(record.reason == "primrose.API_KEY isn't bound to this automation's project", "\(record.reason ?? "")")
        #expect(fixture.agent.requests.isEmpty)
        let data = fixture.folder(of: entry).appending(path: "data/ran", directoryHint: .notDirectory)
        #expect(!FileManager.default.fileExists(atPath: data.path(percentEncoded: false)))
    }

    @Test("Run first with no secret_from sees no secret; one with no value fails and the agent doesn't start")
    func runFirstNoSecret() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.keychain.store("the-deploy-value", for: "DEPLOY_KEY/DEPLOY_KEY")
        _ = try await fixture.connections.saveFromForm(try Connection.secret(name: "DEPLOY_KEY"), replacing: nil)
        try await fixture.addScript(
            "#!/bin/sh\nenv > \"$DRAKKAR_DATA/env\"\necho data\n",
            as: "first.sh",
            to: entry
        )
        try await fixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let data = fixture.folder(of: entry).appending(path: "data", directoryHint: .isDirectory)
        #expect(!(try String(contentsOf: data.appending(path: "env"), encoding: .utf8)).contains("the-deploy-value"))

        let requests = fixture.agent.requests.count
        try await fixture.editSettings(entry) { $0.tools.append("secret(NOT_THERE)") }
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.count == requests)
        let record = try #require(try fixture.records(of: entry).first { $0.status != .done })
        #expect(record.status == .failed)
    }

    @Test("A question held open keeps Run after back; the answer's run does it")
    func runAfterAfterAnswer() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make()
        try await fixture.addScript("#!/bin/sh\ntouch \"$DRAKKAR_DATA/after-ran\"\n", as: "after.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runAfter = "after.sh" }
        let id = try fixture.id(of: entry)
        let session = UUID().uuidString
        let inbox = fixture.inbox
        let runs = fixture.runs
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: session))
            let run = try #require(runs.running().first { $0.automationID == id })
            try inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: id,
                    automationName: "Morning logs",
                    runID: run.id,
                    createdAt: Date(),
                    title: "Restart it?",
                    kind: .question(options: [InboxOption(label: "Yes", outcome: "I restart it")], answer: nil)
                )
            )
            try runs.markReported(run)
            events.yield(.finished(AgentHeadlessResult(sessionID: session, isError: false, exitStatus: 0)))
        }
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let marker = fixture.folder(of: entry).appending(path: "data/after-ran").path(percentEncoded: false)
        #expect(!FileManager.default.fileExists(atPath: marker))
        let item = try #require(try fixture.items(of: entry).first)
        #expect(item.sessionID == session)
        #expect(try fixture.records(of: entry).first?.summary == "question in Inbox")
        #expect(fixture.banners.banners.map(\.category) == [.needsYou])

        try fixture.requests.submit(.answer(itemID: item.id, label: "Yes"), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.agent.requests.last?.resumeSessionID == session)
        #expect(fixture.agent.requests.last?.prompt.contains("I restart it") == true)
        #expect(FileManager.default.fileExists(atPath: marker))
        guard case .question(_, let answer)? = fixture.inbox.item(item.id)?.kind else {
            Issue.record("No question")
            return
        }
        #expect(answer == "Yes")
    }

    // MARK: - Answers

    @Test("An answer to a question whose automation changed starts no agent, and the row says why")
    func answerWhenChanged() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let item = InboxItem(
            id: UUID(),
            automationID: id,
            automationName: "Morning logs",
            sessionID: UUID().uuidString,
            createdAt: fixture.clock.now,
            title: "Restart it?",
            kind: .question(options: [InboxOption(label: "Yes", outcome: "I restart it")], answer: nil)
        )
        try fixture.inbox.write(item)
        try fixture.changeOutside(entry)
        try fixture.requests.submit(.answer(itemID: item.id, label: "Yes"), now: fixture.clock.now)
        let runner = fixture.runner()
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
        let record = try #require(try fixture.records(of: entry).first)
        #expect(record.status == .waitsForAllow)
        #expect(record.reason?.contains("answer") == true)
        guard case .question(_, nil)? = fixture.inbox.item(item.id)?.kind else {
            Issue.record("The question lost its waiting state")
            return
        }
    }

    @Test(
        "An answer goes on with the agent that asked, not the one the automation has now; the run's own model stays out"
    )
    func answerToEarlierAgent() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false) {
            $0.model = "sonnet"
            $0.tools = [AutomationToolName.networkName]
        }
        let session = UUID().uuidString
        let item = InboxItem(
            id: UUID(),
            automationID: try fixture.id(of: entry),
            automationName: "Morning logs",
            agent: .shell,
            sessionID: session,
            createdAt: fixture.clock.now,
            title: "Restart it?",
            kind: .question(options: [InboxOption(label: "Yes", outcome: "I restart it")], answer: nil)
        )
        try fixture.inbox.write(item)
        try fixture.requests.submit(.answer(itemID: item.id, label: "Yes"), now: fixture.clock.now)
        let runner = fixture.runner()
        await runner.tick()
        #expect(await eventually { fixture.otherAgent.requests.count == 1 })
        #expect(fixture.agent.requests.isEmpty)
        let request = try #require(fixture.otherAgent.requests.first)
        #expect(request.resumeSessionID == session && request.model == nil && request.reachesNetwork)
        #expect(try fixture.records(of: entry).first?.agent == .shell)
    }

    // MARK: - Untrusted requests

    @Test("Requests are checked: what is no request goes, what names nothing starts nothing")
    func untrustedRequests() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let folder = fixture.requests.url
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let garbage = folder.appending(path: "garbage.json")
        try Data("{not json".utf8).write(to: garbage)
        let link = folder.appending(path: "\(UUID().uuidString.lowercased()).json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: garbage)
        let huge = folder.appending(path: "huge.json")
        try Data(count: 1 << 20).write(to: huge)
        // A valid body under the wrong name.
        let named = AutomationRequest(
            createdAt: fixture.clock.now,
            action: .runNow(automationID: try fixture.id(of: entry))
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(named).write(to: folder.appending(path: "other-name.json"))

        try fixture.requests.submit(.runNow(automationID: UUID()), now: fixture.clock.now)
        try fixture.requests.submit(.stop(runID: UUID()), now: fixture.clock.now)
        try fixture.requests.submit(.answer(itemID: UUID(), label: "Yes"), now: fixture.clock.now)
        let old = fixture.clock.now.addingTimeInterval(-7200)
        try fixture.requests.submit(.runNow(automationID: try fixture.id(of: entry)), now: old)

        let runner = fixture.runner()
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
        #expect(fixture.requests.pending().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).isEmpty)
    }

    @Test("An answer no option offers is refused")
    func answerNotOffered() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let item = InboxItem(
            id: UUID(),
            automationID: try fixture.id(of: entry),
            automationName: "Morning logs",
            sessionID: UUID().uuidString,
            createdAt: fixture.clock.now,
            title: "Restart it?",
            kind: .question(options: [InboxOption(label: "Yes", outcome: "I restart it")], answer: nil)
        )
        try fixture.inbox.write(item)
        try fixture.requests.submit(.answer(itemID: item.id, label: "rm -rf"), now: fixture.clock.now)
        let runner = fixture.runner()
        await runner.tick()
        #expect(await runner.activeRunIDs.isEmpty)
    }

    @Test("What the app takes stays for the app")
    func appRequestsStay() async throws {
        let fixture = try AutomationRunnerFixture()
        let task = AutomationTaskRequest(runID: UUID(), title: "Fix", prompt: "Fix it")
        try fixture.requests.submit(.startTask(task), now: fixture.clock.now)
        try fixture.requests.submit(.showItem(UUID()), now: fixture.clock.now)
        #expect(await fixture.runner().serve() == 0)
        #expect(fixture.requests.pending().count == 2)
    }

    // MARK: - Show in Inbox

    @Test("Never: a failed run has its item, a good one none; the verdict counts, not the exit")
    func neverRule() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make { $0.showInInbox = .never }
        fixture.agent.plan(
            { _, events in
                let failed = AgentHeadlessResult(
                    isError: true,
                    failureReason: "Credit balance too low",
                    exitStatus: 0
                )
                events.yield(.finished(failed))
            },
            FakeHeadlessAgent.finishing()
        )
        let runner = fixture.runner()
        await fixture.tickUntilFiring(runner)
        await runner.waitForRuns()
        let items = try fixture.items(of: entry)
        #expect(items.count == 1)
        guard case .failure(let reason, _, _)? = items.first?.kind else {
            Issue.record("No failure item")
            return
        }
        #expect(reason == "Credit balance too low")

        fixture.clock.move(by: 3600)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.items(of: entry).count == 1)
    }

    @Test("Always: text alone becomes a digest with the run's numbers; the default rule leaves text in Runs")
    func alwaysAndDefaultRules() async throws {
        let fixture = try AutomationRunnerFixture()
        let always = try await fixture.make("Always", ticked: false) { $0.showInInbox = .always }
        let usual = try await fixture.make("Usual", ticked: false)
        let session = UUID().uuidString
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: session))
            events.yield(
                .finished(
                    AgentHeadlessResult(
                        sessionID: session,
                        isError: false,
                        permissionDenials: ["logs.search"],
                        tokens: AutomationTokens(input: 10, output: 5),
                        lastText: "Nothing new",
                        exitStatus: 0
                    )
                )
            )
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: always)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        let item = try #require(try fixture.items(of: always).first)
        #expect(item.kind == .digest)
        #expect(item.body == "Nothing new")
        #expect(item.deniedTools == ["logs.search"])
        #expect(item.tokens?.total == 15)
        #expect(item.sessionID == session)

        try fixture.requests.submit(.runNow(automationID: fixture.id(of: usual)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.items(of: usual).isEmpty)
        #expect(try fixture.records(of: usual).first?.summary == "text only")
    }

    // MARK: - Banners

    @Test("A banner tells of an item with Drakkar closed; with it open the app tells")
    func banners() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false) { $0.showInInbox = .always }
        let runner = fixture.runner()
        fixture.isAppRunning = true
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.banners.banners.isEmpty)

        fixture.isAppRunning = false
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        let banner = try #require(fixture.banners.banners.first)
        #expect(banner.title == "Morning logs")
        #expect(fixture.banners.banners.count == 1)
        #expect(try fixture.items(of: entry).contains { $0.id == banner.notice })
    }

    @Test("A banner plays the sound Settings › Notifications chose for its kind")
    func bannerSound() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false) { $0.showInInbox = .always }
        fixture.changeSettings { $0.notifications[.finished].sound = .system("Glass") }
        let runner = fixture.runner()
        fixture.isAppRunning = false
        try fixture.requests.submit(.runNow(automationID: fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.banners.banners.first?.sound == .system("Glass"))
    }

    // MARK: - Storage

    @Test("An automation keeps 100 runs; the agent forgets a session nothing names any more")
    func keepsRuns() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let start = fixture.clock.now.addingTimeInterval(-86400)
        let oldest = UUID().uuidString
        let named = UUID().uuidString
        for index in 0..<101 {
            var run = AutomationRun(
                id: UUID(),
                automationID: id,
                status: .done,
                startedAt: start.addingTimeInterval(TimeInterval(index))
            )
            run.finishedAt = run.startedAt
            run.sessionID = index == 0 ? oldest : index == 1 ? named : nil
            try fixture.runs.write(run)
        }
        // The second oldest goes too, but an item in the Inbox still continues its session.
        try fixture.inbox.write(
            InboxItem(
                id: UUID(),
                automationID: id,
                automationName: "Morning logs",
                sessionID: named,
                createdAt: start,
                title: "Keep",
                kind: .digest
            )
        )
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).count == AutomationRunStore.keptRuns)
        #expect(fixture.agent.removedSessions == [oldest])
    }

    @Test("A run's record names its agent")
    func recordNamesAgent() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: try fixture.id(of: entry)), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).map(\.agent) == [.claude])
    }

    @Test("A session is forgotten by the agent its run's record names, not by the one the automation has now")
    func sessionForgottenByItsAgent() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let start = fixture.clock.now.addingTimeInterval(-86400)
        for index in 0..<101 {
            try fixture.runs.write(
                AutomationRun(
                    id: UUID(),
                    automationID: id,
                    agent: index == 0 ? .shell : .claude,
                    status: .done,
                    startedAt: start.addingTimeInterval(TimeInterval(index)),
                    sessionID: "session-\(index)"
                )
            )
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.otherAgent.removedSessions == ["session-0"])
        #expect(fixture.agent.removedSessions == ["session-1"])
    }

    @Test("Archive keeps 100 items per automation")
    func keepsArchive() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        for index in 0..<102 {
            try fixture.inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: id,
                    automationName: "Morning logs",
                    createdAt: fixture.clock.now,
                    title: "Old \(index)",
                    kind: .digest,
                    archivedAt: fixture.clock.now.addingTimeInterval(TimeInterval(index))
                )
            )
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        let archived = try fixture.items(of: entry).filter { $0.archivedAt != nil }
        #expect(archived.count == InboxFolder.keptArchived)
        #expect(!archived.contains { $0.title == "Old 0" })
    }

    @Test("Beyond the limit failures go first: a failure a good run archived does not push out older results")
    func archiveDropsFailuresFirst() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let start = fixture.clock.now.addingTimeInterval(-86400)
        var reportSessions: Set<String> = []
        for index in 0..<InboxFolder.keptArchived {
            let session = UUID().uuidString
            reportSessions.insert(session)
            try fixture.inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: id,
                    automationName: "Morning logs",
                    sessionID: session,
                    createdAt: start,
                    title: "Report \(index)",
                    kind: .report(plan: [], startedTasks: []),
                    archivedAt: start.addingTimeInterval(TimeInterval(index))
                )
            )
        }
        let failureSession = UUID().uuidString
        let failure = try fixture.failure(of: id, createdAt: fixture.clock.now.addingTimeInterval(-60)) {
            $0.sessionID = failureSession
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(fixture.inbox.item(failure.id) == nil)
        let archived = try fixture.items(of: entry).filter { $0.archivedAt != nil }
        #expect(archived.count == InboxFolder.keptArchived)
        #expect(Set(archived.compactMap(\.sessionID)) == reportSessions)
        #expect(fixture.agent.removedSessions == [failureSession])
    }

    @Test("Beyond the limit a task that did not start goes by its age, like a result, not ahead of them")
    func archiveKeepsTaskFailures() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let start = fixture.clock.now.addingTimeInterval(-86400)
        for index in 0..<InboxFolder.keptArchived {
            try fixture.inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: id,
                    automationName: "Morning logs",
                    createdAt: start,
                    title: "Report \(index)",
                    kind: .report(plan: [], startedTasks: []),
                    archivedAt: start.addingTimeInterval(TimeInterval(index))
                )
            )
        }
        let task = try fixture.failure(of: id, createdAt: start) {
            $0.title = "Can't start One"
            $0.taskRequest = InboxTaskRequest(title: "One", prompt: "Do", runID: UUID())
            $0.archivedAt = start.addingTimeInterval(3600)
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        let archived = try fixture.items(of: entry).filter { $0.archivedAt != nil }
        #expect(archived.count == InboxFolder.keptArchived)
        #expect(archived.contains { $0.id == task.id })
        #expect(!archived.contains { $0.title == "Report 0" })
    }

    // MARK: - Stale failures

    @Test("A good run archives its earlier failures quietly; not a task that did not start, another's, or a newer one")
    func goodRunArchivesFailures() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let other = try await fixture.make("Other", ticked: false)
        let id = try fixture.id(of: entry)
        let before = fixture.clock.now.addingTimeInterval(-60)
        let failed = try fixture.failure(of: id, createdAt: before)
        let seen = try fixture.failure(of: id, createdAt: before) { $0.isSeen = true }
        let task = try fixture.failure(of: id, createdAt: before) {
            $0.title = "Can't start One"
            $0.taskRequest = InboxTaskRequest(title: "One", prompt: "Do", runID: UUID())
        }
        let foreign = try fixture.failure(of: fixture.id(of: other), createdAt: before)
        let newer = try fixture.failure(of: id, createdAt: fixture.clock.now.addingTimeInterval(60))
        let report = try fixture.failure(of: id, createdAt: before) {
            $0.title = "Report"
            $0.kind = .report(plan: [], startedTasks: [])
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.status == .done)
        #expect(fixture.inbox.item(failed.id)?.archivedAt == fixture.clock.now)
        #expect(fixture.inbox.item(seen.id)?.archivedAt != nil)
        #expect(fixture.inbox.item(task.id)?.archivedAt == nil)
        #expect(fixture.inbox.item(foreign.id)?.archivedAt == nil)
        #expect(fixture.inbox.item(newer.id)?.archivedAt == nil)
        #expect(fixture.inbox.item(report.id)?.archivedAt == nil)
        #expect(fixture.banners.banners.isEmpty)
    }

    @Test("A run whose Run first found nothing archives earlier failures too")
    func nothingToDoArchivesFailures() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false) { $0.runFirst = nil }
        try await fixture.addScript("#!/bin/sh\nprintf '  \\n'\n", as: "first.sh", to: entry)
        try await fixture.editSettings(entry) { $0.runFirst = "first.sh" }
        let id = try fixture.id(of: entry)
        let failed = try fixture.failure(of: id, createdAt: fixture.clock.now.addingTimeInterval(-60))
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.status == .nothingToDo)
        #expect(fixture.inbox.item(failed.id)?.archivedAt != nil)
    }

    @Test("A failed run archives nothing")
    func failedRunArchivesNothing() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let failed = try fixture.failure(of: id, createdAt: fixture.clock.now.addingTimeInterval(-60))
        fixture.agent.plan { _, events in
            events.yield(.finished(AgentHeadlessResult(isError: true, failureReason: "Overloaded", exitStatus: 0)))
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        await runner.waitForRuns()
        #expect(try fixture.records(of: entry).first?.status == .failed)
        let items = try fixture.items(of: entry)
        #expect(items.count == 2)
        #expect(items.allSatisfy { $0.archivedAt == nil })
        #expect(fixture.inbox.item(failed.id)?.archivedAt == nil)
    }

    @Test("A copy sweeps failures older than the last good run once: one restored afterwards stays")
    func sweepsOnce() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let quiet = try await fixture.make("Quiet", ticked: false)
        let id = try fixture.id(of: entry)
        let good = fixture.clock.now.addingTimeInterval(-3600)
        try fixture.record(of: id, status: .done, startedAt: good)
        try fixture.record(of: id, status: .failed, startedAt: good.addingTimeInterval(1800))
        let stale = try fixture.failure(of: id, createdAt: good.addingTimeInterval(-60))
        let later = try fixture.failure(of: id, createdAt: good.addingTimeInterval(1800))
        // No good run at all: nothing has answered its failure.
        let unanswered = try fixture.failure(of: fixture.id(of: quiet), createdAt: good.addingTimeInterval(-60))
        let marker = AutomationPlaces(folder: fixture.support.url).staleFailuresSwept

        #expect(await fixture.runner().serve() == 0)
        #expect(fixture.inbox.item(stale.id)?.archivedAt != nil)
        #expect(fixture.inbox.item(later.id)?.archivedAt == nil)
        #expect(fixture.inbox.item(unanswered.id)?.archivedAt == nil)
        #expect(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))

        try await fixture.inbox.update(stale.id) { $0.archivedAt = nil }
        #expect(await fixture.runner().serve() == 0)
        #expect(fixture.inbox.item(stale.id)?.archivedAt == nil)
    }

    @Test("A sweep that could not write an item leaves no mark, and the next copy sweeps again")
    func sweepRetriesAfterWriteFailure() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let good = fixture.clock.now.addingTimeInterval(-3600)
        try fixture.record(of: id, status: .nothingToDo, startedAt: good)
        let stale = try fixture.failure(of: id, createdAt: good.addingTimeInterval(-60))
        let marker = AutomationPlaces(folder: fixture.support.url).staleFailuresSwept
        let inbox = fixture.inbox.url.path(percentEncoded: false)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: inbox)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inbox) }
        #expect(await fixture.runner().serve() == 0)
        #expect(fixture.inbox.item(stale.id)?.archivedAt == nil)
        #expect(!FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: inbox)
        #expect(await fixture.runner().serve() == 0)
        #expect(fixture.inbox.item(stale.id)?.archivedAt != nil)
        #expect(FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)))
    }
}

/// Returns `value` after `change`.
func with<Value>(_ value: Value, _ change: (inout Value) -> Void) -> Value {
    var value = value
    change(&value)
    return value
}

extension String {
    /// The path without the `/` a folder's URL ends in.
    var dropLastSlash: String {
        hasSuffix("/") ? String(dropLast()) : self
    }
}

extension AutomationRunnerFixture {
    /// Writes a run failure of an automation to the Inbox, changed by `change`.
    @discardableResult
    func failure(
        of automation: UUID,
        createdAt: Date,
        change: (inout InboxItem) -> Void = { _ in }
    ) throws -> InboxItem {
        var item = InboxItem(
            id: UUID(),
            automationID: automation,
            automationName: "Morning logs",
            runID: UUID(),
            createdAt: createdAt,
            title: "Run failed",
            kind: .failure(reason: "Overloaded", lastOutput: nil)
        )
        change(&item)
        try inbox.write(item)
        return item
    }

    /// Writes a finished run's record.
    func record(of automation: UUID, status: AutomationRun.Status, startedAt: Date) throws {
        var run = AutomationRun(id: UUID(), automationID: automation, status: status, startedAt: startedAt)
        run.finishedAt = startedAt
        try runs.write(run)
    }

    /// Changes an automation's settings through the form, so what is allowed stays allowed.
    func editSettings(_ entry: AutomationEntry, _ change: (inout Automation) -> Void) async throws {
        let current = try #require(await catalog.list().first { $0.slug == entry.slug })
        var automation = try #require(current.automation)
        change(&automation)
        try await store.edit(entry.slug, shown: current.hash, edits: [.settings(automation)])
    }
}
