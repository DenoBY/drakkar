import AppKit
import DrakkarTerminal
import Testing

@testable import DrakkarUI

@Test("The counter shows the match from the top, No matches once the search is sure, and blank for nothing typed")
func counterStates() {
    let shown = TerminalFindCounter.position(3, of: 17)
    #expect(TerminalFindCounter.next(for: nil, shown: shown) == .blank)
    #expect(TerminalFindCounter.next(for: TerminalSearch(needle: ""), shown: shown) == .blank)
    let found = TerminalSearch(needle: "conn", total: 17, selectedFromNewest: 0)
    #expect(TerminalFindCounter.next(for: found, shown: .blank) == .position(17, of: 17))
    #expect(TerminalFindCounter.next(for: found, shown: .blank).text == "17 of 17")
    let nothing = TerminalSearch(needle: "zzz", total: 0)
    #expect(TerminalFindCounter.next(for: nothing, shown: shown) == .none)
    #expect(TerminalFindCounter.none.text == "No matches")
}

@Test("While the search has no answer the counter keeps what it showed: no red flash while typing")
func counterHolds() {
    let shown = TerminalFindCounter.position(3, of: 17)
    let searching = TerminalSearch(needle: "conne")
    #expect(TerminalFindCounter.next(for: searching, shown: shown) == shown)
    // Matches found, the current one not reported yet.
    let unselected = TerminalSearch(needle: "conne", total: 12)
    #expect(TerminalFindCounter.next(for: unselected, shown: shown) == shown)
}

@Test("⌘G goes older and ⇧⌘G newer from the field or the terminal; Esc closes only from the field")
func findKeys() {
    let escape: UInt16 = 0x35
    let g: UInt16 = 0x05
    #expect(TerminalFindKey(characters: "g", keyCode: g, flags: .command, inField: false) == .move(.older))
    #expect(TerminalFindKey(characters: "G", keyCode: g, flags: [.command, .shift], inField: true) == .move(.newer))
    #expect(TerminalFindKey(characters: "\u{1b}", keyCode: escape, flags: [], inField: true) == .close)
    #expect(TerminalFindKey(characters: "\u{1b}", keyCode: escape, flags: [], inField: false) == nil)
    #expect(TerminalFindKey(characters: "g", keyCode: g, flags: [.command, .option], inField: true) == nil)
    #expect(TerminalFindKey(characters: "f", keyCode: 0x03, flags: .command, inField: true) == nil)
}

@Test("The knob is the screen's share of the rows, at least 20 points, and moves with the screen")
func scrollerGeometry() {
    let top = TerminalScrollerGeometry(bar: TerminalScrollbar(total: 400, offset: 0, length: 40), track: 200)
    #expect(top.isScrollable)
    #expect(top.knobLength == 20)
    #expect(top.knobTop == 0)
    let bottom = TerminalScrollerGeometry(bar: TerminalScrollbar(total: 400, offset: 360, length: 40), track: 200)
    #expect(bottom.knobTop == 180)
    let half = TerminalScrollerGeometry(bar: TerminalScrollbar(total: 80, offset: 20, length: 40), track: 200)
    #expect(half.knobLength == 100)
    #expect(half.knobTop == 50)
    let tiny = TerminalScrollerGeometry(bar: TerminalScrollbar(total: 100_000, offset: 0, length: 40), track: 200)
    #expect(tiny.knobLength == ScrollerMetrics.minKnob)
    let fits = TerminalScrollerGeometry(bar: TerminalScrollbar(total: 40, offset: 0, length: 40), track: 200)
    #expect(!fits.isScrollable)
}

@Test("Dragging the knob and clicking the track give the row to put at the top of the screen")
func scrollerRows() {
    let geometry = TerminalScrollerGeometry(bar: TerminalScrollbar(total: 80, offset: 20, length: 40), track: 200)
    #expect(geometry.row(knobTop: 0) == 0)
    #expect(geometry.row(knobTop: 50) == 20)
    #expect(geometry.row(knobTop: 100) == 40)
    #expect(geometry.row(knobTop: 500) == 40)
    #expect(geometry.row(knobTop: -10) == 0)
    // A click centres the screen there, kept within the output.
    #expect(geometry.row(centredOn: 100) == 20)
    #expect(geometry.row(centredOn: 0) == 0)
    #expect(geometry.row(centredOn: 200) == 40)
}

@Test(
    "The scroller shows a second after a scroll, wide under the pointer or while dragged, never with nothing to scroll"
)
func scrollerVisibility() {
    let now = ContinuousClock.now
    var visibility = ScrollerVisibility()
    #expect(visibility.look(at: now, scrollable: true) == .hidden)
    visibility.scrolledAt = now
    #expect(visibility.look(at: now + .milliseconds(900), scrollable: true) == .thin)
    #expect(visibility.look(at: now + .milliseconds(1100), scrollable: true) == .hidden)
    #expect(visibility.fadesAt == now + ScrollerMetrics.fadeDelay)
    visibility.isHovered = true
    #expect(visibility.look(at: now + .seconds(5), scrollable: true) == .wide)
    #expect(visibility.look(at: now, scrollable: false) == .hidden)
    visibility.isHovered = false
    visibility.isDragging = true
    #expect(visibility.look(at: now + .seconds(5), scrollable: true) == .wide)
}

@Test("A selection over several lines goes into the field as one line, its breaks as spaces; one line stays as it is")
func queryOnOneLine() {
    let selection = "под конкретный фреймворк\n  node_modules, vendor,\r\n"
    #expect(TerminalFindCard.oneLine(selection) == "под конкретный фреймворк node_modules, vendor,")
    #expect(TerminalFindCard.oneLine("  two  spaces ") == "  two  spaces ")
    #expect(TerminalFindCard.oneLine("a\n\n\nb") == "a b")
}
