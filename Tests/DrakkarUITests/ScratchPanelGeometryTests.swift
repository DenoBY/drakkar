import AppKit
import Testing

@testable import DrakkarUI

@Suite("Where the Scratch panel may be")
struct ScratchPanelGeometryTests {
    private let geometry = ScratchPanelGeometry(
        windowSize: NSSize(width: 1440, height: 900),
        titleBar: 40,
        rail: 40,
        statusBar: 26
    )

    private func window(_ width: CGFloat, _ height: CGFloat) -> ScratchPanelGeometry {
        var shrunk = geometry
        shrunk.windowSize = NSSize(width: width, height: height)
        return shrunk
    }

    @Test("By default it is 760 wide and 72 % of the window high, at the top centre of the work area")
    func defaultPlace() {
        let frame = geometry.defaultFrame(workAreaLeft: 320)
        #expect(frame.width == 760)
        #expect(frame.height == 648)
        #expect(frame.minY == 48)
        #expect(frame.midX == 880)
    }

    @Test("A narrow work area keeps room on both sides of the default width")
    func defaultNarrow() {
        let frame = window(1100, 700).defaultFrame(workAreaLeft: 320)
        #expect(frame.width == 748)
        #expect(frame.minX == 336)
    }

    @Test("The default place of a work area narrower than the minimum still fits the window")
    func defaultBelowMinimum() {
        let small = window(760, 420)
        let frame = small.defaultFrame(workAreaLeft: 480)
        #expect(frame.width == 460)
        #expect(frame.maxX <= 760)
        #expect(frame.minX >= 40)
        #expect(frame.height >= 240)
        #expect(frame.maxY <= 394)
    }

    @Test("A drag stops at the title bar, the rail, the status bar and the window's right edge")
    func moveBounds() {
        let start = NSRect(x: 300, y: 100, width: 600, height: 400)
        let topLeft = geometry.moved(start, by: NSSize(width: -1000, height: -1000))
        #expect(topLeft.origin == NSPoint(x: 40, y: 40))
        #expect(topLeft.size == start.size)
        let bottomRight = geometry.moved(start, by: NSSize(width: 2000, height: 2000))
        #expect(bottomRight.maxX == 1440)
        #expect(bottomRight.maxY == 874)
        #expect(bottomRight.size == start.size)
    }

    @Test("An edge stops at the minimum size, and the opposite edge stays")
    func minimum() {
        let start = NSRect(x: 300, y: 100, width: 600, height: 400)
        let narrowed = geometry.resized(start, edges: .right, by: NSSize(width: -500, height: 0))
        #expect(narrowed == NSRect(x: 300, y: 100, width: 460, height: 400))
        let fromLeft = geometry.resized(start, edges: .left, by: NSSize(width: 500, height: 0))
        #expect(fromLeft == NSRect(x: 440, y: 100, width: 460, height: 400))
        let lowered = geometry.resized(start, edges: .top, by: NSSize(width: 0, height: 500))
        #expect(lowered == NSRect(x: 300, y: 260, width: 600, height: 240))
        let raised = geometry.resized(start, edges: .bottom, by: NSSize(width: 0, height: -500))
        #expect(raised == NSRect(x: 300, y: 100, width: 600, height: 240))
    }

    @Test("A corner moves its two edges, up to the limits of the window")
    func corner() {
        let start = NSRect(x: 300, y: 100, width: 600, height: 400)
        let frame = geometry.resized(start, edges: [.top, .left], by: NSSize(width: -1000, height: -1000))
        #expect(frame == NSRect(x: 40, y: 40, width: 860, height: 460))
        let other = geometry.resized(start, edges: [.bottom, .right], by: NSSize(width: 2000, height: 2000))
        #expect(other == NSRect(x: 300, y: 100, width: 1140, height: 774))
    }

    @Test("A saved size below the minimum comes back at the minimum")
    func savedTooSmall() {
        let frame = geometry.fit(NSRect(x: 100, y: 100, width: 10, height: 10))
        #expect(frame.size == ScratchPanelGeometry.minimumSize)
    }

    @Test("A window that shrinks shifts the panel before it shrinks it")
    func shiftWhenShrinking() {
        let frame = NSRect(x: 800, y: 300, width: 600, height: 500)
        let shifted = window(1000, 800).fit(frame)
        #expect(shifted == NSRect(x: 400, y: 274, width: 600, height: 500))
    }

    @Test("A window with too little room shrinks the panel, down to the room it has")
    func shrinkWhenNoRoom() {
        let frame = NSRect(x: 100, y: 60, width: 1200, height: 800)
        let shrunk = window(760, 420).fit(frame)
        #expect(shrunk == NSRect(x: 40, y: 40, width: 720, height: 354))
    }

    @Test("A window that grows back leaves the kept frame as the user left it")
    func growBack() {
        let frame = NSRect(x: 800, y: 300, width: 600, height: 500)
        #expect(geometry.fit(frame) == frame)
    }
}

@Suite("Ages in the Scratch history")
struct ScratchHistoryTimeTests {
    private let calendar = Calendar(identifier: .gregorian)
    private let now = Date(timeIntervalSince1970: 1_793_700_000)

    private func age(_ seconds: TimeInterval) -> String {
        ScratchHistoryTime.when(now.addingTimeInterval(-seconds), now: now, calendar: calendar)
    }

    @Test("A session without a transcript and one written just now read now")
    func now_() {
        #expect(ScratchHistoryTime.when(nil, now: now, calendar: calendar) == "now")
        #expect(age(10) == "now")
    }

    @Test("Earlier today reads in minutes and hours")
    func today() throws {
        let noon = try #require(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: now))
        let five = noon.addingTimeInterval(-300)
        #expect(ScratchHistoryTime.when(five, now: noon, calendar: calendar) == "5m")
        let two = noon.addingTimeInterval(-7200)
        #expect(ScratchHistoryTime.when(two, now: noon, calendar: calendar) == "2h")
    }

    @Test("Yesterday, then a date")
    func days() throws {
        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        #expect(ScratchHistoryTime.when(yesterday, now: now, calendar: calendar) == "Yesterday")
        let parts = DateComponents(calendar: calendar, year: 2026, month: 3, day: 28, hour: 12)
        let date = try #require(parts.date)
        #expect(ScratchHistoryTime.when(date, now: now, calendar: calendar).hasPrefix("Mar 28"))
    }
}
