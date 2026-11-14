import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

@Suite("An answer while its session is in use")
struct AutomationRunnerAnswerTests {
    private static let label = "Yes"

    private func question(
        of id: UUID,
        run: UUID?,
        session: String? = nil,
        fixture: AutomationRunnerFixture
    ) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: id,
            automationName: "Morning logs",
            runID: run,
            sessionID: session,
            createdAt: fixture.clock.now,
            title: "Restart it?",
            kind: .question(options: [InboxOption(label: Self.label, outcome: "I restart it")], answer: nil)
        )
    }

    private func answers(_ fixture: AutomationRunnerFixture) -> [AutomationRequest] {
        fixture.requests.pending().filter {
            if case .answer = $0.action { return true }
            return false
        }
    }

    private func isOpen(_ item: InboxItem, _ fixture: AutomationRunnerFixture) -> Bool {
        if case .question(_, nil)? = fixture.inbox.item(item.id)?.kind { return true }
        return false
    }

    /// Starts a run that asks a question and goes on until `finish` ends.
    private func startAsking(
        _ fixture: AutomationRunnerFixture,
        _ runner: AutomationRunner,
        session: String,
        finish: AsyncStream<Void>
    ) async throws -> InboxItem {
        let entry = try await fixture.make()
        let id = try fixture.id(of: entry)
        let inbox = fixture.inbox
        let runs = fixture.runs
        let moment = fixture.clock.now
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: session))
            let run = try #require(runs.running().first { $0.automationID == id })
            try inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: id,
                    automationName: "Morning logs",
                    runID: run.id,
                    createdAt: moment,
                    title: "Restart it?",
                    kind: .question(options: [InboxOption(label: Self.label, outcome: "I restart it")], answer: nil)
                )
            )
            for await _ in finish {}
            events.yield(.finished(AgentHeadlessResult(sessionID: session, isError: false, exitStatus: 0)))
        }
        await fixture.tickUntilFiring(runner)
        #expect(await eventually { (try? fixture.items(of: entry).isEmpty) == false })
        return try #require(try fixture.items(of: entry).first)
    }

    @Test("It stays on disk while the run goes, no second agent starts, and it goes once the run ended")
    func waitsForItsRun() async throws {
        let fixture = try AutomationRunnerFixture()
        let runner = fixture.runner()
        let session = UUID().uuidString
        let finish = AsyncStream<Void>.makeStream()
        let item = try await startAsking(fixture, runner, session: session, finish: finish.stream)

        try fixture.requests.submit(.answer(itemID: item.id, label: Self.label), now: fixture.clock.now)
        await runner.tick()
        await runner.tick()

        #expect(fixture.agent.requests.count == 1)
        #expect(await runner.activeRunIDs.count == 1)
        #expect(answers(fixture).count == 1)
        #expect(isOpen(item, fixture))

        finish.continuation.finish()
        #expect(await eventually { await runner.activeRunIDs.isEmpty })
        await runner.tick()
        await runner.waitForRuns()

        #expect(fixture.agent.requests.count == 2)
        #expect(fixture.agent.requests.last?.resumeSessionID == session)
        #expect(fixture.agent.requests.last?.prompt.contains("I restart it") == true)
        #expect(answers(fixture).isEmpty)
        #expect(!isOpen(item, fixture))
    }

    @Test("It outlives its copy: the next one takes it from the disk")
    func nextCopyTakesIt() async throws {
        let fixture = try AutomationRunnerFixture()
        let first = fixture.runner()
        let session = UUID().uuidString
        let finish = AsyncStream<Void>.makeStream()
        let item = try await startAsking(fixture, first, session: session, finish: finish.stream)
        try fixture.requests.submit(.answer(itemID: item.id, label: Self.label), now: fixture.clock.now)
        await first.tick()
        #expect(answers(fixture).count == 1)
        finish.continuation.finish()
        await first.waitForRuns()

        let next = fixture.runner()
        await next.tick()
        await next.waitForRuns()

        #expect(fixture.agent.requests.last?.resumeSessionID == session)
        #expect(answers(fixture).isEmpty)
    }

    @Test("After a crash the record left running does not hold it: the new copy takes it once it recovered")
    func crashedRunHoldsNothing() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let session = UUID().uuidString
        var run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: fixture.clock.now)
        run.sessionID = session
        try fixture.runs.write(run)
        let item = question(of: id, run: run.id, fixture: fixture)
        try fixture.inbox.write(item)
        try fixture.requests.submit(.answer(itemID: item.id, label: Self.label), now: fixture.clock.now)

        let runner = fixture.runner()
        await runner.recover()
        await runner.tick()
        await runner.waitForRuns()

        #expect(fixture.agent.requests.map(\.resumeSessionID) == [session])
        #expect(!isOpen(item, fixture))
    }

    @Test("Another run of the automation does not hold it: the answer goes beside that run")
    func anotherRunHoldsNothing() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let finish = AsyncStream<Void>.makeStream()
        let finishStream = finish.stream
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: "the-later-run"))
            for await _ in finishStream {}
            events.yield(.finished(AgentHeadlessResult(isError: false, exitStatus: 0)))
        }
        let runner = fixture.runner()
        try fixture.requests.submit(.runNow(automationID: id), now: fixture.clock.now)
        await runner.tick()
        #expect(await eventually { fixture.agent.requests.count == 1 })

        let session = UUID().uuidString
        let item = question(of: id, run: UUID(), session: session, fixture: fixture)
        try fixture.inbox.write(item)
        try fixture.requests.submit(.answer(itemID: item.id, label: Self.label), now: fixture.clock.now)
        await runner.tick()

        #expect(await eventually { fixture.agent.requests.count == 2 })
        #expect(fixture.agent.requests.last?.resumeSessionID == session)
        #expect(!isOpen(item, fixture))
        finish.continuation.finish()
        await runner.waitForRuns()
    }

    @Test("Two answers in one session go one after the other: the second waits for the first's run")
    func twoAnswersOfOneSession() async throws {
        let fixture = try AutomationRunnerFixture()
        let entry = try await fixture.make(ticked: false)
        let id = try fixture.id(of: entry)
        let session = UUID().uuidString
        let finish = AsyncStream<Void>.makeStream()
        let finishStream = finish.stream
        fixture.agent.plan { _, events in
            events.yield(.started(sessionID: session))
            for await _ in finishStream {}
            events.yield(.finished(AgentHeadlessResult(sessionID: session, isError: false, exitStatus: 0)))
        }
        let first = question(of: id, run: nil, session: session, fixture: fixture)
        let second = question(of: id, run: nil, session: session, fixture: fixture)
        try fixture.inbox.write(first)
        try fixture.inbox.write(second)
        try fixture.requests.submit(.answer(itemID: first.id, label: Self.label), now: fixture.clock.now)
        try fixture.requests.submit(
            .answer(itemID: second.id, label: Self.label),
            now: fixture.clock.now.addingTimeInterval(1)
        )

        let runner = fixture.runner()
        await runner.tick()
        #expect(await eventually { fixture.agent.requests.count == 1 })
        await runner.tick()
        #expect(fixture.agent.requests.count == 1)
        #expect(!isOpen(first, fixture))
        #expect(isOpen(second, fixture))
        #expect(answers(fixture).count == 1)

        finish.continuation.finish()
        #expect(await eventually { await runner.activeRunIDs.isEmpty })
        await runner.tick()
        await runner.waitForRuns()

        #expect(fixture.agent.requests.map(\.resumeSessionID) == [session, session])
        #expect(!isOpen(second, fixture))
    }
}
