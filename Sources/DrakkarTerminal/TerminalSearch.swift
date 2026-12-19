import Foundation

/// Find in a terminal: what it looks for and what libghostty found so far.
package nonisolated struct TerminalSearch: Sendable, Equatable {
    /// The text looked for, as typed; empty while find is open with nothing typed.
    package var needle: String
    /// How many matches the scrollback and screen hold; `nil` while the search for ``needle`` runs and has
    /// found nothing yet, so a counter keeps what it showed instead of flashing "No matches".
    package var total: Int?
    /// The current match in libghostty's order, newest first: 0 is the match nearest the bottom.
    package var selectedFromNewest: Int?

    package init(needle: String, total: Int? = nil, selectedFromNewest: Int? = nil) {
        self.needle = needle
        self.total = total
        self.selectedFromNewest = selectedFromNewest
    }

    /// The current match counted from the top, 1 being the oldest in the scrollback; `nil` without one.
    ///
    /// New output adds matches below and moves the current one away from the newest by as many, so the
    /// number stays while ``total`` grows.
    package var position: Int? {
        guard let total, total > 0, let selected = selectedFromNewest else { return nil }
        return min(max(total - selected, 1), total)
    }
}

/// Which way find moves from the current match.
package nonisolated enum TerminalSearchDirection: Sendable {
    /// Up the output, to the match before (↵, ⌘G).
    case older
    /// Down the output, to the match after (⇧↵, ⇧⌘G).
    case newer

    /// The libghostty binding: its "next" walks from the newest match to the oldest.
    var binding: String {
        switch self {
        case .older: "navigate_search:next"
        case .newer: "navigate_search:previous"
        }
    }
}

/// Runs libghostty's search for a terminal: sends the needle and the moves, and keeps what comes back.
///
/// libghostty searches on its own thread and reports the total and the current match as they change, each
/// in its own hop to the main actor; a new needle first reports zero, then the matches as it finds them, and
/// never says it is done. So a zero counts only after ``settleDelay``, and the first match found becomes
/// current: the newest one at or above the bottom of the screen (a Drakkar patch to libghostty), so a user
/// scrolled up stays where they read. Reports of a replaced or ended search still in flight are dropped up to
/// the boundary libghostty sends after them.
@MainActor
final class TerminalSearchDriver {
    /// Runs a libghostty binding action such as `search:needle`; libghostty's answer whether it did anything.
    typealias Perform = (String) -> Bool
    /// Runs the closure after the delay, on the main actor.
    typealias Schedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> Void

    /// What libghostty reports once a search's earlier reports are all sent.
    private enum Boundary {
        /// The needle changed: a total of zero, then no current match.
        case replaced
        /// The search thread ended: no total.
        case ended
    }

    /// What find shows; `nil` while it is closed.
    private(set) var state: TerminalSearch?
    /// Runs after ``state`` changed.
    var onChange: (() -> Void)?

    private let perform: Perform
    private let schedule: Schedule
    /// Bumped by every needle sent and by closing: delayed work for an older one does nothing.
    private var generation = 0
    /// Whether a zero total is final for the current needle.
    private var settled = false
    /// Whether the first total above zero should make a match current.
    private var awaitingFirstMatch = false
    /// The last total libghostty reported for the needle sent last.
    private var reportedTotal: Int?
    /// The needle libghostty's search runs for; `nil` without one.
    private var searched: String?
    /// The boundaries libghostty has yet to report, oldest first; reports before the last are stale.
    private var boundaries: [Boundary] = []
    /// Whether the last report was the zero total that starts a ``Boundary/replaced``.
    private var replacedZero = false

    /// Needles shorter than this wait for ``shortNeedleDelay``: a letter or two match nearly everything in a
    /// long scrollback, and typing on would replace the search at once.
    static let shortNeedle = 3
    static let shortNeedleDelay = Duration.milliseconds(300)
    /// How long a search may report zero matches before the counter believes it.
    static let settleDelay = Duration.milliseconds(300)

    init(perform: @escaping Perform, schedule: @escaping Schedule = TerminalSearchDriver.sleepThenRun) {
        self.perform = perform
        self.schedule = schedule
    }

    /// Opens find with nothing typed; does nothing while it is open.
    func begin() {
        guard state == nil else { return }
        state = TerminalSearch(needle: "")
        onChange?()
    }

    /// Looks for `needle` instead, making the match nearest the bottom of the screen current; empty clears
    /// the matches.
    func setNeedle(_ needle: String) {
        guard state != nil, needle != state?.needle else { return }
        state = TerminalSearch(needle: needle)
        generation += 1
        settled = false
        awaitingFirstMatch = false
        reportedTotal = nil
        if needle.isEmpty {
            stopSearching()
        } else if needle.count < Self.shortNeedle {
            let sent = generation
            schedule(Self.shortNeedleDelay) { [weak self] in self?.send(generation: sent) }
        } else {
            send(generation: generation)
        }
        onChange?()
    }

    /// Moves to the match before or after the current one; false when there is none to move to.
    @discardableResult
    func move(_ direction: TerminalSearchDirection) -> Bool {
        guard let total = state?.total, total > 0 else { return false }
        _ = perform(direction.binding)
        return true
    }

    /// Closes find: the matches go and nothing is current.
    func end() {
        guard state != nil else { return }
        state = nil
        generation += 1
        awaitingFirstMatch = false
        searched = nil
        if perform("end_search") { boundaries.append(.ended) }
        onChange?()
    }

    /// Takes the total libghostty reported; `nil` when its search ended.
    func received(total: Int?) {
        guard boundaries.isEmpty else { return pass(total: total) }
        guard var state, state.needle == searched, let total else { return }
        reportedTotal = total
        if total > 0 {
            state.total = total
            // From no current match libghostty's "next" picks the newest one at or above the bottom of the
            // screen (patch search-from-viewport). Asked once: the current match comes in a later hop, and a
            // second "next" would move past it.
            if awaitingFirstMatch {
                awaitingFirstMatch = false
                _ = perform(TerminalSearchDirection.older.binding)
            }
        } else {
            state.total = settled ? 0 : nil
            state.selectedFromNewest = nil
        }
        update(state)
    }

    /// Takes the current match libghostty reported, newest first; `nil` when none is.
    func received(selectedFromNewest selected: Int?) {
        guard boundaries.isEmpty else { return pass(selectedFromNewest: selected) }
        guard var state, state.needle == searched else { return }
        state.selectedFromNewest = selected
        update(state)
    }

    /// Believes a zero total from now on, and shows the one already reported.
    func settle(generation sent: Int) {
        guard sent == generation, var state else { return }
        settled = true
        if state.total == nil, reportedTotal == 0 {
            state.total = 0
            update(state)
        }
    }

    private func update(_ new: TerminalSearch) {
        guard new != state else { return }
        state = new
        onChange?()
    }

    private func send(generation sent: Int) {
        guard sent == generation, let needle = state?.needle, !needle.isEmpty else { return }
        reportedTotal = nil
        if let searched, Self.sameIgnoringASCIICase(searched, needle) { stopSearching() }
        let replaces = searched != nil
        guard perform("search:\(needle)") else { return }
        if replaces { boundaries.append(.replaced) }
        searched = needle
        awaitingFirstMatch = true
        schedule(Self.settleDelay) { [weak self] in self?.settle(generation: sent) }
    }

    /// Ends libghostty's search thread, whose last report is the ``Boundary/ended`` one.
    private func stopSearching() {
        searched = nil
        if perform("search:") { boundaries.append(.ended) }
    }

    /// Skips a stale total; an end passes every boundary up to its own, so a missed one does not stall find.
    private func pass(total: Int?) {
        replacedZero = total == 0 && boundaries.first == .replaced
        guard total == nil, let ended = boundaries.firstIndex(of: .ended) else { return }
        boundaries.removeFirst(ended + 1)
    }

    /// Skips a stale current match; no match right after a zero total passes a ``Boundary/replaced``.
    private func pass(selectedFromNewest selected: Int?) {
        defer { replacedZero = false }
        guard replacedZero, selected == nil else { return }
        boundaries.removeFirst()
    }

    /// Whether libghostty sees the needles as one: its search ignores ASCII case, and so does its check
    /// whether a needle changed, which then reports nothing.
    private static func sameIgnoringASCIICase(_ first: String, _ second: String) -> Bool {
        func lowered(_ byte: UInt8) -> UInt8 { (65...90).contains(byte) ? byte + 32 : byte }
        return first.utf8.count == second.utf8.count
            && zip(first.utf8, second.utf8).allSatisfy { lowered($0) == lowered($1) }
    }

    private static func sleepThenRun(_ delay: Duration, _ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            work()
        }
    }
}

/// Where the screen of a terminal is in its scrollback, in rows.
package nonisolated struct TerminalScrollbar: Sendable, Equatable {
    /// Rows of the scrollback and the screen together.
    package var total: Int
    /// The first row on screen, 0 being the oldest in the scrollback.
    package var offset: Int
    /// Rows on screen.
    package var length: Int

    package init(total: Int, offset: Int, length: Int) {
        self.total = total
        self.offset = offset
        self.length = length
    }
}

/// Keeps a match find jumped to clear of what covers the top of the terminal (the find card).
///
/// libghostty scrolls to a match off screen by putting the match's row at the top of the screen, on its
/// search thread and reported only by the next frame. So the screen's moves soon after find moved are its
/// jumps; once they settle (``settleDelay``), the screen goes up once by as many rows as the cover takes.
package nonisolated struct TerminalSearchJump: Sendable, Equatable {
    /// How long after a find move the screen's moves are still its jumps.
    static let window = Duration.milliseconds(500)
    /// How long the screen stays put before the jump is corrected: moves keep coming in a burst of ↵.
    static let settleDelay = Duration.milliseconds(100)

    /// When find last moved.
    private var movedAt: ContinuousClock.Instant?
    /// Whether the screen jumped since then.
    private var jumped = false
    /// Whether the jump was corrected; the correction's own move is no jump.
    private var corrected = false

    package init() {}

    /// Notes a find move, whose jump may come next.
    package mutating func moved(at now: ContinuousClock.Instant) {
        movedAt = now
        jumped = false
        corrected = false
    }

    /// Forgets the last find move and its jump: the user moved the screen or closed find, and it stays where they
    /// left it.
    package mutating func cancel() {
        movedAt = nil
        jumped = false
    }

    /// Takes a move of the screen; true when it is a find jump to correct after ``settleDelay``.
    package mutating func screenMoved(
        from old: TerminalScrollbar?,
        to new: TerminalScrollbar,
        at now: ContinuousClock.Instant
    ) -> Bool {
        guard let movedAt, now - movedAt < Self.window, !corrected, let old, old.offset != new.offset else {
            return false
        }
        // Output at the bottom moves the screen by the rows it adds: that is no jump.
        guard new.offset - old.offset != new.total - old.total else { return false }
        jumped = true
        return true
    }

    /// The row to put at the top of the screen so the match at its top sits below `cover` points, once per
    /// find move; `nil` when there is nothing to correct.
    ///
    /// - Parameters:
    ///   - screen: Where the screen is once the jumps settled.
    ///   - cover: How far from the terminal's top the match must stay below, in points.
    ///   - rowHeight: The height of a row in points.
    /// - Returns: The row for the top of the screen, or `nil`.
    package mutating func correction(of screen: TerminalScrollbar, cover: CGFloat, rowHeight: CGFloat) -> Int? {
        guard jumped, !corrected else { return nil }
        corrected = true
        guard cover > 0, rowHeight > 0, screen.offset > 0 else { return nil }
        let rows = Int((cover / rowHeight).rounded(.up))
        return max(0, screen.offset - rows)
    }
}
