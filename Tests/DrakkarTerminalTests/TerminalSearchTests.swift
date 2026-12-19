import Testing

@testable import DrakkarTerminal

/// A driver whose binding actions are recorded and whose delayed work runs only when the test says.
@MainActor
private final class Rig {
    var sent: [String] = []
    var delayed: [(delay: Duration, work: @MainActor () -> Void)] = []
    /// Whether libghostty runs a search thread, which `search:` and `end_search` end, answering true.
    var searching = false
    lazy var driver = TerminalSearchDriver(
        perform: { [unowned self] in self.answer($0) },
        schedule: { [unowned self] delay, work in self.delayed.append((delay, work)) }
    )

    private func answer(_ action: String) -> Bool {
        sent.append(action)
        if action == "search:" || action == "end_search" {
            defer { searching = false }
            return searching
        }
        if action.hasPrefix("search:") { searching = true }
        return true
    }

    /// Runs the delayed work waiting for `delay`, oldest first.
    func runDelayed(_ delay: Duration) {
        let due = delayed.filter { $0.delay == delay }
        delayed.removeAll { $0.delay == delay }
        due.forEach { $0.work() }
    }

    /// Runs all delayed work, whatever it waits for.
    func runAllDelayed() {
        let due = delayed
        delayed = []
        due.forEach { $0.work() }
    }

    /// What libghostty reports once the needle changed under a running search.
    func reportReplaced() {
        driver.received(total: 0)
        driver.received(selectedFromNewest: nil)
    }

    /// What libghostty reports once its search thread ended.
    func reportEnded() {
        driver.received(total: nil)
        driver.received(selectedFromNewest: nil)
    }
}

@Test("A needle goes to libghostty alone; nothing is current before a match is found")
@MainActor
func needleSearched() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    #expect(rig.sent == ["search:conn"])
    #expect(rig.driver.state == TerminalSearch(needle: "conn"))
}

@Test("A needle of one or two letters waits before it is searched for")
@MainActor
func shortNeedleWaits() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("c")
    rig.driver.setNeedle("co")
    #expect(rig.sent.isEmpty)
    rig.runDelayed(TerminalSearchDriver.shortNeedleDelay)
    // Only the needle typed last is searched for.
    #expect(rig.sent == ["search:co"])
}

@Test("A current match reported long after the total is not asked for again")
@MainActor
func lateSelectionKeepsNewest() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.driver.received(total: 20)
    rig.runAllDelayed()
    rig.driver.received(selectedFromNewest: 0)
    #expect(rig.sent == ["search:conn", "navigate_search:next"])
    #expect(rig.driver.state?.position == 20)
}

@Test("The first match found is made current once, however late or many the totals")
@MainActor
func selectsFirstFoundOnce() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    // Matches only in the scrollback: the search reports none at first.
    rig.driver.received(total: 0)
    #expect(rig.sent == ["search:conn"])
    rig.driver.received(total: 4)
    #expect(rig.sent == ["search:conn", "navigate_search:next"])
    rig.driver.received(total: 20)
    rig.runAllDelayed()
    rig.driver.received(total: 21)
    #expect(rig.sent == ["search:conn", "navigate_search:next"])
    #expect(rig.driver.state?.total == 21)
    #expect(rig.delayed.isEmpty)
}

@Test("Reports of the needle before are dropped until libghostty says its search was replaced")
@MainActor
func dropsReportsOfReplacedNeedle() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("connect")
    rig.driver.received(total: 5)
    rig.driver.received(selectedFromNewest: 0)
    // Backspace to a needle with more matches, then on to one with fewer.
    rig.driver.setNeedle("conn")
    rig.driver.setNeedle("connection")
    rig.sent = []
    rig.driver.received(total: 6)
    rig.driver.received(selectedFromNewest: 1)
    rig.reportReplaced()
    rig.driver.received(total: 40)
    rig.driver.received(selectedFromNewest: 0)
    #expect(rig.sent.isEmpty)
    #expect(rig.driver.state == TerminalSearch(needle: "connection"))
    rig.reportReplaced()
    rig.driver.received(total: 0)
    rig.driver.received(total: 2)
    #expect(rig.sent == ["navigate_search:next"])
    rig.driver.received(selectedFromNewest: 0)
    #expect(rig.driver.state == TerminalSearch(needle: "connection", total: 2, selectedFromNewest: 0))
}

@Test("A needle changed only in case starts the search over: libghostty would keep the one it has")
@MainActor
func caseOnlyChangeRestarts() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.driver.received(total: 3)
    rig.driver.setNeedle("CONN")
    #expect(rig.sent == ["search:conn", "navigate_search:next", "search:", "search:CONN"])
    rig.driver.received(selectedFromNewest: 0)
    rig.reportEnded()
    rig.driver.received(total: 3)
    #expect(rig.sent.last == "navigate_search:next")
    #expect(rig.driver.state?.total == 3)
}

@Test("Reports of a search are dropped while a short needle waits and after it is cleared")
@MainActor
func dropsReportsOfUnsentNeedle() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.driver.setNeedle("co")
    rig.driver.received(total: 7)
    #expect(rig.driver.state == TerminalSearch(needle: "co"))
    rig.driver.setNeedle("")
    #expect(rig.sent == ["search:conn", "search:"])
    rig.driver.received(total: 7)
    rig.reportEnded()
    #expect(rig.driver.state == TerminalSearch(needle: ""))
    rig.driver.setNeedle("session")
    rig.driver.received(total: 1)
    #expect(rig.sent == ["search:conn", "search:", "search:session", "navigate_search:next"])
}

@Test("Zero matches count only once the search had time to find some")
@MainActor
func zeroSettles() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("zzz")
    rig.driver.received(total: 0)
    rig.driver.received(selectedFromNewest: nil)
    #expect(rig.driver.state?.total == nil)
    rig.runDelayed(TerminalSearchDriver.settleDelay)
    #expect(rig.driver.state?.total == 0)
    rig.driver.received(total: 0)
    #expect(rig.driver.state?.total == 0)
}

@Test("The current match is counted from the top and keeps its number as output adds matches")
@MainActor
func positionFromTop() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.driver.received(total: 17)
    rig.driver.received(selectedFromNewest: 0)
    #expect(rig.driver.state?.position == 17)
    #expect(rig.driver.move(.older))
    rig.driver.received(selectedFromNewest: 1)
    #expect(rig.driver.state?.position == 16)
    // Two new matches below: libghostty moves the current one two further from the newest.
    rig.driver.received(total: 19)
    rig.driver.received(selectedFromNewest: 3)
    #expect(rig.driver.state?.position == 16)
    #expect(rig.driver.state?.total == 19)
}

@Test("Older moves up the output with libghostty's next, newer down with its previous")
@MainActor
func moves() {
    let rig = Rig()
    rig.driver.begin()
    #expect(!rig.driver.move(.older))
    rig.driver.setNeedle("conn")
    rig.driver.received(total: 3)
    rig.driver.received(selectedFromNewest: 0)
    rig.sent = []
    rig.driver.move(.older)
    rig.driver.move(.newer)
    #expect(rig.sent == ["navigate_search:next", "navigate_search:previous"])
}

@Test("Closing ends libghostty's search and ignores its late reports, also once find opens again")
@MainActor
func closing() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.driver.end()
    #expect(rig.sent.last == "end_search")
    #expect(rig.driver.state == nil)
    rig.driver.received(total: 5)
    rig.driver.received(selectedFromNewest: 0)
    rig.runDelayed(TerminalSearchDriver.settleDelay)
    #expect(rig.driver.state == nil)

    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.driver.received(total: 5)
    rig.driver.received(selectedFromNewest: 0)
    #expect(rig.driver.state == TerminalSearch(needle: "conn"))
    rig.reportEnded()
    rig.driver.received(total: 4)
    #expect(rig.driver.state?.total == 4)
    #expect(rig.sent == ["search:conn", "end_search", "search:conn", "navigate_search:next"])
}

@Test("The needle reaches libghostty as typed: colons and spaces at either end stay")
@MainActor
func needleVerbatim() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle(" a:b: ")
    #expect(rig.sent.first == "search: a:b: ")
}

@Test("A find jump to the top of the screen moves up by the rows the card covers, once it settles")
func jumpClearsCover() {
    let now = ContinuousClock.now
    var jump = TerminalSearchJump()
    let before = TerminalScrollbar(total: 300, offset: 250, length: 40)
    let first = TerminalScrollbar(total: 300, offset: 180, length: 40)
    let last = TerminalScrollbar(total: 300, offset: 100, length: 40)
    let result1 = jump.screenMoved(from: before, to: first, at: now)
    #expect(!result1)
    jump.moved(at: now)
    // A burst of ↵: two jumps, corrected from where the screen ends up.
    let result2 = jump.screenMoved(from: before, to: first, at: now)
    #expect(result2)
    let result3 = jump.screenMoved(from: first, to: last, at: now)
    #expect(result3)
    let result4 = jump.correction(of: last, cover: 46, rowHeight: 17)
    #expect(result4 == 97)
    // The correction's own move is no jump, and there is no second correction.
    let cleared = TerminalScrollbar(total: 300, offset: 97, length: 40)
    let result5 = jump.screenMoved(from: last, to: cleared, at: now)
    #expect(!result5)
    let result6 = jump.correction(of: cleared, cover: 46, rowHeight: 17)
    #expect(result6 == nil)
    // Near the top of the scrollback the screen goes no higher than the first row.
    jump.moved(at: now)
    let top = TerminalScrollbar(total: 300, offset: 1, length: 40)
    let result7 = jump.screenMoved(from: before, to: top, at: now)
    #expect(result7)
    let result8 = jump.correction(of: top, cover: 46, rowHeight: 17)
    #expect(result8 == 0)
}

@Test("Output at the bottom, a move long after find moved, or a closed card is no jump to correct")
func noJump() {
    let now = ContinuousClock.now
    var jump = TerminalSearchJump()
    let before = TerminalScrollbar(total: 300, offset: 260, length: 40)
    jump.moved(at: now)
    let output = TerminalScrollbar(total: 305, offset: 265, length: 40)
    let result9 = jump.screenMoved(from: before, to: output, at: now)
    #expect(!result9)
    let result10 = jump.correction(of: output, cover: 46, rowHeight: 17)
    #expect(result10 == nil)
    let jumped = TerminalScrollbar(total: 300, offset: 100, length: 40)
    let result11 = jump.screenMoved(from: before, to: jumped, at: now + .seconds(1))
    #expect(!result11)
    jump.moved(at: now)
    let result12 = jump.screenMoved(from: before, to: jumped, at: now)
    #expect(result12)
    let result13 = jump.correction(of: jumped, cover: 0, rowHeight: 17)
    #expect(result13 == nil)
}

@Test("A find jump the user scrolled away from or closed find on is not corrected, nor what the screen does next")
func cancelledJump() {
    let now = ContinuousClock.now
    var jump = TerminalSearchJump()
    let before = TerminalScrollbar(total: 300, offset: 250, length: 40)
    let jumped = TerminalScrollbar(total: 300, offset: 28, length: 40)
    jump.moved(at: now)
    let result1 = jump.screenMoved(from: before, to: jumped, at: now)
    #expect(result1)
    jump.cancel()
    let result2 = jump.correction(of: jumped, cover: 46, rowHeight: 17)
    #expect(result2 == nil)
    let top = TerminalScrollbar(total: 300, offset: 0, length: 40)
    let result3 = jump.screenMoved(from: jumped, to: top, at: now)
    #expect(!result3)
    let result4 = jump.correction(of: top, cover: 46, rowHeight: 17)
    #expect(result4 == nil)
}
