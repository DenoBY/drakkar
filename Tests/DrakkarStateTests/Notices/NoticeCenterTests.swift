import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The app state a center reads, set by the test.
private final class FakeDomain: NoticeDomain {
    var noticeProblems: [NoticeProblem] = []
    var hasDevices = false
    var gone: Set<String> = []
    private(set) var effects: [NoticeEffect] = []

    func canAct(on content: NoticeContent) -> Bool {
        guard case .message(let message) = content else { return true }
        return !gone.contains(message.title)
    }

    func perform(_ effect: NoticeEffect) {
        effects.append(effect)
    }

    func answered(_ notice: UUID) {}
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
    private func undoNotice() -> NoticeContent {
        .project(.removedMerged(title: "ws-3 deleted", into: "main", undo: DeleteUndo(batch: UUID(), name: "ws-3")))
    }

    private func waiting() -> NoticeContent {
        .terminal(title: "Build done", body: "")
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

    private func flow(_ title: String, line: String) -> NoticeContent {
        .flow([
            FlowNotice(
                windowID: UUID(),
                agent: .claude,
                title: title,
                detail: "Claude in drakkar · main",
                flow: "strict-review",
                line: line,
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

    @Test("A delete not of the user whose Undo runs out goes to the history missed")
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

    @Test("What the user removed goes to the history read, its Undo live; an agent's or a partial one is missed")
    func removalByUserIsNotMissed() {
        let undo = DeleteUndo(batch: UUID(), name: "ws-3")
        func deleted(_ kind: DeletedKind) -> NoticeContent {
            .review(.deleted(title: "ws-3 deleted", detail: "", kind: kind, output: nil, undo: undo))
        }
        func cleaned(isPartial: Bool) -> NoticeContent {
            .project(.removedCopies(title: "Deleted 2", detail: nil, isPartial: isPartial, undo: undo))
        }
        func disconnected(byAgent: Bool) -> NoticeContent {
            .automation(.connectionDeleted(name: "db", stopped: [], byAgent: byAgent))
        }
        let task = BacklogTask(number: 1, title: "Old task", createdAt: Date())
        let removals: [NoticeContent] = [
            deleted(.byUser), cleaned(isPartial: false), .tasksDeleted([BacklogNotice.Item(task: task, index: 0)]),
            .automation(.archived(item: UUID(), title: "Logs", clearsAnswer: false)),
            disconnected(byAgent: false),
        ]
        for removal in removals {
            let id = post(removal)
            advance(8.1)
            #expect(stack.isEmpty)
            #expect(center.notice(id)?.isMissed == false)
            #expect(center.notice(id).map { center.actionsLive($0) } == true)
        }
        #expect(center.missedCount == 0)
        let waits =
            [DeletedKind.byAgent, .partial, .teardownFailed, .notRestored].map(deleted)
            + [cleaned(isPartial: true), disconnected(byAgent: true), undoNotice()]
        for (index, waiting) in waits.enumerated() {
            post(waiting)
            advance(8.1)
            #expect(center.missedCount == index + 1)
        }
    }

    @Test("Deleted branches are read only when git refused none and some went")
    func deletedBranches() {
        let refs = ["a", "b"].map { name in
            BranchRef(name: name, fullName: "refs/heads/\(name)", kind: .local, target: "a1", isCurrent: false)
        }
        let source = BranchSource(
            refs: refs,
            remotes: [],
            merged: MergedBranches(intoHead: ["a", "b"], intoUpstream: [:]),
            holders: [:]
        )
        let keys = refs.map { BranchKey(project: "shop", ref: $0.fullName) }
        let plan = BranchDeletionPlan.make(Set(keys), sources: ["shop": source], order: ["shop"])
        let refused = BranchDeletionResult.Failure(item: plan.going[1], message: "protected branch")
        let gone = BranchDeletionUndo.Branch(key: keys[0], name: "a", target: "a1", isFavourite: false)
        let undo = BranchDeletionUndo(branches: [gone])
        let whole = BranchDeletionResult(plan: plan, deleted: plan.going, failures: [], undo: undo)
        let partial = BranchDeletionResult(plan: plan, deleted: [plan.going[0]], failures: [refused], undo: undo)
        let none = BranchDeletionResult(plan: plan, deleted: [], failures: [])
        let notices = [whole, partial, none].map(NoticeContent.branchesDeleted)
        #expect(notices.map(\.isRemovalByUser) == [true, false, false])
        #expect(notices.map(\.awaitsReaction) == [false, true, false])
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
        let id = post(waiting())
        center.dismiss(id, reason: .closed)
        #expect(stack.isEmpty)
        #expect(center.history.first?.isMissed == false)
        #expect(center.missedCount == 0)
    }

    @Test("A fourth notice pushes the oldest into the history, missed when it waited for a reaction")
    func overflowMissesTheOldest() {
        post(waiting())
        post(message("second"))
        post(message("third"))
        post(message("fourth"))
        #expect(titles(stack) == ["second", "third", "fourth"])
        #expect(center.history.count == 1)
        #expect(center.history.first?.isMissed == true)
        #expect(center.missedCount == 1)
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

    @Test("Each new version of one automation joins its notice as ×N; another automation's stands apart")
    func automationChangesJoin() {
        let morning = UUID()
        let changed = { (id: UUID, name: String) in NoticeContent.automation(.changed(automation: id, name: name)) }
        let first = post(changed(morning, "Morning logs"), category: .needsYou, from: .app)
        let second = post(changed(morning, "Morning logs"), category: .needsYou, from: .app)
        post(changed(UUID(), "Nightly build"), category: .needsYou, from: .app)
        #expect(second == first)
        #expect(stack.map(\.count) == [2, 1])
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
        let asks = AgentStateNotice(
            kind: .needsYou,
            agent: .claude,
            place: "drakkar · fix-reattach",
            body: "Asks to run"
        )
        let done = AgentStateNotice(kind: .finished, agent: .claude, place: "drakkar · fix-reattach", body: "Done")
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

    @Test("An agent's requests never join; a newer one about the same thing takes the older one's place")
    func requestsAreNotJoined() {
        func request(_ line: String) -> AgentRequestNotice {
            AgentRequestNotice(
                id: UUID(),
                subject: .flowLine(FlowLineRef(flow: "strict-review", line: line)),
                agent: .claude,
                title: "Claude wants to add a check",
                place: "Claude in drakkar · main"
            )
        }
        let last = request("tests")
        let other = request("lint")
        post(.agentRequest(request("tests")))
        post(.agentRequest(other))
        post(.agentRequest(last))
        #expect(stack.map(\.content) == [.agentRequest(other), .agentRequest(last)])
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
        post(
            .agent(AgentStateNotice(kind: .needsYou, agent: .claude, place: "drakkar", body: "Asks you")),
            category: .needsYou
        )
        post(backlog(.deleted, "Old task"))
        let other = NoticeSource(project: root, tab: UUID())
        post(waiting(), from: other)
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
        post(
            .agent(AgentStateNotice(kind: .finished, agent: .claude, place: "drakkar", body: "Done")),
            category: .finished
        )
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
        #expect(several.words(from: .app) == NoticeWords("Tasks deleted: 3", "First, Second, Third"))
        let one = NoticeContent.tasksDeleted(Array(items.prefix(1)))
        #expect(one.words(from: .app) == NoticeWords("Task deleted", "First"))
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
        let id = post(backlog(.deleted, "Old task"))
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
        post(waiting())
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
        post(waiting())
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
        let domain = FakeDomain()
        center.domain = domain
        center.settings[.projectChanged].sound = .system("Glass")
        post(backlog(.added, "a"))
        post(backlog(.added, "b"))
        #expect(domain.effects == [.sound(.system("Glass"))])
    }

    @Test("In the background a notice goes to macOS and the history, not the stack")
    func backgroundPostsBanner() {
        let domain = FakeDomain()
        center.domain = domain
        center.isAppActive = false
        let asks = AgentStateNotice(kind: .needsYou, agent: .claude, place: "drakkar", body: "Asks you")
        let id = post(.agent(asks), category: .needsYou)
        #expect(stack.isEmpty)
        #expect(center.missedCount == 1)
        guard case .banner(let notice, let sound) = domain.effects.first else {
            Issue.record("No banner")
            return
        }
        #expect(notice.id == id)
        #expect(sound == NoticeCategorySettings.defaults(of: .needsYou).sound)
    }

    @Test("Muted, a notice shows and its banner goes out without a sound; the sound is back once unmuted")
    func muted() {
        let domain = FakeDomain()
        center.domain = domain
        center.settings[.projectChanged].sound = .system("Glass")
        center.toggleMute()
        post(backlog(.added, "a"))
        #expect(stack.count == 1)
        #expect(domain.effects.isEmpty)
        center.isAppActive = false
        let asks = AgentStateNotice(kind: .needsYou, agent: .claude, place: "drakkar", body: "Asks you")
        post(.agent(asks), category: .needsYou)
        guard case .banner(_, let sound) = domain.effects.first else {
            Issue.record("No banner")
            return
        }
        #expect(sound == NotificationSound.none)
        center.toggleMute()
        center.settings[.terminal].sound = .system("Glass")
        center.ringBell()
        #expect(domain.effects.last == .sound(.system("Glass")))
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
