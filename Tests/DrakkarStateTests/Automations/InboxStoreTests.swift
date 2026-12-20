import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// A session of `Continue in terminal` as a test says it is.
@MainActor
final class ScriptedSessions: InboxSessions {
    var states: [UUID: InboxSessionState] = [:]
    var ended: [UUID] = []

    func state(ofItem id: UUID) -> InboxSessionState {
        states[id] ?? .noSession
    }

    func end(ofItem id: UUID) {
        ended.append(id)
    }
}

@Suite("The Inbox", .serialized)
@MainActor
struct InboxStoreTests {
    private func opened(_ fixture: AutomationsFixture) async {
        _ = await fixture.harness.open()
        fixture.inbox.screenOpened()
    }

    private func answerRequests(_ fixture: AutomationsFixture) -> [AutomationRequest] {
        fixture.requests.pending().filter {
            if case .answer = $0.action { return true }
            return false
        }
    }

    // MARK: - Going on

    @Test("A question waits, a file changes: neither the answer nor Continue starts the agent; both lead to Allow")
    func changedAutomationStartsNoAgent() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let question = try fixture.question(of: entry)
        await fixture.inbox.reload()
        #expect(fixture.inbox.resumeBlock(of: question) == nil)

        try fixture.changeFromOutside(entry)

        let answered = await fixture.inbox.answer(question.id, label: "billing")
        guard case .blocked(let block) = answered else {
            Issue.record("The answer went through: \(answered)")
            return
        }
        #expect(block.awaitsAllowOf == id)
        #expect(block.reason.contains("Morning logs changed and waits for Allow"))
        #expect(answerRequests(fixture).isEmpty)
        #expect(fixture.processes.requests.isEmpty)
        #expect(fixture.control.calls.isEmpty)
        #expect(fixture.inbox.pendingAnswers.isEmpty)
        // The question stays open.
        guard case .question(_, nil)? = fixture.inbox.item(question.id)?.kind else {
            Issue.record("The question was closed")
            return
        }

        let continued = await fixture.inbox.continueInTerminal(question.id)
        guard case .blocked(let terminalBlock) = continued else {
            Issue.record("Continue in terminal went through: \(continued)")
            return
        }
        #expect(terminalBlock.awaitsAllowOf == id)
        #expect(fixture.processes.requests.isEmpty)

        // The answer read the disk, so the card knows too, and leads to Allow.
        #expect(fixture.inbox.resumeBlock(of: question)?.awaitsAllowOf == id)
        fixture.inbox.showAllow(of: block)
        #expect(fixture.automations.automationToShow == AutomationShowRequest(automation: id, page: .general))

        let request = try #require(fixture.automations.entry(id: id)?.allowRequest)
        try await fixture.automations.allow(entry.slug, shown: request.hash)
        #expect(fixture.inbox.resumeBlock(of: question) == nil)

        let again = await fixture.inbox.continueInTerminal(question.id)
        guard case .ready(let continuation) = again else {
            Issue.record("Continue in terminal stays refused: \(again)")
            return
        }
        #expect(continuation.sessionID == "session-1")
        #expect(continuation.automation.id == id)
        #expect(continuation.folder.lastPathComponent == entry.slug)

        #expect(await fixture.inbox.answer(question.id, label: "billing") == .sent)
        #expect(answerRequests(fixture).count == 1)
        #expect(fixture.inbox.pendingAnswers[question.id] == "billing")
    }

    /// A record of a run of `entry`, as the program writes it.
    private func recordRun(
        of entry: AutomationEntry,
        _ fixture: AutomationsFixture,
        id: UUID = UUID(),
        status: AutomationRun.Status,
        session: String? = nil
    ) throws -> AutomationRun {
        var run = AutomationRun(
            id: id,
            automationID: try #require(entry.automation?.id),
            status: status,
            startedAt: Date()
        )
        run.sessionID = session
        try fixture.runs.write(run)
        return run
    }

    private func reason(_ outcome: InboxContinueOutcome) -> String? {
        if case .blocked(let block) = outcome { return block.reason }
        return nil
    }

    @Test("While the run that asked goes, the answer is sent and waits; Continue in terminal is refused and says why")
    func whileTheRunGoes() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        // The agent asked before the program knew its session.
        var run = try recordRun(of: entry, fixture, status: .running)
        let question = try fixture.question(of: entry, session: nil, run: run.id)
        await fixture.inbox.reload()
        let program = try #require(try AutomationBackgroundLock.claim(fixture.support))

        let refused = await fixture.inbox.continueInTerminal(question.id)
        #expect(reason(refused)?.contains("Morning logs is still running") == true)
        if case .blocked(let block) = refused { #expect(block.awaitsAllowOf == nil) }

        #expect(await fixture.inbox.answer(question.id, label: "billing") == .sent)
        #expect(answerRequests(fixture).count == 1)
        #expect(fixture.inbox.pendingAnswers[question.id] == "billing")
        #expect(fixture.inbox.resumeBlock(of: question) == nil)
        #expect(await reason(fixture.inbox.continueInTerminal(question.id)) != nil)

        run.status = .done
        run.sessionID = "session-1"
        try fixture.runs.write(run)
        // The run ended and its answer has not gone yet: a terminal would still be a second agent of the session.
        #expect(await reason(fixture.inbox.continueInTerminal(question.id))?.contains("on its way") == true)

        answerRequests(fixture).forEach { fixture.requests.remove($0) }
        guard case .ready(let session) = await fixture.inbox.continueInTerminal(question.id) else {
            Issue.record("Continue in terminal stays refused after the run")
            return
        }
        #expect(session.sessionID == "session-1")
        withExtendedLifetime(program) {}
    }

    @Test("A later run of the automation blocks neither the answer nor Continue in terminal")
    func aLaterRunBlocksNothing() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let asked = try recordRun(of: entry, fixture, status: .done, session: "session-1")
        _ = try recordRun(of: entry, fixture, status: .running, session: "session-2")
        let question = try fixture.question(of: entry, session: nil, run: asked.id)
        await fixture.inbox.reload()
        let program = try #require(try AutomationBackgroundLock.claim(fixture.support))

        guard case .ready(let session) = await fixture.inbox.continueInTerminal(question.id) else {
            Issue.record("A later run refused Continue in terminal")
            return
        }
        #expect(session.sessionID == "session-1")
        #expect(await fixture.inbox.answer(question.id, label: "billing") == .sent)
        withExtendedLifetime(program) {}
    }

    @Test("A run that went on with the session of a question holds it as the first run did")
    func aRunOfTheSameSessionHoldsIt() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let asked = try recordRun(of: entry, fixture, status: .done, session: "session-1")
        _ = try recordRun(of: entry, fixture, status: .running, session: "session-1")
        let question = try fixture.question(of: entry, run: asked.id)
        await fixture.inbox.reload()
        let program = try #require(try AutomationBackgroundLock.claim(fixture.support))

        #expect(await reason(fixture.inbox.continueInTerminal(question.id))?.contains("still running") == true)
        withExtendedLifetime(program) {}
    }

    @Test("A record left running with no program alive holds nothing back: no agent has the session")
    func aStaleRecordHoldsNothing() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let run = try recordRun(of: entry, fixture, status: .running, session: "session-1")
        let question = try fixture.question(of: entry, run: run.id)
        await fixture.inbox.reload()

        guard case .ready = await fixture.inbox.continueInTerminal(question.id) else {
            Issue.record("A record nobody stands behind refused Continue in terminal")
            return
        }
    }

    @Test("An answer that still waits shows as sent after the app starts again; one that fits nothing does not")
    func aWaitingAnswerOutlivesTheApp() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let entry = try await fixture.create()
        fixture.inbox.stop()
        let question = try fixture.question(of: entry)
        let other = try fixture.question(of: entry)
        try fixture.requests.submit(.answer(itemID: question.id, label: "billing"), now: Date())
        try fixture.requests.submit(.answer(itemID: other.id, label: "not offered"), now: Date())

        await fixture.inbox.start()

        #expect(fixture.inbox.pendingAnswers == [question.id: "billing"])
        #expect(answerRequests(fixture).count == 2)
    }

    @Test("A change made just before quit is in its file once the quit returns")
    func quitWaitsForWrites() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let item = try fixture.item(.failure(reason: "No result", lastOutput: nil))
        await fixture.inbox.reload()

        fixture.inbox.archive(item.id)
        await fixture.app.shutdown()

        #expect(fixture.folder.all().first { $0.id == item.id }?.archivedAt != nil)
    }

    @Test("The menu marks what the agent suggested and a folder of several repositories, and picks nothing")
    func projectChoices() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let shop = fixture.base.appending(path: "shop", directoryHint: .isDirectory)
        let api = shop.appending(path: "api/.git", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: api, withIntermediateDirectories: true)
        let plain = fixture.base.appending(path: "billing", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        fixture.app.knownProjects.all = [
            Project(root: plain, name: "billing"),
            Project(root: shop, name: "shop"),
        ]

        var notes = await fixture.inbox.projectChoices(for: InboxPlanPoint(title: "A", suggestedProject: "Billing"))
        #expect(notes.map(\.project.name) == ["billing", "shop"])
        #expect(notes.map(\.note) == [.suggested, .folder])

        notes = await fixture.inbox.projectChoices(for: InboxPlanPoint(title: "A", suggestedProject: "shop"))
        #expect(notes.map(\.note) == [nil, .suggested])

        notes = await fixture.inbox.projectChoices(for: InboxPlanPoint(title: "A", suggestedProject: "gone"))
        #expect(notes.map(\.note) == [nil, .folder])

        let point = InboxPlanPoint(title: "A", suggestedProject: "billing")
        let item = try fixture.item(.report(plan: [point], startedTasks: []))
        await fixture.inbox.reload()
        await #expect(throws: InboxActionError.needsProject) {
            try await fixture.inbox.addToBacklog(item.id, point: 0)
        }
    }

    @Test("The project a banner opens with no window is the last one opened whose folder is there")
    func projectForBanner() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let old = fixture.base.appending(path: "old", directoryHint: .isDirectory)
        let new = fixture.base.appending(path: "new", directoryHint: .isDirectory)
        let gone = fixture.base.appending(path: "gone", directoryHint: .isDirectory)
        fixture.harness.files.add(old, .folder)
        fixture.harness.files.add(new, .folder)
        fixture.app.knownProjects.all = []
        #expect(await fixture.app.projectToOpenForInbox() == nil)
        let now = Date()
        fixture.app.knownProjects.all = [
            Project(root: old, lastOpened: now.addingTimeInterval(-100)),
            Project(root: gone, lastOpened: now),
            Project(root: new, lastOpened: now.addingTimeInterval(-10)),
        ]
        #expect(await fixture.app.projectToOpenForInbox() == new)
    }

    @Test("A second click sends one answer; a label that is not offered or a closed question sends none")
    func answerOnce() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let question = try fixture.question(of: entry)
        await fixture.inbox.reload()

        if case .sent = await fixture.inbox.answer(question.id, label: "nothing") {
            Issue.record("A label not offered went through")
        }
        #expect(answerRequests(fixture).isEmpty)
        #expect(await fixture.inbox.answer(question.id, label: "billing") == .sent)
        _ = await fixture.inbox.answer(question.id, label: "billing")
        #expect(answerRequests(fixture).count == 1)

        // The program took it up: the pending mark goes.
        try await fixture.folder.update(question.id) { stored in
            stored.kind = .question(options: [InboxOption(label: "billing", outcome: "x")], answer: "billing")
        }
        await fixture.inbox.reload()
        #expect(fixture.inbox.pendingAnswers.isEmpty)
    }

    @Test("Without a session or an automation neither goes on, and says why")
    func nothingToGoOnWith() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let noSession = try fixture.question(of: entry, session: nil)
        let gone = try fixture.item(.question(options: [InboxOption(label: "a", outcome: "b")], answer: nil))
        try await fixture.folder.update(gone.id) { $0.sessionID = "session-2" }
        await fixture.inbox.reload()

        if case .sent = await fixture.inbox.answer(noSession.id, label: "billing") {
            Issue.record("An answer with no session went through")
        }
        if case .ready = await fixture.inbox.continueInTerminal(gone.id) {
            Issue.record("A session of a gone automation went on")
        }
        #expect(answerRequests(fixture).isEmpty)
    }

    @Test("Run again of a failure goes as Run now, refuses while the automation waits; its item replaces the failure")
    func runAgainOfRun() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let failed = try fixture.item(.failure(reason: "No result", lastOutput: nil), automation: id)
        await fixture.inbox.reload()
        // The open screen selects the failure, so it is read and leaves no mark.
        #expect(fixture.inbox.item(failed.id)?.isSeen == true)
        #expect(fixture.inbox.railDot == nil)

        try fixture.changeFromOutside(entry)
        let refused = await fixture.inbox.runAgain(failed.id)
        guard case .blocked(let block) = refused else {
            Issue.record("Run again went through: \(refused)")
            return
        }
        #expect(block.awaitsAllowOf == id)
        #expect(fixture.requests.pending().isEmpty)

        let request = try #require(fixture.automations.entry(id: id)?.allowRequest)
        try await fixture.automations.allow(entry.slug, shown: request.hash)
        #expect(await fixture.inbox.runAgain(failed.id) == .sent)
        #expect(fixture.requests.pending().contains { $0.action == .runNow(automationID: id) })
        #expect(fixture.inbox.rerunning.contains(failed.id))
        #expect(fixture.inbox.railDot?.status == .working)

        // Its run comes and goes: the card stops saying it runs.
        await fixture.automations.refreshRuns()
        #expect(fixture.inbox.rerunning.contains(failed.id))
        let run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: Date())
        try fixture.runs.write(run)
        await fixture.automations.refreshRuns()
        #expect(fixture.inbox.rerunning.contains(failed.id))
        var finished = run
        finished.status = .failed
        try fixture.runs.write(finished)
        await fixture.automations.refreshRuns()
        #expect(fixture.inbox.rerunning.isEmpty)
        #expect(fixture.inbox.item(failed.id)?.archivedAt == nil)

        // Its item comes after its record and takes the failure's place.
        let again = try fixture.item(.failure(reason: "No result", lastOutput: nil), automation: id, run: run.id)
        await fixture.inbox.reload()
        #expect(fixture.inbox.item(failed.id)?.archivedAt != nil)
        #expect(fixture.inbox.item(again.id)?.archivedAt == nil)
    }

    @Test("A failure the program archived before its Run again item came hands the selection to that item")
    func rerunFailureArchivedFirst() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let now = Date()
        let failure = InboxItem.Kind.failure(reason: "No result", lastOutput: nil)
        let failed = try fixture.item(failure, automation: id, createdAt: now - 30)
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == failed.id)
        #expect(await fixture.inbox.runAgain(failed.id) == .sent)
        // Newer than both, so it tops the list a lost selection would fall to.
        let other = try fixture.item(.report(plan: [], startedTasks: []), title: "Other", createdAt: now)
        await fixture.inbox.reload()
        #expect(fixture.inbox.item(other.id)?.isSeen == false)
        let run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: now)
        try fixture.runs.write(run)
        await fixture.automations.refreshRuns()

        // The run went well: the program archived the failure, and its item is not read yet.
        try await fixture.folder.update(failed.id) { $0.archivedAt = now }
        await fixture.inbox.reload()
        #expect(fixture.inbox.item(failed.id)?.archivedAt != nil)
        #expect(fixture.inbox.selectedID == failed.id)
        #expect(fixture.inbox.item(other.id)?.isSeen == false)

        let fresh = try fixture.item(.digest, title: "Fresh", automation: id, run: run.id, createdAt: now - 45)
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == fresh.id)
        #expect(fixture.inbox.item(fresh.id)?.isSeen == true)
        #expect(fixture.inbox.item(other.id)?.isSeen == false)
        #expect(fixture.inbox.rerunning.isEmpty)
    }

    @Test("A Run again that went well and left no item lets go of the archived failure")
    func rerunWithoutItemLetsGo() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let now = Date()
        let failure = InboxItem.Kind.failure(reason: "No result", lastOutput: nil)
        let failed = try fixture.item(failure, automation: id, createdAt: now - 30)
        let other = try fixture.item(.report(plan: [], startedTasks: []), title: "Other", createdAt: now - 60)
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == failed.id)
        #expect(await fixture.inbox.runAgain(failed.id) == .sent)
        let run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: now)
        try fixture.runs.write(run)
        await fixture.automations.refreshRuns()

        // Run first found nothing: no item, and the program archived the failure.
        try await fixture.folder.update(failed.id) { $0.archivedAt = now }
        try fixture.runs.write(
            AutomationRun(id: run.id, automationID: id, status: .nothingToDo, startedAt: now, finishedAt: now)
        )
        await fixture.inbox.reload()
        await fixture.automations.refreshRuns()

        #expect(fixture.inbox.selectedID == other.id)
        #expect(fixture.inbox.rerunning.isEmpty)
    }

    @Test("A failure archived by hand while its Run again runs hands the selection on at once")
    func rerunFailureArchivedByHand() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let id = try #require(entry.automation?.id)
        let now = Date()
        let failure = InboxItem.Kind.failure(reason: "No result", lastOutput: nil)
        let failed = try fixture.item(failure, automation: id, createdAt: now - 30)
        let other = try fixture.item(.report(plan: [], startedTasks: []), title: "Other", createdAt: now - 60)
        await fixture.inbox.reload()
        #expect(await fixture.inbox.runAgain(failed.id) == .sent)
        try fixture.runs.write(AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: now))
        await fixture.automations.refreshRuns()

        #expect(fixture.inbox.archive(failed.id) == .archived)

        #expect(fixture.inbox.selectedID == other.id)
    }

    // MARK: - Digest and Archive

    @Test("A digest that was read leaves for Archive as another item is selected, and Undo brings it back selected")
    func digestAndUndo() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let now = Date()
        let digest = try fixture.item(.digest, title: "Top 5", createdAt: now)
        let report = try fixture.item(.report(plan: [], startedTasks: []), title: "Logs", createdAt: now - 60)
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == digest.id)
        #expect(fixture.inbox.item(digest.id)?.isSeen == true)
        #expect(fixture.inbox.item(report.id)?.isSeen == false)

        fixture.inbox.select(report.id)
        #expect(fixture.inbox.item(digest.id)?.archivedAt != nil)
        #expect(fixture.inbox.selectedID == report.id)
        #expect(fixture.inbox.visibleItems.map(\.id) == [report.id])
        #expect(fixture.told.contains(.archived(item: digest.id, title: "Top 5", clearsAnswer: false)))
        #expect(fixture.app.canAct(on: .automation(.archived(item: digest.id, title: "Top 5", clearsAnswer: false))))

        await fixture.inbox.writesEnded()
        #expect(fixture.folder.item(digest.id)?.archivedAt != nil)

        fixture.inbox.undoArchive(digest.id)
        #expect(fixture.inbox.item(digest.id)?.archivedAt == nil)
        #expect(fixture.inbox.selectedID == digest.id)
        #expect(!fixture.app.canAct(on: .automation(.archived(item: digest.id, title: "Top 5", clearsAnswer: false))))
        await fixture.inbox.writesEnded()
        #expect(fixture.folder.item(digest.id)?.archivedAt == nil)
        // The report selected a moment ago is no digest: it never leaves by itself.
        fixture.inbox.select(digest.id)
        #expect(fixture.inbox.item(report.id)?.archivedAt == nil)
    }

    @Test("What the sessions of a Drakkar that crashed left goes at the next start")
    func sessionLeftovers() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let support = try #require(fixture.inbox.supportFolder)
        let files = AutomationSessionFolder(folder: support).files(ofItem: UUID())
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        fixture.inbox.app?.inboxPanes.removeLeftovers()
        #expect(!FileManager.default.fileExists(atPath: files.path(percentEncoded: false)))
    }

    @Test("A digest not looked at, or with a session going on, stays when the selection moves")
    func digestStays() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let sessions = ScriptedSessions()
        fixture.inbox.sessions = sessions
        let now = Date()
        let report = try fixture.item(.report(plan: [], startedTasks: []), createdAt: now)
        let unread = try fixture.item(.digest, title: "Unread", createdAt: now - 60)
        let continued = try fixture.item(.digest, title: "Continued", createdAt: now - 120)
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == report.id)

        fixture.inbox.select(continued.id)
        sessions.states[continued.id] = .idle
        fixture.inbox.select(report.id)
        #expect(fixture.inbox.item(continued.id)?.archivedAt == nil)
        #expect(fixture.inbox.item(unread.id)?.archivedAt == nil)
        #expect(fixture.inbox.item(unread.id)?.isSeen == false)
    }

    @Test(
        "Archive: a busy session asks first and ends once confirmed; an idle one ends quietly; Restore brings it back"
    )
    func archiveWithSession() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let sessions = ScriptedSessions()
        fixture.inbox.sessions = sessions
        let busy = try fixture.item(.report(plan: [], startedTasks: []), title: "Busy")
        let idle = try fixture.item(.report(plan: [], startedTasks: []), title: "Idle")
        let plain = try fixture.item(.report(plan: [], startedTasks: []), title: "Plain")
        await fixture.inbox.reload()
        sessions.states = [busy.id: .busy, idle.id: .idle]

        #expect(fixture.inbox.archive(busy.id) == .asksFirst)
        #expect(fixture.inbox.item(busy.id)?.archivedAt == nil)
        #expect(sessions.ended.isEmpty)
        #expect(fixture.inbox.archive(busy.id, confirmed: true) == .archived)
        #expect(fixture.inbox.item(busy.id)?.archivedAt != nil)
        #expect(sessions.ended == [busy.id])

        #expect(fixture.inbox.archive(idle.id) == .archived)
        #expect(sessions.ended == [busy.id, idle.id])

        #expect(fixture.inbox.archive(plain.id) == .archived)
        #expect(sessions.ended.count == 2)

        fixture.inbox.setView(.archive)
        #expect(Set(fixture.inbox.visibleItems.map(\.id)) == [busy.id, idle.id, plain.id])
        fixture.inbox.restore(plain.id)
        #expect(fixture.inbox.view == .inbox)
        #expect(fixture.inbox.selectedID == plain.id)
        #expect(fixture.inbox.item(plain.id)?.archivedAt == nil)
    }

    @Test("Not a task closes the question to Archive with no agent told; Undo opens it again")
    func notATask() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let entry = try await fixture.create()
        let question = try fixture.question(of: entry)
        await fixture.inbox.reload()

        fixture.inbox.notATask(question.id)
        #expect(fixture.inbox.item(question.id)?.archivedAt != nil)
        #expect(answerRequests(fixture).isEmpty)
        #expect(fixture.processes.requests.isEmpty)

        fixture.inbox.undoArchive(question.id, clearsAnswer: true)
        guard case .question(_, nil)? = fixture.inbox.item(question.id)?.kind else {
            Issue.record("The question stayed closed")
            return
        }
        #expect(fixture.inbox.item(question.id)?.archivedAt == nil)
    }

    // MARK: - The plan

    @Test("Add to Backlog makes a task and no agent; Undo takes it out; an item without a project asks for one")
    func addToBacklog() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let root = fixture.harness.root
        let plan = [InboxPlanPoint(title: "Fix the 500", detail: "On export")]
        let report = try fixture.item(
            .report(plan: plan, startedTasks: []),
            projectPath: root.path(percentEncoded: false)
        )
        let noProject = try fixture.item(.report(plan: plan, startedTasks: []))
        await fixture.inbox.reload()

        try await fixture.inbox.addToBacklog(report.id, point: 0)
        let backlog = fixture.app.backlogs.backlog(atRoot: root)
        #expect(backlog.backlog.tasks.map(\.title) == ["Fix the 500"])
        #expect(backlog.backlog.tasks.first?.body == "On export")
        guard case .report(let taken, _)? = fixture.inbox.item(report.id)?.kind else {
            Issue.record("The report is gone")
            return
        }
        #expect(taken[0].taken?.backlogTask != nil)
        #expect(taken[0].taken?.workspace == nil)
        #expect(fixture.harness.worktrees.createdOptions.withLock { $0.isEmpty })

        try await fixture.inbox.undoAddToBacklog(report.id, point: 0)
        #expect(backlog.backlog.tasks.isEmpty)
        guard case .report(let back, _)? = fixture.inbox.item(report.id)?.kind else {
            Issue.record("The report is gone")
            return
        }
        #expect(back[0].taken == nil)

        await #expect(throws: InboxActionError.needsProject) {
            try await fixture.inbox.addToBacklog(noProject.id, point: 0)
        }
        try await fixture.inbox.addToBacklog(noProject.id, point: 0, project: root)
        #expect(backlog.backlog.tasks.map(\.title) == ["Fix the 500"])
        await #expect(throws: InboxActionError.noSuchPoint) {
            try await fixture.inbox.addToBacklog(report.id, point: 5)
        }
    }

    @Test("Start agent makes a workspace at once, with the setting for agents off too, and says where")
    func startAgent() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        var settings = fixture.app.settings
        settings.agentsCanCreateWorkspaces = false
        await fixture.app.appSettings.save(settings)
        let root = fixture.harness.root
        let plan = [InboxPlanPoint(title: "Fix the 500", detail: "On export")]
        let report = try fixture.item(
            .report(plan: plan, startedTasks: []),
            projectPath: root.path(percentEncoded: false)
        )
        await fixture.inbox.reload()

        try await fixture.inbox.startAgent(report.id, point: 0, in: .newWorkspace)
        let project = try #require(fixture.app.appWindows.project(at: root))
        #expect(project.workspaces.count == 1)
        guard case .report(let taken, _)? = fixture.inbox.item(report.id)?.kind else {
            Issue.record("The report is gone")
            return
        }
        #expect(taken[0].taken?.workspace == "fix-the-500")
        #expect(taken[0].taken?.workspacePath != nil)
        let tab = try #require(project.workspaces.first.flatMap(project.tabState.tab(for:)))
        #expect(await eventually { tab.agentPane?.command?.command?.contains("Fix the 500") == true })
    }

    // MARK: - The workspace of a point goes away

    /// A report with one point an agent took in `workspace`, its folder given and read.
    private func takenReport(_ fixture: AutomationsFixture, isMerged: Bool = false) async throws -> (UUID, String) {
        let path = fixture.base.appending(path: "worktrees/ws-1", directoryHint: .isDirectory)
        let taken = InboxPlanPoint.Taken(
            project: "project",
            workspace: "fix-the-500",
            workspacePath: path.path(percentEncoded: false),
            projectPath: fixture.harness.root.path(percentEncoded: false),
            isMerged: isMerged
        )
        let plan = [InboxPlanPoint(title: "Fix the 500", taken: taken)]
        let report = try fixture.item(.report(plan: plan, startedTasks: []))
        await fixture.inbox.reload()
        return (report.id, PathKey.normalized(path))
    }

    private func point(_ fixture: AutomationsFixture, of report: UUID) throws -> InboxPlanPoint {
        try #require(fixture.inbox.item(report)?.planPoints.first)
    }

    @Test("A Delete frees the point; its Undo brings it back, here and in the file")
    func deleteFreesPointUndoBringsItBack() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let (report, path) = try await takenReport(fixture)
        let was = try #require(try point(fixture, of: report).taken)
        let batch = UUID()

        fixture.inbox.record(.deleted(workspace: path, batch: batch))
        #expect(try point(fixture, of: report).taken == nil)
        #expect(try point(fixture, of: report).released == InboxPlanPoint.Released(batch: batch, taken: was))
        await fixture.inbox.writesEnded()
        #expect(fixture.folder.all().first { $0.id == report }?.planPoints.first?.taken == nil)

        fixture.inbox.record(.deletionUndone(batch: batch))
        var back = was
        back.status = .needsYou
        #expect(try point(fixture, of: report).taken == back)
        #expect(try point(fixture, of: report).released == nil)
        await fixture.inbox.writesEnded()
        #expect(fixture.folder.all().first { $0.id == report }?.planPoints.first?.taken == back)
    }

    @Test("Once the Delete can't be undone nothing is left to restore; a Forget never had anything")
    func purgedDeleteRestoresNothing() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let (purged, path) = try await takenReport(fixture)
        let batch = UUID()
        fixture.inbox.record(.deleted(workspace: path, batch: batch))
        fixture.inbox.record(.batchPurged(batch))
        #expect(try point(fixture, of: purged).released == nil)
        fixture.inbox.record(.deletionUndone(batch: batch))
        #expect(try point(fixture, of: purged).taken == nil)

        let (forgotten, _) = try await takenReport(fixture)
        fixture.inbox.record(.deleted(workspace: path, batch: nil))
        #expect(try point(fixture, of: forgotten).taken == nil)
        #expect(try point(fixture, of: forgotten).released == nil)
    }

    @Test("Another workspace's Delete leaves the point, and one in the backlog has no workspace to lose")
    func otherDeleteLeavesPoint() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let (report, path) = try await takenReport(fixture)
        fixture.inbox.record(.deleted(workspace: path + "-other", batch: UUID()))
        #expect(try point(fixture, of: report).taken != nil)

        let inBacklog = InboxPlanPoint.Taken(project: "project", backlogTask: 1)
        let plan = [InboxPlanPoint(title: "Fix", taken: inBacklog)]
        let item = try fixture.item(.report(plan: plan, startedTasks: []))
        await fixture.inbox.reload()
        fixture.inbox.record(.deleted(workspace: path, batch: UUID()))
        #expect(try point(fixture, of: item.id).taken == inBacklog)
    }

    @Test("A merged workspace's Delete frees nothing; a merge taken back does")
    func mergedKeepsPoint() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let (report, path) = try await takenReport(fixture)

        fixture.inbox.record(.merged(workspace: path, commit: "abc", at: Date()))
        fixture.inbox.record(.deleted(workspace: path, batch: UUID()))
        #expect(try point(fixture, of: report).taken?.isMerged == true)
        #expect(try point(fixture, of: report).released == nil)

        fixture.inbox.record(.mergeUndone(workspace: path))
        #expect(try point(fixture, of: report).taken?.isMerged == false)
        fixture.inbox.record(.deleted(workspace: path, batch: nil))
        #expect(try point(fixture, of: report).taken == nil)

        let (intoParent, _) = try await takenReport(fixture)
        let parent = BacklogWorkspace(path: path + "-parent", branch: "parent")
        fixture.inbox.record(.mergedIntoParent(workspace: path, parent: parent))
        fixture.inbox.record(.deleted(workspace: path, batch: nil))
        #expect(try point(fixture, of: intoParent).taken?.isMerged == true)
    }

    @Test("An event that comes before the items are read waits for them")
    func eventWaitsForItems() async throws {
        let fixture = try AutomationsFixture()
        let path = fixture.base.appending(path: "worktrees/ws-1", directoryHint: .isDirectory)
        let taken = InboxPlanPoint.Taken(
            project: "project",
            workspacePath: path.path(percentEncoded: false),
            projectPath: fixture.harness.root.path(percentEncoded: false)
        )
        let plan = [InboxPlanPoint(title: "Fix the 500", taken: taken)]
        let report = try fixture.item(.report(plan: plan, startedTasks: []))
        fixture.inbox.record(.deleted(workspace: PathKey.normalized(path), batch: nil))
        await fixture.inbox.reload()
        #expect(try point(fixture, of: report.id).taken == nil)
    }

    @Test("A point written before merges and releases were kept reads as not merged and not released")
    func oldPointDecodes() throws {
        let json = #"""
            {"title":"Fix",
             "taken":{"project":"billing","workspace":"ws-1","workspacePath":"/w/ws-1/","projectPath":"/p/"}}
            """#
        let point = try JSONDecoder().decode(InboxPlanPoint.self, from: Data(json.utf8))
        #expect(point.taken?.workspace == "ws-1")
        #expect(point.taken?.isMerged == false)
        #expect(point.released == nil)
    }

    @Test("A problem goes to the agent and the backlog as its title and detail, like any point")
    func problemTakesTitleAndDetail() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let root = fixture.harness.root
        let problem = InboxPlanPoint(
            title: "MySQL is open",
            detail: "The full analysis",
            severity: .urgent,
            summary: "The short summary",
            solution: "The one solution"
        )
        let report = try fixture.item(
            .report(plan: [problem, problem], startedTasks: []),
            projectPath: root.path(percentEncoded: false)
        )
        await fixture.inbox.reload()

        try await fixture.inbox.addToBacklog(report.id, point: 0)
        let task = try #require(fixture.app.backlogs.backlog(atRoot: root).backlog.tasks.first)
        #expect(task.title == "MySQL is open")
        #expect(task.body == "The full analysis")

        try await fixture.inbox.startAgent(report.id, point: 1, in: .newWorkspace)
        let project = try #require(fixture.app.appWindows.project(at: root))
        let tab = try #require(project.workspaces.first.flatMap(project.tabState.tab(for:)))
        #expect(await eventually { tab.agentPane?.command?.command?.contains("The full analysis") == true })
        let command = tab.agentPane?.command?.command ?? ""
        #expect(command.contains("MySQL is open"))
        #expect(!command.contains("The short summary"))
        #expect(!command.contains("The one solution"))
        #expect(fixture.inbox.pointsBeingTaken.isEmpty)
    }

    @Test("A second click while a point is being taken makes no second workspace or task")
    func secondClickWhileTaking() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let root = fixture.harness.root
        let plan = [InboxPlanPoint(title: "Fix the 500", detail: "On export"), InboxPlanPoint(title: "Retry")]
        let report = try fixture.item(
            .report(plan: plan, startedTasks: []),
            projectPath: root.path(percentEncoded: false)
        )
        await fixture.inbox.reload()

        async let first: Void = fixture.inbox.startAgent(report.id, point: 0, in: .newWorkspace)
        async let second: Void = fixture.inbox.startAgent(report.id, point: 0, in: .newWorkspace)
        _ = try await (first, second)
        let project = try #require(fixture.app.appWindows.project(at: root))
        #expect(project.workspaces.count == 1)

        async let task: Void = fixture.inbox.addToBacklog(report.id, point: 1)
        async let again: Void = fixture.inbox.addToBacklog(report.id, point: 1)
        _ = try await (task, again)
        #expect(fixture.app.backlogs.backlog(atRoot: root).backlog.tasks.map(\.title) == ["Retry"])
    }

    // MARK: - Lists and marks

    @Test("The chip shows with a second source; the filter works in both lists; its menu has Any and No project")
    func filter() async throws {
        let fixture = try AutomationsFixture()
        await opened(fixture)
        let billing = "/projects/billing"
        let first = try fixture.item(.digest, projectPath: billing)
        await fixture.inbox.reload()
        #expect(fixture.inbox.showsFilter == false)

        let shop = try fixture.item(.digest, projectPath: "/projects/shop")
        let none = try fixture.item(.digest)
        await fixture.inbox.reload()
        #expect(fixture.inbox.showsFilter)
        #expect(fixture.inbox.filterChoices.map(\.title) == ["Any", "billing", "shop", "No project"])
        #expect(fixture.inbox.filterChoices.map(\.count) == [3, 1, 1, 1])

        fixture.inbox.setFilter(.project(billing))
        #expect(fixture.inbox.visibleItems.map(\.id) == [first.id])
        #expect(fixture.inbox.selectedID == first.id)
        fixture.inbox.setFilter(.noProject)
        #expect(fixture.inbox.visibleItems.map(\.id) == [none.id])
        fixture.inbox.setFilter(.any)
        #expect(fixture.inbox.visibleItems.count == 3)
        _ = shop
    }

    @Test("A row leads to Tools only for what they can list")
    func reasonRowLeadsToTools() throws {
        let fixture = try AutomationsFixture()
        #expect(fixture.inbox.canTurnOn(InboxReasonRow(tool: "jira.search")))
        for tool in ["bash", "web-search", "web-fetch", "subagents"] {
            #expect(fixture.inbox.canTurnOn(InboxReasonRow(tool: tool)), "\(tool)")
        }
        #expect(!fixture.inbox.canTurnOn(InboxReasonRow(tool: "Edit")))
        #expect(!fixture.inbox.canTurnOn(InboxReasonRow(tool: "Bash")))
    }

    @Test("The rail's mark: an unread failure, needs you, work to look at, an unread result; a run alone has none")
    func railDot() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        #expect(fixture.inbox.railDot == nil)

        let report = try fixture.item(.report(plan: [], startedTasks: []))
        await fixture.inbox.reload()
        // A read the host's own word on the new file started meanwhile may land after this one: wait for the item.
        #expect(await eventually { fixture.inbox.railDot == InboxRailDot(status: .done, isUnseen: true) })
        fixture.inbox.markSeen(report.id)
        #expect(fixture.inbox.railDot == nil)

        let (_, run) = try await fixture.taskAutomation()
        await fixture.automations.refreshRuns()
        #expect(fixture.inbox.railDot == nil)

        let entry = try #require(fixture.automations.entries.first)
        let question = try fixture.question(of: entry)
        await fixture.inbox.reload()
        #expect(await eventually { fixture.inbox.railDot == InboxRailDot(status: .needsYou, isUnseen: true) })

        let failure = try fixture.item(.failure(reason: "No result", lastOutput: nil))
        await fixture.inbox.reload()
        #expect(await eventually { fixture.inbox.railDot == InboxRailDot(status: .error, isUnseen: true) })
        fixture.inbox.markSeen(failure.id)
        #expect(fixture.inbox.railDot == InboxRailDot(status: .needsYou, isUnseen: true))
        fixture.inbox.markSeen(question.id)
        #expect(fixture.inbox.railDot == InboxRailDot(status: .needsYou, isUnseen: false))
        fixture.inbox.archive(question.id)
        #expect(fixture.inbox.railDot == nil)
        _ = run
    }

    @Test("The segment counts what asks: unread or waiting; a result or a failure read is not counted")
    func askingCount() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let sessions = ScriptedSessions()
        fixture.inbox.sessions = sessions
        let entry = try await fixture.create()
        let report = try fixture.item(.report(plan: [], startedTasks: []))
        let failure = try fixture.item(.failure(reason: "No result", lastOutput: nil))
        let question = try fixture.question(of: entry)
        let continued = try fixture.item(.digest, title: "Continued")
        await fixture.inbox.reload()
        #expect(fixture.inbox.askingCount == 4)

        for item in [report, failure, question, continued] {
            fixture.inbox.markSeen(item.id)
        }
        #expect(fixture.inbox.askingCount == 1)
        #expect(fixture.inbox.isAsking(try #require(fixture.inbox.item(question.id))))
        #expect(!fixture.inbox.isAsking(try #require(fixture.inbox.item(failure.id))))
        #expect(!fixture.inbox.isAsking(try #require(fixture.inbox.item(report.id))))

        sessions.states[continued.id] = .needsYou
        #expect(fixture.inbox.askingCount == 2)
        sessions.states[continued.id] = .busy
        #expect(fixture.inbox.askingCount == 1)

        fixture.inbox.archive(question.id)
        #expect(fixture.inbox.askingCount == 0)
        #expect(fixture.inbox.railDot?.status == .working)
    }

    @Test("A new item tells once with the app open; what was there at launch tells nothing")
    func tellsOfNewItems() async throws {
        let fixture = try AutomationsFixture()
        let old = try fixture.item(.digest, title: "Old")
        _ = await fixture.harness.open()
        #expect(fixture.inbox.item(old.id) != nil)
        #expect(fixture.told.isEmpty)

        let new = try fixture.item(.report(plan: [], startedTasks: []), title: "New")
        await fixture.inbox.reload()
        await fixture.inbox.reload()
        let told = fixture.told.filter {
            if case .inboxItem = $0 { return true }
            return false
        }
        #expect(told == [.inboxItem(item: new.id, automation: "Morning logs", title: "New", tone: .done)])

        fixture.app.show(told[0])
        #expect(fixture.inbox.itemToShow == new.id)
    }

    @Test("A reload ends with what it read, while a later one, as the watcher's, is still under way")
    func reloadOverlappedByLaterOne() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        let item = try fixture.item(.digest)

        let later = Task { await fixture.inbox.reload() }
        await fixture.inbox.reload()
        #expect(fixture.inbox.item(item.id) != nil)
        await later.value
        #expect(fixture.inbox.item(item.id) != nil)
    }

    @Test("Without automation services every store stays empty and refuses")
    func noServices() async throws {
        let harness = Harness()
        _ = await harness.open()
        #expect(harness.store.inbox.items.isEmpty)
        #expect(harness.store.automations.entries.isEmpty)
        #expect(harness.store.connections.snapshot.entries.isEmpty)
        await #expect(throws: AutomationActionError.noSuchAutomation) {
            try await harness.store.automations.runNow(UUID())
        }
    }
}

@Suite("The connections store", .serialized)
@MainActor
struct AutomationsConnectionsTests {
    private func secret(_ name: String) -> Connection {
        Connection(name: name, kind: .secret)
    }

    @Test("A form's save runs at once; a change from outside waits for Allow of what was shown")
    func allow() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let connection = secret("TELEGRAM_TOKEN")
        #expect(try await store.save(connection, replacing: nil) == .allowed)
        #expect(store.entry(named: "TELEGRAM_TOKEN")?.change == nil)

        let config = ConnectionsConfig(folder: fixture.support, keychain: fixture.keychain)
        let proposed = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "https://example.com/mcp")))
        try await config.propose(proposed)
        await store.refresh()
        #expect(store.entry(named: "logs")?.change == .added)

        await #expect(throws: AutomationActionError.self) {
            let other = Connection(name: "logs", kind: .mcpHTTP(MCPHTTPServer(url: "https://other")))
            try await store.allow("logs", shown: other)
        }
        #expect(store.entry(named: "logs")?.change == .added)
        try await store.allow("logs", shown: proposed)
        #expect(store.entry(named: "logs")?.change == nil)
        store.stop()
    }

    @Test("Delete names the automations it stops and offers Undo, which brings it back allowed with its value")
    func deleteAndUndo() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        try await store.save(secret("TELEGRAM_TOKEN"), replacing: nil)
        try await store.setValue("value", for: "TELEGRAM_TOKEN", in: "TELEGRAM_TOKEN")
        var automation = Automation(id: UUID(), name: "Weekly")
        automation.tools = ["TELEGRAM_TOKEN.send"]
        try await fixture.automations.create(automation)
        #expect(store.automations(using: "TELEGRAM_TOKEN") == ["Weekly"])

        #expect(try await store.delete("TELEGRAM_TOKEN") == ["Weekly"])
        #expect(store.entry(named: "TELEGRAM_TOKEN") == nil)
        #expect(store.canUndoDelete("TELEGRAM_TOKEN"))
        #expect(try await store.hasValue("TELEGRAM_TOKEN", in: "TELEGRAM_TOKEN"))

        try await store.undoDelete("TELEGRAM_TOKEN")
        #expect(store.entry(named: "TELEGRAM_TOKEN")?.change == nil)
        #expect(store.canUndoDelete("TELEGRAM_TOKEN") == false)
        store.stop()
    }

    @Test("Import reads the file the agent's adapter names under the given home, and leaves it as it was")
    func importThroughAdapter() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let file = fixture.base.appending(path: ".claude.json")
        let text = #"{"mcpServers": {"github": {"command": "/bin/echo", "env": {"TOKEN": "abc"}}}}"#
        try Data(text.utf8).write(to: file)

        #expect(fixture.connections.importSource != nil)
        let offer = try await fixture.connections.importOffer()
        #expect(offer.connections.map(\.connection.name) == ["github"])
        #expect(try String(contentsOf: file, encoding: .utf8) == text)

        try await fixture.connections.add(try #require(offer.connections.first))
        #expect(fixture.connections.entry(named: "github")?.change == nil)
        #expect(try await fixture.keychain.accounts().count == 1)
        fixture.connections.stop()
    }

    @Test("A save tests nothing; the user's test says running, then what the server did")
    func check() async throws {
        let fixture = try AutomationsFixture()
        await fixture.app.start(launchDirectory: nil)
        let store = fixture.connections
        let missing = Connection(name: "broken", kind: .mcpStdio(MCPStdioServer(command: "/nonexistent/drakkar-test")))
        try await store.save(missing, replacing: nil)
        #expect(store.tests["broken"] == nil)
        store.test("broken")
        #expect(store.tests["broken"] == .running)
        #expect(
            await eventually {
                if case .failed = store.tests["broken"] { return true }
                return false
            }
        )
        store.stop()
    }
}
