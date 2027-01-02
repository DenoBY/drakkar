import AppKit
import DrakkarModel
import DrakkarState
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Agent worktrees group row")
struct WorktreeGroupRowTests {
    @Test("Clean up stands beside the whole count only when some copies hold nothing")
    func cleanUp() throws {
        for (clean, isOffered) in [(0, false), (2, true)] {
            let row = WorktreeGroupRow()
            row.show(count: 3, isOpen: false, clean: clean)
            let button = try #require(row.subviews.compactMap { $0 as? ChromeButton }.first)
            #expect(button.isHidden != isOffered)
            #expect(row.subviews.compactMap { ($0 as? TextLabel)?.stringValue } == ["3 agent worktrees"])
        }
    }

    private struct ShownState {
        var spoken: String
        var dot: StatusDotView
        var texts: [String]
    }

    @Test("A copy's row tells whether an agent works there by its dot alone, its counts beside it either way")
    func workingOrNot() throws {
        func row(_ state: AgentCopyState) throws -> ShownState {
            let view = CopyStateView()
            view.show(CopyStateDisplay(state, additions: 458, deletions: 130))
            let shown = view.subviews.filter { !$0.isHidden }
            let dot = try #require(shown.compactMap { $0 as? StatusDotView }.first)
            let texts = shown.compactMap { ($0 as? TextLabel)?.stringValue }.filter { !$0.isEmpty }
            return ShownState(spoken: view.spokenWord, dot: dot, texts: texts)
        }
        let working = try row(.working)
        #expect(working.spoken == "+458 −130  working" && working.dot.style == .working)
        #expect(working.texts == ["+458", "−130"])
        for state in [AgentCopyState.abandoned, .noAgentRunning, .unmerged(additions: 458, deletions: 130)] {
            let idle = try row(state)
            #expect(idle.spoken == "+458 −130  idle" && idle.dot.style == .idle, "\(state)")
            #expect(idle.dot.ringColor == Theme.Color.statusIdle && idle.texts == ["+458", "−130"], "\(state)")
        }
        for state in [AgentCopyState.merged, .clean] {
            let empty = try row(state)
            #expect(empty.spoken == "idle" && empty.dot.style == .idle && empty.texts.isEmpty, "\(state)")
        }
    }

    @Test("The tooltip of a copy's dot says what the copy holds")
    func hints() {
        func hint(_ state: AgentCopyState, _ work: CopyWork = CopyWork(uncommitted: 1)) -> String? {
            CopyStateDisplay.hint(state, work: work, parent: "main")
        }
        #expect(hint(.working) == nil)
        #expect(hint(.abandoned) == "Holds work not merged into main")
        #expect(
            hint(.noAgentRunning, CopyWork(agentFileEdits: .files(["a", "b"]))) == "2 synced files not carried to main"
        )
        #expect(hint(.merged) == "Its changes are already in main")
        #expect(hint(.clean) == "Nothing to merge")
    }
}

@MainActor
@Suite("Agent worktree rows to VoiceOver")
struct AgentWorktreeRowAccessibilityTests {
    @Test("The group row is a button named by its count that opens and closes the copies")
    func groupRow() {
        let row = WorktreeGroupRow()
        row.show(count: 1, isOpen: false, clean: 0)
        var toggles = 0
        row.onToggle = { toggles += 1 }
        #expect(row.isAccessibilityElement())
        #expect(row.accessibilityRole() == .button)
        #expect(row.accessibilityLabel() == "1 agent worktree")
        #expect(!row.isAccessibilityExpanded())
        #expect(row.accessibilityPerformPress())
        #expect(toggles == 1)
        row.show(count: 1, isOpen: true, clean: 0)
        #expect(row.isAccessibilityExpanded())
        row.show(count: 3, isOpen: false, clean: 2)
        #expect(row.accessibilityLabel() == "3 agent worktrees, 2 clean")
    }

    @Test("A copy row is a button named as it reads that opens it as a click does")
    func copyRow() {
        let row = AgentCopyRow()
        row.show(name: "agent-a1b2c3d", state: .idle(additions: 5, deletions: 0), hint: "")
        var opened = 0
        row.onOpen = { opened += 1 }
        #expect(row.accessibilityRole() == .button)
        #expect(row.accessibilityLabel() == "agent-a1b2c3d")
        #expect(row.accessibilityValue() as? String == "+5  idle")
        #expect(row.accessibilityPerformPress())
        #expect(opened == 1)
    }
}

@MainActor
@Suite("Clean up's copies with work that stay")
struct CleanCopiesStayingTests {
    private func words(_ additions: Int, _ deletions: Int, uncommitted: Int = 0, commits: Int = 0, agentFiles: Int?)
        -> String
    {
        let reason = StayingCopy.Reason.work(
            additions: additions,
            deletions: deletions,
            uncommitted: uncommitted,
            commits: commits,
            agentFiles: agentFiles.map { count in .files((0..<count).map { "f\($0)" }) } ?? .unreadable
        )
        return CleanCopiesDialog.counts(of: reason).map(\.0).joined(separator: " ")
    }

    @Test("A copy kept by agent files reads 2 agent files; after code, · 2 agent files; without them as before")
    func agentFiles() {
        #expect(words(0, 0, agentFiles: 2) == "2 synced files")
        #expect(words(0, 0, agentFiles: 1) == "1 synced file")
        #expect(words(5, 1, agentFiles: 2) == "+5 −1 · 2 synced files")
        #expect(words(0, 0, uncommitted: 3, agentFiles: 1) == "3 files · 1 synced file")
        #expect(words(5, 1, agentFiles: 0) == "+5 −1")
        #expect(words(0, 0, commits: 1, agentFiles: 0) == "1 commit")
        #expect(words(0, 0, agentFiles: 0) == "")
        #expect(words(0, 0, agentFiles: nil) == "synced files could not be read")
        #expect(words(5, 1, agentFiles: nil) == "+5 −1 · synced files could not be read")
    }
}
