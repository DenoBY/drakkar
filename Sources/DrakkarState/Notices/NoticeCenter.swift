import DrakkarCore
import DrakkarServices
import Foundation
import Observation

/// Every notification of Drakkar: the stack of each window, the history behind the bell, and the missed
/// count on it.
///
/// A notice goes where its category's settings say: the window's stack while Drakkar is in front, a macOS
/// banner while it is not, and the history always. In the stack it lasts its ``NoticeLifetime``, joins
/// later events of the same kind from the same source (×N), folds a third kind of the same agent's
/// changes into a burst, and a window keeps at most ``maxPerWindow``. One that leaves without the
/// reaction it waited for counts as missed until the history is opened.
@Observable
package final class NoticeCenter {
    /// The notices in each window's stack, oldest first: the newest is drawn at the bottom.
    package private(set) var stacks: [NoticeWindow: [Notice]] = [:]
    /// The notices that left the stacks, or were never shown, newest first.
    package private(set) var history: [Notice] = []
    /// True while the history popover is open.
    package private(set) var isHistoryOpen = false

    /// The user's notification settings; the app keeps them current.
    @ObservationIgnored package var settings = NotificationSettings()
    /// Whether Drakkar is the active app; the app keeps it current.
    ///
    /// In the background notices go to macOS instead of the stacks.
    @ObservationIgnored package var isAppActive = true
    /// The app state that knows the unsolved problems and what actions still act on.
    @ObservationIgnored package weak var domain: (any NoticeDomain)?
    /// Gets the sounds to play and the banners to post.
    @ObservationIgnored package var onEffect: ((NoticeEffect) -> Void)?
    /// Gets each notice the user answered: closed, acted on, or saw its tab, in the stack or the history.
    @ObservationIgnored package var onAnswered: ((UUID) -> Void)?

    /// How a notice in a stack waits for its end.
    private enum Countdown {
        case running(until: ContinuousClock.Instant)
        /// The stack is held under the cursor with this much left.
        case paused(left: Duration)
    }

    /// A ``NoticeLifetime/whileRunning`` notice, kept until its outcome comes even when it is not shown.
    private struct Running {
        var notice: Notice
        var window: NoticeWindow?
    }

    /// The time the timers go by; tests set a clock they move by hand.
    @ObservationIgnored var clock: NoticeClock
    @ObservationIgnored private var timers: [UUID: Countdown] = [:]
    @ObservationIgnored private var held: Set<NoticeWindow> = []
    @ObservationIgnored private var running: [UUID: Running] = [:]
    @ObservationIgnored private var wake: Task<Void, Never>?
    /// When the terminal bell last played its sound.
    @ObservationIgnored private var lastBell: ContinuousClock.Instant?

    /// How many notices a window's stack shows.
    package static let maxPerWindow = 3
    /// How many rows the history keeps.
    package static let historyLimit = 200
    /// The least time a notice has left when the cursor leaves the stack.
    package static let leastAfterHold = Duration.seconds(2)
    /// How soon after the last one a repeat that goes straight to the history joins its row: as long as the
    /// stack would show it.
    package static let repeatWindow = Duration.seconds(8)
    /// How soon after the last one the terminal bell may sound again: a program that rings in a burst plays
    /// one sound.
    package static let bellPause = Duration.seconds(1)

    /// Creates a center whose timers go by `clock`.
    package init(clock: NoticeClock = .continuous) {
        self.clock = clock
    }

    // MARK: - Reading

    /// The current instant of the center's clock, which deadlines given to ``post(_:category:from:in:lifetime:actionsLastUntil:seen:)``
    /// go by.
    package var now: ContinuousClock.Instant {
        clock.now()
    }

    /// The notices `window` shows, oldest first.
    package func stack(in window: NoticeWindow) -> [Notice] {
        stacks[window] ?? []
    }

    /// How many notices went without the reaction they waited for since the history was last opened.
    package var missedCount: Int {
        history.count { $0.countsAsMissed }
    }

    /// The problems unsolved now: they turn the bell red and are pinned on top of the history.
    package var problems: [NoticeProblem] {
        domain?.noticeProblems ?? []
    }

    /// The notice `id` in a stack or the history.
    package func notice(_ id: UUID) -> Notice? {
        stacks.values.lazy.compactMap { $0.first { $0.id == id } }.first ?? history.first { $0.id == id }
    }

    /// The notice in a stack, else the newest in the history, whose content matches `matches`.
    package func firstNotice(where matches: (NoticeContent) -> Bool) -> Notice? {
        for stack in stacks.values {
            if let notice = stack.first(where: { matches($0.content) }) { return notice }
        }
        return history.first { matches($0.content) }
    }

    /// Returns true while the actions of `notice` can run: in the stack, or in the history until
    /// ``Notice/actionsUntil``, and never after an Undo, after work an action started went through, or once the
    /// thing they act on is gone.
    package func actionsLive(_ notice: Notice) -> Bool {
        guard !notice.isUndone, notice.actionWork != .done, domain?.canAct(on: notice.content) != false else {
            return false
        }
        let now = clock.now()
        guard let until = notice.leftAt == nil ? notice.domainDeadline : notice.actionsUntil else {
            return notice.leftAt == nil
        }
        return now < until
    }

    /// Returns how long Undo and Retry of a history row still work; `nil` for a notice in the stack and
    /// once they no longer work.
    package func actionTimeLeft(_ notice: Notice) -> Duration? {
        guard notice.leftAt != nil, actionsLive(notice), let until = notice.actionsUntil else { return nil }
        return until - clock.now()
    }

    // MARK: - Posting

    /// Takes a notice: into the stack of `window`, a macOS banner, or straight into the history.
    ///
    /// Plays its category's sound once when it shows as a new notice; an event joined to one on screen
    /// plays nothing.
    ///
    /// - Parameters:
    ///   - content: What it tells.
    ///   - category: Its switches in Settings; `nil` for a reply to the user's own action, which always
    ///     shows in the window.
    ///   - source: Where it comes from; events of one source join.
    ///   - window: The window that shows it: the source's, or the key one; `nil` for the history only.
    ///   - lifetime: How long it stays; `nil` for its kind's own.
    ///   - domainDeadline: When the thing its actions act on goes, such as a deleted task's Undo.
    ///   - seen: True when the user sees what it tells already: it goes to the history, not missed.
    /// - Returns: The notice that shows it: a new one, the one it joined, or the burst it folded into.
    @discardableResult
    package func post(
        _ content: NoticeContent,
        category: NoticeCategory?,
        from source: NoticeSource = .app,
        in window: NoticeWindow?,
        lifetime: NoticeLifetime? = nil,
        actionsLastUntil domainDeadline: ContinuousClock.Instant? = nil,
        seen: Bool = false
    ) -> UUID {
        let now = clock.now()
        var notice = Notice(
            id: UUID(),
            category: category,
            source: source,
            content: content,
            count: content.weight,
            postedAt: now,
            updatedAt: now,
            lifetime: lifetime ?? content.defaultLifetime
        )
        notice.domainDeadline = domainDeadline
        return take(notice, in: window, seen: seen, at: now)
    }

    private func take(_ notice: Notice, in window: NoticeWindow?, seen: Bool, at now: ContinuousClock.Instant) -> UUID {
        if let line = notice.content.flowLine { withdrawAllow(of: line) }
        let shown = settings(of: notice.category)
        if notice.lifetime == .whileRunning { running[notice.id] = Running(notice: notice, window: window) }
        if isAppActive, shown.inWindow, !seen, let window {
            let placed = place(notice, in: window, at: now)
            if placed.isNew, shown.sound != .none { onEffect?(.sound(shown.sound)) }
            reschedule()
            return placed.id
        }
        // Work that goes on shows nowhere else: its outcome comes with `finish`.
        guard notice.lifetime != .whileRunning else { return notice.id }
        // A program that notifies in a loop gets one banner and one sound, not one each time.
        if let index = recentRow(repeating: notice, at: now) {
            return joinRow(at: index, with: notice, unanswered: !seen, at: now)
        }
        if !isAppActive, shown.macOS, !seen { onEffect?(.banner(notice, sound: shown.sound)) }
        file(notice, unanswered: !seen, at: now)
        return notice.id
    }

    /// Plays the terminal category's sound for a program ringing the terminal bell: nothing with None or with the
    /// category shown nowhere, and once in ``bellPause``.
    package func ringBell() {
        let sound = settings[.terminal].sound
        guard sound != .none, settings.isShown(.terminal) else { return }
        let now = clock.now()
        if let lastBell, now - lastBell < Self.bellPause { return }
        lastBell = now
        onEffect?(.sound(sound))
    }

    /// The settings of `category`; a reply to the user's own action always shows in the window, silent.
    private func settings(of category: NoticeCategory?) -> NoticeCategorySettings {
        category.map { settings[$0] } ?? NoticeCategorySettings(inWindow: true, macOS: false, sound: .none)
    }

    /// Changes what a ``NoticeLifetime/whileRunning`` notice tells while its work goes on.
    package func update(_ id: UUID, with content: NoticeContent) {
        running[id]?.notice.content = content
        guard let (window, index) = locate(id) else { return }
        stacks[window]?[index].content = content
    }

    /// Replaces a ``NoticeLifetime/whileRunning`` notice with the outcome of its work, which lasts its own
    /// lifetime and goes to the history; shown anew when the running one is no longer on screen.
    ///
    /// - Parameters:
    ///   - id: The running notice.
    ///   - content: The outcome.
    ///   - domainDeadline: When the thing the outcome's actions act on goes.
    package func finish(
        _ id: UUID,
        with content: NoticeContent,
        actionsLastUntil domainDeadline: ContinuousClock.Instant? = nil
    ) {
        guard let started = running.removeValue(forKey: id) else { return }
        let now = clock.now()
        guard let (window, index) = locate(id) else {
            var outcome = started.notice
            outcome.content = content
            outcome.count = content.weight
            outcome.updatedAt = now
            outcome.lifetime = content.defaultLifetime
            outcome.domainDeadline = domainDeadline
            _ = take(outcome, in: started.window, seen: false, at: now)
            return
        }
        stacks[window]?[index].content = content
        stacks[window]?[index].count = content.weight
        stacks[window]?[index].updatedAt = now
        stacks[window]?[index].lifetime = content.defaultLifetime
        stacks[window]?[index].domainDeadline = domainDeadline
        startTimer(of: stack(in: window)[index], in: window, at: now)
        reschedule()
    }

    // MARK: - The stack

    /// Puts `notice` in the stack of `window`: in place of the one it replaces, joined to one of the same
    /// kind, folded into its source's burst, or on its own at the bottom.
    ///
    /// - Returns: The notice that shows it, and whether that one is new on screen.
    private func place(_ notice: Notice, in window: NoticeWindow, at now: ContinuousClock.Instant) -> (
        id: UUID, isNew: Bool
    ) {
        if let replacement = notice.content.replacement { replace(replacement, for: notice) }
        let content = notice.content
        let ownKey = notice.source.key
        var stack = stack(in: window)
        let joinable = { (other: Notice) in
            other.source.key == ownKey && other.lifetime != .whileRunning && notice.lifetime != .whileRunning
        }
        if let kind = content.joinKind,
            let index = stack.firstIndex(where: { joinable($0) && $0.content.joinKind == kind })
        {
            stack[index] = joined(stack[index], with: notice, at: now)
            stacks[window] = stack
            startTimer(of: stack[index], in: window, at: now)
            return (stack[index].id, false)
        }
        if content.joinsBurst {
            if let index = stack.firstIndex(where: { other in
                guard joinable(other), case .burst = other.content else { return false }
                return true
            }) {
                stack[index] = absorbed(notice, into: stack[index], at: now)
                stacks[window] = stack
                startTimer(of: stack[index], in: window, at: now)
                return (stack[index].id, false)
            }
            let own = stack.filter { joinable($0) && $0.content.joinsBurst }
            if own.count >= 2 {
                for member in own { timers[member.id] = nil }
                stack.removeAll { member in own.contains { $0.id == member.id } }
                let burst = burst(of: own + [notice], at: now)
                stack.append(burst)
                stacks[window] = stack
                startTimer(of: burst, in: window, at: now)
                return (burst.id, true)
            }
        }
        stack.append(notice)
        stacks[window] = stack
        startTimer(of: notice, in: window, at: now)
        overflow(window, at: now)
        return (notice.id, true)
    }

    /// `notice` with a later event of the same kind joined in: ×N grows, the data add up, the timer starts
    /// again.
    private func joined(_ notice: Notice, with later: Notice, at now: ContinuousClock.Instant) -> Notice {
        var joined = notice
        joined.content = notice.content.joining(later.content)
        joined.count += later.count
        joined.updatedAt = now
        joined.domainDeadline = [notice.domainDeadline, later.domainDeadline].compactMap(\.self).min()
        return joined
    }

    /// A burst with `notice` folded in: joined to its member of the same kind, else a member of its own.
    private func absorbed(_ notice: Notice, into burst: Notice, at now: ContinuousClock.Instant) -> Notice {
        guard case .burst(var members) = burst.content else { return burst }
        if let kind = notice.content.joinKind,
            let index = members.members.firstIndex(where: { $0.content.joinKind == kind })
        {
            members.members[index] = joined(members.members[index], with: notice, at: now)
        } else {
            members.members.append(notice)
        }
        var absorbed = burst
        absorbed.content = .burst(members)
        absorbed.count = absorbed.content.weight
        absorbed.updatedAt = now
        return absorbed
    }

    /// One notice for `members`, the changes of one source.
    private func burst(of members: [Notice], at now: ContinuousClock.Instant) -> Notice {
        let content = NoticeContent.burst(NoticeBurst(members: members))
        return Notice(
            id: UUID(),
            category: members.last?.category,
            source: members.last?.source ?? .app,
            content: content,
            count: content.weight,
            postedAt: members.map(\.postedAt).min() ?? now,
            updatedAt: now,
            lifetime: .standard
        )
    }

    /// Takes off every stack the notices `notice` replaces.
    private func replace(_ replacement: NoticeReplacement, for notice: Notice) {
        let replaced = stacks.values.joined().filter { other in
            guard other.content.replacement == replacement else { return false }
            if case .ofSource = replacement { return other.source.key == notice.source.key }
            return true
        }
        for other in replaced { dismiss(other.id, reason: .replaced) }
    }

    /// Sends the oldest notices of `window` beyond ``maxPerWindow`` to the history; work that goes on stays.
    private func overflow(_ window: NoticeWindow, at now: ContinuousClock.Instant) {
        while stack(in: window).count > Self.maxPerWindow,
            let oldest = stack(in: window).first(where: { $0.lifetime != .whileRunning })
        {
            dismiss(oldest.id, reason: .overflowed)
        }
    }

    /// Takes a notice off its stack; one that leaves without a reaction while it waited for one is missed.
    ///
    /// Work that goes on leaves no row: the history gets its outcome.
    package func dismiss(_ id: UUID, reason: NoticeDismissal) {
        guard let (window, index) = locate(id), let notice = stacks[window]?.remove(at: index) else { return }
        timers[id] = nil
        if notice.lifetime == .whileRunning, reason == .replaced { running[id] = nil }
        if notice.lifetime != .whileRunning {
            file(notice, unanswered: [.expired, .overflowed].contains(reason), at: clock.now())
        }
        reschedule()
        if [.closed, .acted, .seen].contains(reason) { answered(notice) }
    }

    /// Tells ``onAnswered`` of `notice`, and of each notice a burst holds.
    private func answered(_ notice: Notice) {
        if case .burst(let burst) = notice.content {
            burst.members.forEach(answered)
        } else {
            onAnswered?(notice.id)
        }
    }

    /// Records that the user ran an action of notice `id`, in the stack or the history: a reaction, so it
    /// is not missed.
    ///
    /// - Parameters:
    ///   - id: The notice.
    ///   - undone: True when the action was an Undo that went through: the history shows `Undone`.
    ///   - closes: False for an action that leaves the notice on screen, such as one that may need a retry.
    package func acted(on id: UUID, undone: Bool = false, closes: Bool = true) {
        if let (window, index) = locate(id) {
            if undone { stacks[window]?[index].isUndone = true }
            if closes { dismiss(id, reason: .acted) }
        } else if let index = history.firstIndex(where: { $0.id == id }) {
            history[index].isMissed = false
            history[index].countsAsMissed = false
            if undone { history[index].isUndone = true }
            answered(history[index])
        }
    }

    /// Takes back notice `id`, whose news is over elsewhere, such as a question the agent's user answered on another
    /// client: it leaves the stack for the history, and is missed there no more; ``onAnswered`` hears nothing of it.
    package func withdraw(_ id: UUID) {
        if locate(id) != nil {
            dismiss(id, reason: .replaced)
        } else if let index = history.firstIndex(where: { $0.id == id }) {
            history[index].isMissed = false
            history[index].countsAsMissed = false
        }
    }

    /// Records that work an action of notice `id` started goes on, or how it ended, in the stack or the history.
    ///
    /// - Parameters:
    ///   - work: ``NoticeActionWork/running`` while it goes on, ``NoticeActionWork/done`` once it went
    ///     through, `nil` once it failed, so the action can run again.
    ///   - id: The notice.
    package func setActionWork(_ work: NoticeActionWork?, of id: UUID) {
        if let (window, index) = locate(id) {
            stacks[window]?[index].actionWork = work
        } else if let index = history.firstIndex(where: { $0.id == id }) {
            history[index].actionWork = work
        }
    }

    /// Sends the notices of a closed window to the history, unanswered; so does the outcome of its work
    /// that goes on.
    package func windowClosed(_ window: NoticeWindow) {
        for notice in stack(in: window) { dismiss(notice.id, reason: .expired) }
        for (id, work) in running where work.window == window { running[id]?.window = nil }
        stacks[window] = nil
        held.remove(window)
    }

    /// Stops the timers of the stack in `window` while the cursor is over it.
    package func hold(_ window: NoticeWindow) {
        guard held.insert(window).inserted else { return }
        let now = clock.now()
        for notice in stack(in: window) {
            if case .running(let until) = timers[notice.id] { timers[notice.id] = .paused(left: until - now) }
        }
        reschedule()
    }

    /// Starts the timers of the stack in `window` again once the cursor left it, each with at least
    /// ``leastAfterHold`` to go.
    package func release(_ window: NoticeWindow) {
        guard held.remove(window) != nil else { return }
        let now = clock.now()
        for notice in stack(in: window) {
            if case .paused(let left) = timers[notice.id] {
                timers[notice.id] = .running(until: now + max(left, Self.leastAfterHold))
            }
        }
        reschedule()
    }

    // MARK: - History

    /// Opens the history: the missed count goes to zero, the missed rows keep their ring until it closes.
    package func openHistory() {
        isHistoryOpen = true
        for index in history.indices where history[index].countsAsMissed { history[index].countsAsMissed = false }
    }

    /// Closes the history: the missed rows lose their ring.
    package func closeHistory() {
        isHistoryOpen = false
        for index in history.indices where history[index].isMissed { history[index].isMissed = false }
    }

    /// Answers the user opening a tab: its agent's state leaves the stack, its missed notices no longer count.
    ///
    /// The Undo of a backlog delete stays both on screen and missed: a look at the tab is no answer to it.
    package func tabSeen(_ tab: UUID) {
        for notice in stacks.values.joined() where notice.source.tab == tab && notice.content.goesWhenTabSeen {
            dismiss(notice.id, reason: .seen)
        }
        for index in history.indices
        where history[index].source.tab == tab && !history[index].content.isBacklogDeletion {
            history[index].isMissed = false
            history[index].countsAsMissed = false
            if history[index].content.goesWhenTabSeen { answered(history[index]) }
        }
    }

    /// Puts a notice that left the stack, or never reached it, into the history; a burst as its members.
    ///
    /// - Parameters:
    ///   - notice: The notice that left.
    ///   - unanswered: True when it went without a reaction: missed if it waited for one.
    ///   - now: When it left.
    private func file(_ notice: Notice, unanswered: Bool, at now: ContinuousClock.Instant) {
        if case .burst(let burst) = notice.content {
            for member in burst.members { file(member, unanswered: unanswered, at: now) }
            return
        }
        var row = notice
        row.leftAt = now
        row.actionsUntil = [now + Notice.actionWindow, notice.domainDeadline].compactMap(\.self).min()
        row.isMissed = unanswered && notice.awaitsReaction
        row.countsAsMissed = row.isMissed && !isHistoryOpen
        history.insert(row, at: 0)
        if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    }

    /// The history row that a repeat `notice`, going straight to the history, joins: the newest of its
    /// source and kind, updated within ``repeatWindow``; `nil` for none or a kind that never joins there.
    private func recentRow(repeating notice: Notice, at now: ContinuousClock.Instant) -> Int? {
        guard notice.content.joinsInHistory, let kind = notice.content.joinKind else { return nil }
        guard
            let index = history.firstIndex(where: {
                $0.source.key == notice.source.key && $0.content.joinKind == kind
            })
        else { return nil }
        let row = history[index]
        return !row.isUndone && now - row.updatedAt < Self.repeatWindow ? index : nil
    }

    /// Joins `later` into the history row at `index` and moves the row to the top; missed when either went
    /// unanswered.
    ///
    /// - Returns: The row's notice.
    private func joinRow(at index: Int, with later: Notice, unanswered: Bool, at now: ContinuousClock.Instant) -> UUID {
        var row = joined(history.remove(at: index), with: later, at: now)
        row.leftAt = now
        row.actionsUntil = [now + Notice.actionWindow, row.domainDeadline].compactMap(\.self).min()
        let missed = unanswered && later.awaitsReaction
        row.isMissed = row.isMissed || missed
        row.countsAsMissed = row.countsAsMissed || (missed && !isHistoryOpen)
        history.insert(row, at: 0)
        return row.id
    }

    /// Takes Allow off every notice that offers it for `line`: a newer change of the line came, and Allow
    /// approves only the text a notice shows.
    private func withdrawAllow(of line: FlowLineKey) {
        for (window, stack) in stacks {
            for index in stack.indices where stack[index].content.offersAllow(of: line) {
                stacks[window]?[index].content = stack[index].content.withoutAllow()
            }
        }
        for index in history.indices where history[index].content.offersAllow(of: line) {
            history[index].content = history[index].content.withoutAllow()
        }
    }

    // MARK: - Timers

    private func locate(_ id: UUID) -> (NoticeWindow, Int)? {
        for (window, stack) in stacks {
            if let index = stack.firstIndex(where: { $0.id == id }) { return (window, index) }
        }
        return nil
    }

    /// Starts the full timer of `notice`; paused while its window is held, none for work that goes on.
    private func startTimer(of notice: Notice, in window: NoticeWindow, at now: ContinuousClock.Instant) {
        guard let duration = notice.lifetime.duration else {
            timers[notice.id] = nil
            return
        }
        timers[notice.id] = held.contains(window) ? .paused(left: duration) : .running(until: now + duration)
    }

    /// Ends the notices whose time is up.
    func tick() {
        let now = clock.now()
        let due = timers.compactMap { id, timer in
            if case .running(let until) = timer, until <= now { id } else { nil }
        }
        for id in due { dismiss(id, reason: .expired) }
        reschedule()
    }

    /// Wakes for the next notice whose time comes.
    private func reschedule() {
        wake?.cancel()
        let next = timers.values.compactMap { timer in
            if case .running(let until) = timer { until } else { nil }
        }.min()
        guard let next else {
            wake = nil
            return
        }
        wake = Task { [weak self, clock] in
            do {
                try await clock.sleep(next)
            } catch {
                return
            }
            self?.tick()
        }
    }
}
