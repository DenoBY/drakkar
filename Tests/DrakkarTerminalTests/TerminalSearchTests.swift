import Testing

@testable import DrakkarTerminal

/// A driver whose binding actions are recorded and whose delayed work runs only when the test says.
@MainActor
private final class Rig {
    var sent: [String] = []
    var delayed: [(delay: Duration, work: @MainActor () -> Void)] = []
    lazy var driver = TerminalSearchDriver(
        perform: { [unowned self] in self.sent.append($0) },
        schedule: { [unowned self] delay, work in self.delayed.append((delay, work)) }
    )

    /// Runs the delayed work waiting for `delay`, oldest first.
    func runDelayed(_ delay: Duration) {
        let due = delayed.filter { $0.delay == delay }
        delayed.removeAll { $0.delay == delay }
        due.forEach { $0.work() }
    }
}

@Test("A needle goes to libghostty with a move to its newest match behind it")
@MainActor
func needleSelectsNewest() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    #expect(rig.sent == ["search:conn", "navigate_search:next"])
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
    #expect(rig.sent == ["search:co", "navigate_search:next"])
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
    rig.sent = []
    rig.driver.received(total: 3)
    rig.driver.received(selectedFromNewest: 0)
    rig.driver.move(.older)
    rig.driver.move(.newer)
    #expect(rig.sent == ["navigate_search:next", "navigate_search:previous"])
}

@Test("Matches found after the first move are made current once, unless one already is")
@MainActor
func selectsFirstFoundLater() {
    let rig = Rig()
    rig.driver.begin()
    rig.driver.setNeedle("conn")
    rig.sent = []
    rig.driver.received(total: 4)
    rig.runDelayed(TerminalSearchDriver.selectionGrace)
    #expect(rig.sent == ["navigate_search:next"])
    rig.driver.received(selectedFromNewest: 0)
    rig.driver.received(total: 6)
    rig.runDelayed(TerminalSearchDriver.selectionGrace)
    #expect(rig.sent == ["navigate_search:next"])

    // The current match arriving in the same report as the total needs no second ask.
    rig.driver.setNeedle("session")
    rig.sent = []
    rig.driver.received(total: 2)
    rig.driver.received(selectedFromNewest: 0)
    rig.runDelayed(TerminalSearchDriver.selectionGrace)
    #expect(rig.sent.isEmpty)
}

@Test("Closing ends libghostty's search and ignores its late reports")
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
