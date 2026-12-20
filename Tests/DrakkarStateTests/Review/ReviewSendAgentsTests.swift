import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review's Send among several agents of the target")
struct ReviewSendAgentsTests {
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
    }

    private func reviewedMain() async -> Reviewed {
        let harness = ReviewHarness()
        let (project, review) = await harness.open()
        review.review(project.main)
        _ = await eventually { !review.isLoading }
        return Reviewed(harness: harness, project: project, review: review)
    }

    private func claudeTab(in project: ProjectStore) async throws -> (TabModel, PaneModel) {
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        return (tab, pane)
    }

    private func addNote(_ review: ReviewStore, _ text: String = "Note") {
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "x", text: text)
    }

    @Test func runningAgentsAreListedInTabOrderByTheirTitles() async throws {
        let setup = await reviewedMain()
        let project = setup.project
        let (named, _) = try await claudeTab(in: project)
        let (_, titled) = try await claudeTab(in: project)
        let (_, exited) = try await claudeTab(in: project)
        let (_, plain) = try await claudeTab(in: project)
        project.tabState.rename(named, to: "tests")
        titled.sessionTitle = "Fix login redirect on expired session"
        project.panePrograms.paneExited(exited, code: 1)
        setup.review.review(project.main)
        let agents = setup.review.sendAgents
        #expect(agents.map(\.label) == ["tests", "Fix login redirect on expired session", "New session 2"])
        #expect(agents.map(\.shortLabel) == ["tests", "Fix login redirect…", "New session 2"])
        #expect(agents.last?.pane === plain)
    }

    @Test func aPickSendsToThatAgentAndMakesItTheOneSendNamesNext() async throws {
        let setup = await reviewedMain()
        let project = setup.project
        let review = setup.review
        let (first, firstPane) = try await claudeTab(in: project)
        let (second, secondPane) = try await claudeTab(in: project)
        review.review(project.main)
        #expect(review.targetAgent === firstPane)
        addNote(review)
        review.notebook.sendNotes(to: secondPane)
        #expect(setup.harness.sent.panes.withLock { $0 } == [secondPane.id])
        #expect(review.notebook.notes.isEmpty)
        #expect(project.activeTab === second)
        #expect(review.targetAgent === secondPane)
        // Send names the agent focused last: another pick, then plain Send, go to it.
        review.review(project.main)
        addNote(review)
        review.notebook.sendNotes(to: firstPane)
        addNote(review)
        review.notebook.sendNotes()
        #expect(setup.harness.sent.panes.withLock { $0 } == [secondPane.id, firstPane.id, firstPane.id])
        #expect(project.activeTab === first)
    }

    @Test func aPickedAgentThatExitedMeanwhileTakesNothingAndTheNotesStay() async throws {
        let setup = await reviewedMain()
        let project = setup.project
        let review = setup.review
        _ = try await claudeTab(in: project)
        let (_, gone) = try await claudeTab(in: project)
        review.review(project.main)
        addNote(review)
        project.panePrograms.paneExited(gone, code: 0)
        review.notebook.sendNotes(to: gone)
        #expect(setup.harness.sent.items.withLock { $0.isEmpty })
        #expect(review.notebook.notes.count == 1)
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(title == "claude is not running")
    }
}
