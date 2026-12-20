import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

@Suite("A run's result in the Inbox", .serialized)
@MainActor
struct InboxRunResultTests {
    private let report = InboxItem.Kind.report(plan: [], startedTasks: [])

    private func opened() async throws -> AutomationsFixture {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        return fixture
    }

    private func run(_ status: AutomationRun.Status = .done) -> AutomationRun {
        AutomationRun(id: UUID(), automationID: UUID(), status: status, startedAt: Date())
    }

    @Test("A report and a digest are found by the run they name, not by another's")
    func byRun() async throws {
        let fixture = try await opened()
        let ofReport = run()
        let ofDigest = run()
        let reported = try fixture.item(report, run: ofReport.id)
        let digest = try fixture.item(.digest, run: ofDigest.id)
        try fixture.item(.digest, run: UUID())
        try fixture.item(.digest)
        await fixture.inbox.reload()

        #expect(await fixture.inbox.showResult(of: ofReport))
        #expect(fixture.inbox.itemToShow == reported.id)
        #expect(fixture.inbox.selectedID == reported.id)
        #expect(await fixture.inbox.showResult(of: ofDigest))
        #expect(fixture.inbox.itemToShow == digest.id)
    }

    @Test("Of several results the newest shows, whatever order they were written in")
    func newest() async throws {
        let fixture = try await opened()
        let finished = run()
        let now = Date()
        try fixture.item(.digest, run: finished.id, createdAt: now - 120)
        let newest = try fixture.item(report, run: finished.id, createdAt: now)
        try fixture.item(report, run: finished.id, createdAt: now - 60)
        await fixture.inbox.reload()

        #expect(fixture.inbox.result(ofRun: finished.id)?.id == newest.id)
    }

    @Test("A question or a failure of the run is not its result, even when newer")
    func otherKinds() async throws {
        let fixture = try await opened()
        let finished = run()
        let now = Date()
        let digest = try fixture.item(.digest, run: finished.id, createdAt: now - 60)
        try fixture.item(.question(options: [], answer: nil), run: finished.id, createdAt: now)
        try fixture.item(.failure(reason: "Stopped", lastOutput: nil), run: finished.id, createdAt: now)
        await fixture.inbox.reload()

        #expect(fixture.inbox.result(ofRun: finished.id)?.id == digest.id)
    }

    @Test("An archived result opens in Archive, with no filter in the way")
    func archived() async throws {
        let fixture = try await opened()
        let finished = run()
        let item = try fixture.item(report, projectPath: "/projects/billing", run: finished.id)
        await fixture.inbox.reload()
        fixture.inbox.setFilter(.project("/projects/shop"))
        _ = fixture.inbox.archive(item.id)
        await fixture.inbox.writesEnded()

        #expect(await fixture.inbox.showResult(of: finished))
        #expect(fixture.inbox.view == .archive)
        #expect(fixture.inbox.filter == .any)
        #expect(fixture.inbox.itemToShow == item.id)
    }

    @Test("A result in the Inbox opens the Inbox, though the screen was left on Archive")
    func inInbox() async throws {
        let fixture = try await opened()
        let finished = run()
        try fixture.item(.digest, run: finished.id)
        await fixture.inbox.reload()
        fixture.inbox.setView(.archive)

        #expect(await fixture.inbox.showResult(of: finished))
        #expect(fixture.inbox.view == .inbox)
    }

    @Test("A deleted result leaves the run's own page")
    func deleted() async throws {
        let fixture = try await opened()
        let finished = run()
        let item = try fixture.item(report, run: finished.id)
        await fixture.inbox.reload()
        fixture.folder.remove(item.id)
        await fixture.inbox.reload()

        #expect(await !fixture.inbox.showResult(of: finished))
        #expect(fixture.inbox.itemToShow == nil)
    }

    @Test("A run without a result leaves its own page")
    func noResult() async throws {
        let fixture = try await opened()
        try fixture.item(report)
        await fixture.inbox.reload()

        #expect(await !fixture.inbox.showResult(of: run()))
        #expect(fixture.inbox.itemToShow == nil)
    }

    @Test("A run that did not end well leaves its own page, though a result names it")
    func otherStatus() async throws {
        let fixture = try await opened()
        for status in AutomationRun.Status.allCases where status != .done {
            let other = run(status)
            try fixture.item(.digest, run: other.id)
            await fixture.inbox.reload()
            #expect(await !fixture.inbox.showResult(of: other), "\(status)")
        }
        #expect(fixture.inbox.itemToShow == nil)
    }

    @Test("With no project window a result shows only when a project can open for it")
    func noWindow() async throws {
        let fixture = try await opened()
        let finished = run()
        let item = try fixture.item(report, run: finished.id)
        await fixture.inbox.reload()
        fixture.app.appWindows.windows.forEach(fixture.app.appWindows.closeWindow)
        #expect(fixture.app.appWindows.windows.isEmpty)
        let known = fixture.app.knownProjects.all

        fixture.app.knownProjects.all = []
        #expect(await !fixture.inbox.showResult(of: finished))
        #expect(fixture.inbox.itemToShow == nil)

        fixture.app.knownProjects.all = known
        fixture.harness.files.add(fixture.harness.root, .folder)
        #expect(await fixture.inbox.showResult(of: finished))
        #expect(fixture.inbox.itemToShow == item.id)
    }
}
