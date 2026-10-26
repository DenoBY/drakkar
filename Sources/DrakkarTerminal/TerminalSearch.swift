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
/// libghostty searches on its own thread and reports the total and the current match as they change; a
/// new needle first reports zero, then the matches as it finds them, and never says it is done. So a zero
/// counts only after ``settleDelay``, and the first match found becomes current: the newest one at or above
/// the bottom of the screen (a Drakkar patch to libghostty), so a user scrolled up stays where they read.
@MainActor
final class TerminalSearchDriver {
    /// Runs a libghostty binding action such as `search:needle`.
    typealias Perform = (String) -> Void
    /// Runs the closure after the delay, on the main actor.
    typealias Schedule = @MainActor (Duration, @escaping @MainActor () -> Void) -> Void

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
    /// Whether the first match found should become current.
    private var awaitingSelection = false
    /// The last total libghostty reported for the needle sent last.
    private var reportedTotal: Int?

    /// Needles shorter than this wait for ``shortNeedleDelay``: a letter or two match nearly everything in a
    /// long scrollback, and typing on would replace the search at once.
    static let shortNeedle = 3
    static let shortNeedleDelay = Duration.milliseconds(300)
    /// How long a search may report zero matches before the counter believes it.
    static let settleDelay = Duration.milliseconds(300)
    /// How long the current match may lag behind a total above zero before it is asked for again; both
    /// come from one report of the search thread.
    static let selectionGrace = Duration.milliseconds(50)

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
        awaitingSelection = false
        reportedTotal = nil
        if needle.isEmpty {
            perform("search:")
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
        awaitingSelection = false
        perform(direction.binding)
        return true
    }

    /// Closes find: the matches go and nothing is current.
    func end() {
        guard state != nil else { return }
        state = nil
        generation += 1
        awaitingSelection = false
        perform("end_search")
        onChange?()
    }

    /// Takes the total libghostty reported; `nil` when its search ended.
    func received(total: Int?) {
        guard var state, let total else { return }
        reportedTotal = total
        if total > 0 {
            state.total = total
            if state.selectedFromNewest == nil, awaitingSelection {
                let sent = generation
                schedule(Self.selectionGrace) { [weak self] in self?.selectFirst(generation: sent) }
            }
        } else {
            state.total = settled ? 0 : nil
            state.selectedFromNewest = nil
        }
        update(state)
    }

    /// Takes the current match libghostty reported, newest first; `nil` when none is.
    func received(selectedFromNewest selected: Int?) {
        guard var state else { return }
        state.selectedFromNewest = selected
        if selected != nil { awaitingSelection = false }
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
        perform("search:\(needle)")
        // From no current match libghostty's "next" picks the newest one at or above the bottom of the
        // screen (patch search-from-viewport); it is queued behind the needle.
        awaitingSelection = true
        perform(TerminalSearchDirection.older.binding)
        schedule(Self.settleDelay) { [weak self] in self?.settle(generation: sent) }
    }

    /// Asks for the first match again when the first ask came before any was found.
    func selectFirst(generation sent: Int) {
        guard sent == generation, awaitingSelection, let state, state.selectedFromNewest == nil,
            (state.total ?? 0) > 0
        else { return }
        perform(TerminalSearchDirection.older.binding)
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
