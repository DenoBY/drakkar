import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A clock the test moves by hand; the center's own wake never comes, the test ticks instead.
private nonisolated final class HandClock: Sendable {
    private let current = Mutex(ContinuousClock.now)

    var clock: NoticeClock {
        NoticeClock(
            now: { [self] in self.now },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    var now: ContinuousClock.Instant {
        current.withLock { $0 }
    }

    func advance(by duration: Duration) {
        current.withLock { $0 += duration }
    }
}

/// The app state a center reads, set by the test.
private final class FakeDomain: NoticeDomain {
    var noticeProblems: [NoticeProblem] = []
    var gone: Set<String> = []

    func canAct(on content: NoticeContent) -> Bool {
        guard case .message(let message) = content else { return true }
        return !gone.contains(message.title)
    }
}

@MainActor
@Suite("Notice center")
struct NoticeCenterTests {
    private let hand = HandClock()
    private let center: NoticeCenter
    private let window = NoticeWindow.project(UUID())
    private let tab = UUID()
    private let root = URL(filePath: "/tmp/drakkar", directoryHint: .isDirectory)

    init() {
        center = NoticeCenter(clock: hand.clock)
    }

    private var source: NoticeSource {
        NoticeSource(project: root, projectName: "drakkar", tab: tab, tabTitle: "fix-reattach", agent: .claude)
    }

    private func advance(_ seconds: Double) {
        hand.advance(by: .milliseconds(Int(seconds * 1000)))
        center.tick()
    }

    private var stack: [Notice] {
        center.stack(in: window)
    }

    private func titles(_ notices: [Notice]) -> [String] {
        notices.map { notice in
            switch notice.content {
            case .message(let message): message.title
            case .backlog(let backlog): backlog.title
            case .flow(let flows): flows.last?.title ?? ""
            case .copied(let title, _): title
            case .agent(let agent): "\(agent.kind)"
            case .burst: "burst"
            case .project(.removedMerged(let title, _, _)): title
            default: "other"
            }
        }
    }

    /// A message that offers an action, as a Delete's Undo.
    private func undoNotice(_ title: String = "ws-3 deleted") -> NoticeContent {
        .project(.removedMerged(title: title, into: "main", undo: DeleteUndo(batch: UUID(), name: "ws-3")))
    }

    private func message(_ title: String) -> NoticeContent {
        .message(NoticeMessage(.done, title: title))
    }

    private func backlog(_ change: BacklogNotice.Change, _ titles: String..., at tab: UUID? = nil) -> NoticeContent {
        let items = titles.enumerated().map { index, title in
            BacklogNotice.Item(
                task: BacklogTask(number: index + 1, title: title, createdAt: Date()),
                index: change == .deleted ? index : nil
            )
        }
        return .backlog(
            BacklogNotice(
                change: change,
                tabID: tab ?? self.tab,
                projectRoot: root,
                place: "main",
                items: items,
                changedAt: hand.now
            )
        )
    }

    private func flow(_ title: String, line: String, allowing: Bool = false) -> NoticeContent {
        .flow([
            FlowNotice(
                windowID: UUID(),
                agent: .claude,
                title: title,
                detail: "claude in drakkar · main",
                flow: "strict-review",
                line: line,
                allowing: allowing ? FlowLine(id: line, title: "Run tests", kind: .rule(text: "Run tests")) : nil,
                change: UUID()
            )
        ])
    }

    @discardableResult
    private func post(
        _ content: NoticeContent,
        category: NoticeCategory? = .projectChanged,
        from source: NoticeSource? = nil,
        lifetime: NoticeLifetime? = nil
    ) -> UUID {
        center.post(content, category: category, from: source ?? self.source, in: window, lifetime: lifetime)
    }

    // MARK: - Timers and missed

    @Test("A notice with Undo that runs out goes to the history missed")
    func expiredUndoIsMissed() {
        post(undoNotice())
        advance(7.9)
        #expect(stack.count == 1)
        advance(0.2)
        #expect(stack.isEmpty)
        #expect(center.history.count == 1)
        #expect(center.history.first?.isMissed == true)
        #expect(center.missedCount == 1)
    }

    @Test("An error with no place of its own, like a stash a merge left, is missed when it runs out")
    func expiredFailureIsMissed() {
        post(.project(.failure(title: "Uncommitted changes kept in stash 1a2b3c4", detail: "")), category: .gitReview)
        post(.project(.done(title: "Committed", detail: "")), category: .gitReview)
        advance(8.1)
        #expect(stack.isEmpty)
        #expect(center.missedCount == 1)
    }

    @Test("A renamed branch waits for no reaction; one origin refused waits for Retry and is missed without it")
    func renamedBranchIsMissedOnlyWhenOriginRefused() {
        let renamed = BranchRenameResult(
            oldName: "feature/a",
            newName: "feature/b",
            ends: [BranchRenameEnd(project: nil, origin: .renamed, originBranch: "feature/a")]
        )
        var refused = renamed
        refused.ends[0].origin = .failed(message: "Permission to drakkar.git denied.", pushed: false)
        #expect(!NoticeContent.branchRenamed(renamed).awaitsReaction)
        #expect(NoticeContent.branchRenamed(refused).awaitsReaction)
        post(.branchRenamed(renamed), category: .gitReview)
        advance(8.1)
        #expect(stack.isEmpty)
        #expect(center.history.first?.isMissed == false)
        #expect(center.missedCount == 0)
        post(.branchRenamed(refused), category: .gitReview)
        advance(8.1)
        #expect(stack.isEmpty)
        #expect(center.history.first?.isMissed == true)
        #expect(center.missedCount == 1)
    }

    @Test("Copied runs out after three seconds and is never missed")
    func copiedIsNotMissed() {
        post(.copied(title: "Copied the path", detail: "a.swift"), category: nil)
        advance(2.9)
        #expect(stack.count == 1)
        advance(0.2)
        #expect(stack.isEmpty)
        #expect(center.history.count == 1)
        #expect(center.missedCount == 0)
    }

    @Test("A notice closed with × is not missed")
    func closedIsNotMissed() {
        let id = post(undoNotice())
        center.dismiss(id, reason: .closed)
        #expect(stack.isEmpty)
        #expect(center.history.first?.isMissed == false)
        #expect(center.missedCount == 0)
    }

    @Test("A fourth notice pushes the oldest into the history, missed when it waited for a reaction")
    func overflowMissesTheOldest() {
        post(undoNotice("first"))
        post(message("second"))
        post(message("third"))
        post(message("fourth"))
        #expect(titles(stack) == ["second", "third", "fourth"])
        #expect(center.history.count == 1)
        #expect(center.history.first?.isMissed == true)
        #expect(center.missedCount == 1)
    }

    @Test("Work that goes on is never pushed out nor runs out, and its outcome takes its place")
    func whileRunningStaysUntilFinished() {
        let running = post(.message(NoticeMessage(.working, title: "Updating 3 projects…")), lifetime: .whileRunning)
        post(message("a"))
        post(message("b"))
        post(message("c"))
        #expect(titles(stack) == ["Updating 3 projects…", "b", "c"])
        advance(60)
        #expect(titles(stack) == ["Updating 3 projects…"])
        #expect(!center.history.contains { $0.id == running })
        center.finish(running, with: message("Updated 3 projects"))
        #expect(titles(stack) == ["Updated 3 projects"])
        #expect(stack.first?.id == running)
        advance(8.1)
        #expect(stack.isEmpty)
        #expect(titles(center.history.filter { $0.id == running }) == ["Updated 3 projects"])
    }

    @Test("Work that goes on closed with × still brings its outcome to the stack")
    func finishAfterClose() {
        let running = post(.message(NoticeMessage(.working, title: "Running teardown")), lifetime: .whileRunning)
        center.dismiss(running, reason: .closed)
        #expect(center.history.isEmpty)
        center.finish(running, with: message("ws-3 erased"))
        #expect(titles(stack) == ["ws-3 erased"])
    }

    @Test("Work that goes on in a window that closes brings its outcome to the history, not to the closed stack")
    func finishAfterWindowClosed() {
        let running = post(.message(NoticeMessage(.working, title: "Running teardown")), lifetime: .whileRunning)
        center.windowClosed(window)
        center.finish(running, with: message("ws-3 erased"))
        #expect(stack.isEmpty)
        #expect(titles(center.history.filter { $0.id == running }) == ["ws-3 erased"])
    }

    // MARK: - Joining

    @Test("A repeat joins the notice on screen as ×N and starts its timer again")
    func repeatJoins() {
        let first = post(backlog(.added, "Bell button"))
        advance(6)
        let second = post(backlog(.added, "History popover", "OSC 9"))
        #expect(second == first)
        #expect(stack.count == 1)
        #expect(stack.first?.count == 3)
        #expect(titles(stack) == ["Tasks added: 3"])
        advance(7.9)
        #expect(stack.count == 1)
        advance(0.2)
        #expect(stack.isEmpty)
        #expect(center.history.count == 1)
        #expect(center.history.first?.count == 3)
    }

    @Test("A repeat after the notice left starts a new one")
    func repeatAfterLeavingIsNew() {
        let first = post(message("File not found"))
        advance(8.1)
        let second = post(message("File not found"))
        #expect(second != first)
        #expect(stack.first?.count == 1)
    }

    @Test("Repeats of other sources do not join")
    func otherSourceDoesNotJoin() {
        post(message("File not found"))
        post(message("File not found"), from: .app)
        #expect(stack.count == 2)
    }

    @Test("A third kind of an agent's changes folds the two on screen into one burst")
    func burstFolds() {
        post(message("Pushed main"), category: .gitReview, from: .app)
        post(backlog(.added, "Bell button"))
        post(flow("claude added a check", line: "tests"))
        let burst = post(backlog(.done, "History popover"))
        #expect(titles(stack) == ["Pushed main", "burst"])
        #expect(stack.last?.id == burst)
        #expect(stack.last?.count == 3)
        // Later changes of the same source go into it.
        post(flow("claude added a check", line: "lint"))
        #expect(stack.count == 2)
        #expect(stack.last?.count == 4)
        guard case .burst(let folded) = stack.last?.content else {
            Issue.record("No burst")
            return
        }
        #expect(folded.members.count == 3)
        // Each change goes to the history as its own row.
        center.dismiss(burst, reason: .expired)
        #expect(center.history.count == 3)
        #expect(center.missedCount == 3)
    }

    @Test("An agent's state replaces its previous one in the tab, without ×N")
    func agentStateReplaces() {
        let asks = AgentStateNotice(kind: .needsYou, place: "drakkar · fix-reattach", body: "Asks to run")
        let done = AgentStateNotice(kind: .finished, place: "drakkar · fix-reattach", body: "Done")
        post(.agent(asks), category: .needsYou)
        post(.agent(done), category: .finished)
        #expect(titles(stack) == ["finished"])
        #expect(stack.first?.count == 1)
        #expect(center.history.count == 1)
        #expect(center.missedCount == 0)
    }

    @Test("Copied replaces the previous Copied")
    func copiedReplaces() {
        post(.copied(title: "Copied the path", detail: "a"), category: nil, from: .app)
        post(.copied(title: "Copied the hash", detail: "b"), category: nil)
        #expect(titles(stack) == ["Copied the hash"])
    }

    // MARK: - Allow

    @Test("Notices with Allow never join, and a newer one about the line takes Allow off the older")
    func allowIsNotJoined() {
        let first = post(flow("claude added a check", line: "tests", allowing: true))
        center.dismiss(first, reason: .closed)
        post(flow("claude added a check", line: "tests", allowing: true))
        post(flow("claude added a check", line: "tests", allowing: true))
        #expect(stack.count == 2)
        let line = FlowLineKey(flow: "strict-review", line: "tests")
        #expect(stack.map { $0.content.offersAllow(of: line) } == [false, true])
        #expect(center.history.first?.content.offersAllow(of: line) == false)
    }

    // MARK: - Hold

    @Test("The cursor over the stack holds its timers, and leaving gives each at least two seconds")
    func holdAndRelease() {
        post(message("a"))
        advance(7)
        center.hold(window)
        advance(30)
        #expect(stack.count == 1)
        post(message("b"))
        advance(30)
        #expect(stack.count == 2)
        center.release(window)
        advance(1.9)
        #expect(stack.count == 2)
        advance(0.2)
        #expect(titles(stack) == ["b"])
        advance(6)
        #expect(stack.isEmpty)
    }

    // MARK: - Tabs

    @Test("Opening a tab takes off its missed notices but the Undo of a backlog delete")
    func tabSeenClearsMissed() {
        post(.agent(AgentStateNotice(kind: .needsYou, place: "drakkar", body: "Asks you")), category: .needsYou)
        post(backlog(.deleted, "Old task"))
        let other = NoticeSource(project: root, tab: UUID())
        post(undoNotice(), from: other)
        advance(8.1)
        #expect(center.missedCount == 3)
        center.tabSeen(tab)
        #expect(center.missedCount == 2)
        let missed = center.history.filter(\.isMissed)
        #expect(missed.count == 2)
        #expect(missed.contains { $0.content.isBacklogDeletion })
    }

    @Test("Opening a tab takes its agent's state off the stack but the Undo of a backlog delete")
    func tabSeenClearsStack() {
        post(.agent(AgentStateNotice(kind: .finished, place: "drakkar", body: "Done")), category: .finished)
        post(backlog(.deleted, "Old task"))
        center.tabSeen(tab)
        #expect(stack.count == 1)
        #expect(stack.first?.content.isBacklogDeletion == true)
        #expect(center.missedCount == 0)
    }

    @Test("The user's delete of several tasks says how many and names them; of one, it only names it")
    func tasksDeletedWords() {
        let items = ["First", "Second", "Third"].enumerated().map { index, title in
            BacklogNotice.Item(task: BacklogTask(number: index + 1, title: title, createdAt: Date()), index: index)
        }
        let several = NoticeContent.tasksDeleted(items)
        #expect(several.bannerWords.title == "Tasks deleted: 3")
        #expect(several.bannerWords.detail == "First, Second, Third")
        #expect(several.isBacklogDeletion)
        let one = NoticeContent.tasksDeleted(Array(items.prefix(1)))
        #expect(one.bannerWords.title == "Task deleted")
        #expect(one.bannerWords.detail == "First")
    }

    // MARK: - History

    @Test("Undo in the history works for two minutes, then no longer")
    func undoLastsTwoMinutes() {
        let id = post(undoNotice())
        center.dismiss(id, reason: .closed)
        guard let row = center.notice(id) else {
            Issue.record("No history row")
            return
        }
        #expect(center.actionsLive(row))
        advance(119)
        #expect(center.actionTimeLeft(row) == .seconds(1))
        advance(1.1)
        #expect(!center.actionsLive(row))
        #expect(center.actionTimeLeft(row) == nil)
    }

    @Test("Undo in the history lasts no longer than the thing it acts on")
    func undoLastsNoLongerThanDomain() {
        let id = center.post(
            undoNotice(),
            category: .projectChanged,
            from: source,
            in: window,
            actionsLastUntil: hand.now + .seconds(30)
        )
        advance(8.1)
        guard let row = center.notice(id) else {
            Issue.record("No history row")
            return
        }
        advance(21)
        #expect(center.actionsLive(row))
        advance(1)
        #expect(!center.actionsLive(row))
    }

    @Test("An Undo from the history marks the row Undone and takes it off the missed count")
    func undoFromHistory() {
        let id = post(undoNotice())
        advance(8.1)
        #expect(center.missedCount == 1)
        center.acted(on: id, undone: true)
        let row = center.notice(id)
        #expect(row?.isUndone == true)
        #expect(row.map { center.actionsLive($0) } == false)
        #expect(center.missedCount == 0)
    }

    @Test("Actions stay live while work an action started runs and after it failed; spent once it went through")
    func actionWork() {
        let id = post(undoNotice())
        advance(8.1)
        center.setActionWork(.running, of: id)
        #expect(center.notice(id)?.actionWork == .running)
        #expect(center.notice(id).map { center.actionsLive($0) } == true)
        center.setActionWork(nil, of: id)
        #expect(center.notice(id).map { center.actionsLive($0) } == true)
        center.setActionWork(.done, of: id)
        #expect(center.notice(id).map { center.actionsLive($0) } == false)
    }

    @Test("Actions end once the thing they act on is gone")
    func actionsFollowTheDomain() {
        let domain = FakeDomain()
        center.domain = domain
        post(.message(NoticeMessage(.done, title: "kept")))
        let row = stack[0]
        #expect(center.actionsLive(row))
        domain.gone = ["kept"]
        #expect(!center.actionsLive(row))
    }

    @Test("Opening the history zeroes the count; closing it takes the rings off")
    func openAndCloseHistory() {
        post(undoNotice())
        advance(8.1)
        center.openHistory()
        #expect(center.missedCount == 0)
        #expect(center.history.first?.isMissed == true)
        center.closeHistory()
        #expect(center.history.first?.isMissed == false)
    }

    @Test("With In window off a notice goes straight to the history, missed")
    func inWindowOffGoesToHistory() {
        center.settings[.projectChanged].inWindow = false
        post(undoNotice())
        #expect(stack.isEmpty)
        #expect(center.history.first?.isMissed == true)
        #expect(center.missedCount == 1)
    }

    @Test("A notice of what the user sees goes to the history, not missed")
    func seenGoesToHistory() {
        center.post(.terminal(title: "Build done", body: ""), category: .terminal, from: source, in: window, seen: true)
        #expect(stack.isEmpty)
        #expect(center.history.count == 1)
        #expect(center.missedCount == 0)
    }

    @Test("The history keeps the newest 200 rows")
    func historyCap() {
        for index in 0..<205 {
            let id = post(message("n\(index)"), from: NoticeSource(tab: UUID()))
            center.dismiss(id, reason: .closed)
        }
        #expect(center.history.count == NoticeCenter.historyLimit)
        #expect(titles([center.history[0]]) == ["n204"])
        #expect(titles([center.history[199]]) == ["n5"])
    }

    // MARK: - Effects and problems

    @Test("A new notice plays its category's sound once; a joined repeat plays nothing")
    func soundOnce() {
        var effects: [NoticeEffect] = []
        center.onEffect = { effects.append($0) }
        center.settings[.projectChanged].sound = .system("Glass")
        post(backlog(.added, "a"))
        post(backlog(.added, "b"))
        #expect(effects == [.sound(.system("Glass"))])
    }

    @Test("In the background a notice goes to macOS and the history, not the stack")
    func backgroundPostsBanner() {
        var effects: [NoticeEffect] = []
        center.onEffect = { effects.append($0) }
        center.isAppActive = false
        let asks = AgentStateNotice(kind: .needsYou, place: "drakkar", body: "Asks you")
        let id = post(.agent(asks), category: .needsYou)
        #expect(stack.isEmpty)
        #expect(center.missedCount == 1)
        guard case .banner(let notice, let sound) = effects.first else {
            Issue.record("No banner")
            return
        }
        #expect(notice.id == id)
        #expect(sound == .system("Glass"))
    }

    @Test("Problems come from the app's state and go once solved")
    func problemsFollowState() {
        let domain = FakeDomain()
        center.domain = domain
        #expect(center.problems.isEmpty)
        domain.noticeProblems = [.hookServerLost(agent: .claude)]
        #expect(center.problems.map(\.id) == ["hook-server"])
        domain.noticeProblems = []
        #expect(center.problems.isEmpty)
    }
}
