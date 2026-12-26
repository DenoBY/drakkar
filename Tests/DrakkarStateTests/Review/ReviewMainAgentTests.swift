import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Review notes to the claude of your branch")
struct ReviewMainAgentTests {
    private struct Reviewed {
        let harness: ReviewHarness
        let project: ProjectStore
        let review: ReviewStore
    }

    /// The project with your branch open in Review.
    private func reviewedMain() async -> Reviewed {
        let harness = ReviewHarness()
        let (project, review) = await harness.open()
        review.review(project.main)
        _ = await eventually { !review.isLoading }
        return Reviewed(harness: harness, project: project, review: review)
    }

    /// Opens a claude tab in the main checkout and waits for claude to start.
    private func claudeTab(in project: ProjectStore) async throws -> (TabModel, PaneModel) {
        let tab = project.tabState.newTab(.claude)
        let pane = try #require(tab.agentPane)
        #expect(await eventually { pane.command != nil })
        return (tab, pane)
    }

    private func addNote(_ review: ReviewStore) {
        review.notebook.addNote(path: "a.py", line: 1, onRemovedLine: false, code: "x", text: "Note")
    }

    @Test("Without Claude in the main tabs there is no agent and the notes stay")
    func noClaude() async throws {
        let setup = await reviewedMain()
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        #expect(project.mainTabs.flatMap(\.orderedPanes).allSatisfy { $0.kind == .shell })
        addNote(review)
        #expect(review.targetAgent == nil)
        await review.notebook.sendNotes()
        #expect(review.notebook.notes.count == 1)
        #expect(harness.sent.items.withLock { $0.isEmpty })
        guard case .failure(let title, _) = review.notice else {
            Issue.record("expected a failure notice")
            return
        }
        #expect(title == "Claude is not running")
    }

    @Test("One Claude in the main tabs gets the notes; its tab comes forward and the notes clear")
    func oneClaude() async throws {
        let setup = await reviewedMain()
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let (tab, pane) = try await claudeTab(in: project)
        review.review(project.main)
        addNote(review)
        #expect(review.targetAgent === pane)
        await review.notebook.sendNotes()
        #expect(review.notebook.notes.isEmpty)
        #expect(harness.sent.items.withLock { $0.first?.hasPrefix("# Review comments") == true })
        #expect(harness.sent.panes.withLock { $0 } == [pane.id])
        #expect(project.activeTab === tab)
        #expect(tab.focusedPaneID == pane.id)
    }

    @Test("With several claude panes the one focused last gets the notes")
    func severalClaude() async throws {
        let setup = await reviewedMain()
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let (first, firstPane) = try await claudeTab(in: project)
        let (_, secondPane) = try await claudeTab(in: project)
        let split = try #require(project.tabState.split(.sideBySide, kind: .claude, in: first))
        #expect(await eventually { split.command != nil })
        review.review(project.main)
        // Before any focus: the first claude in tab order.
        #expect(review.targetAgent === firstPane)
        project.tabState.paneFocused(secondPane)
        project.tabState.paneFocused(split)
        addNote(review)
        await review.notebook.sendNotes()
        #expect(harness.sent.panes.withLock { $0 } == [split.id])
        #expect(project.activeTab === first)
        #expect(first.focusedPaneID == split.id)
        project.tabState.paneFocused(secondPane)
        review.review(project.main)
        addNote(review)
        await review.notebook.sendNotes()
        #expect(harness.sent.panes.withLock { $0 } == [split.id, secondPane.id])
    }

    @Test("A claude focused last but exited gives way to the running one")
    func exitedClaude() async throws {
        let setup = await reviewedMain()
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let (_, running) = try await claudeTab(in: project)
        let (_, exited) = try await claudeTab(in: project)
        project.tabState.paneFocused(running)
        project.tabState.paneFocused(exited)
        project.panePrograms.paneExited(exited, code: 1)
        review.review(project.main)
        addNote(review)
        #expect(review.targetAgent === running)
        await review.notebook.sendNotes()
        #expect(harness.sent.panes.withLock { $0 } == [running.id])
    }

    @Test("A workspace's notes still go to the agent of its tab, not to a claude of your branch")
    func workspaceKeepsItsAgent() async throws {
        let setup = await reviewedMain()
        let harness = setup.harness
        let project = setup.project
        let review = setup.review
        let (_, mainPane) = try await claudeTab(in: project)
        let workspace = try #require(project.workspaces.first)
        project.tabState.open(workspace)
        let pane = try #require(project.tabState.tab(for: workspace)?.agentPane)
        #expect(await eventually { pane.command != nil })
        project.tabState.paneFocused(mainPane)
        review.review(workspace)
        addNote(review)
        #expect(review.targetAgent === pane)
        await review.notebook.sendNotes()
        #expect(harness.sent.panes.withLock { $0 } == [pane.id])
    }
}
