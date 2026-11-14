import AppKit
import DrakkarCore
import DrakkarUI
import Testing

@Suite("Resizable dialogs")
struct DialogSizingTests {
    @Test("A side keeps the dialog's own length until the user chose a longer one, never past the window")
    func side() {
        #expect(DialogSizing.side(natural: 920, chosen: nil, limit: 1376) == 920)
        #expect(DialogSizing.side(natural: 920, chosen: 700, limit: 1376) == 920)
        #expect(DialogSizing.side(natural: 920, chosen: 1240, limit: 1376) == 1240)
        #expect(DialogSizing.side(natural: 920, chosen: 2000, limit: 1376) == 1376)
        #expect(DialogSizing.side(natural: 920, chosen: 1240, limit: 696) == 696)
    }

    @Test("A split's leading pane keeps its share of the width, never below its default, never past 480")
    func leadingPane() {
        #expect(DialogSizing.leadingPane(320, defaultWidth: 920, bodyWidth: 918) == 320)
        #expect(DialogSizing.leadingPane(320, defaultWidth: 920, bodyWidth: 696) == 320)
        #expect(DialogSizing.leadingPane(320, defaultWidth: 920, bodyWidth: 1148) == 400)
        #expect(DialogSizing.leadingPane(320, defaultWidth: 920, bodyWidth: 2000) == 480)
        #expect(DialogSizing.leadingPane(340, defaultWidth: 760, bodyWidth: 758) == 340)
    }

    @Test("A dragged leading pane stays at its minimum or wider and leaves the other pane its minimum")
    func draggedPane() {
        #expect(DialogSizing.draggedPane(300.4, minimum: 240, trailingMinimum: 360, bodyWidth: 798) == 300)
        #expect(DialogSizing.draggedPane(100, minimum: 240, trailingMinimum: 360, bodyWidth: 798) == 240)
        #expect(DialogSizing.draggedPane(600, minimum: 240, trailingMinimum: 360, bodyWidth: 798) == 438)
        #expect(DialogSizing.draggedPane(600, minimum: 240, trailingMinimum: 360, bodyWidth: 500) == 240)
    }

    @Test("Commit gives the message a quarter of the extra height up to 180, the files and the diff the rest")
    func commitHeights() {
        let short = CommitLayout(width: 918, spare: -90, isFirstCommit: false)
        #expect(short.splitHeight < 300 && short.messageHeight < 100)
        #expect(short.splitHeight + short.messageHeight == 310)
        let shortest = CommitLayout(width: 918, spare: -1000, isFirstCommit: false)
        #expect(shortest.splitHeight == 120 && shortest.messageHeight == 56)
        let regular = CommitLayout(width: 918, spare: 0, isFirstCommit: false)
        #expect(regular.splitHeight == 300)
        #expect(regular.messageHeight == 100)
        #expect(regular.listWidth == 320)
        let taller = CommitLayout(width: 918, spare: 200, isFirstCommit: false)
        #expect(taller.messageHeight == 150)
        #expect(taller.splitHeight == 450)
        let tallest = CommitLayout(width: 918, spare: 800, isFirstCommit: false)
        #expect(tallest.messageHeight == 180)
        #expect(tallest.splitHeight == 1020)
        let first = CommitLayout(width: 818, spare: 800, isFirstCommit: true)
        #expect(first.messageHeight == 180)
        #expect(first.splitHeight == 932)
        #expect(first.listWidth == 320)
    }

    @Test("Commit's file tree keeps its share of a wider window, at most 480; the diff takes the rest")
    func commitWidths() {
        #expect(CommitLayout(width: 1238, spare: 0, isFirstCommit: false).listWidth == 432)
        #expect(CommitLayout(width: 1800, spare: 0, isFirstCommit: false).listWidth == 480)
    }
}

/// Sizes kept as the app store keeps them, with a count of the writes.
@MainActor
private final class SizeMemory: DialogSizeMemory {
    var dialogSizes: [String: DialogSize] = [:]
    var writes = 0

    func resizeDialog(_ dialog: String, to size: DialogSize?) {
        dialogSizes[dialog] = size
        writes += 1
    }
}

/// A body `needed` tall that remembers the height it was given.
@MainActor
private final class TallBody: NSView, DialogBody {
    let needed: CGFloat
    /// False as for a form whose list is closed.
    var stretches = true

    init(needed: CGFloat) {
        self.needed = needed
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func height(forWidth width: CGFloat) -> CGFloat { needed }

    var stretchesHeight: Bool { stretches }
}

/// A window with a resizable dialog and the memory its host keeps sizes in.
@MainActor
private struct Shown {
    let window: NSWindow
    let host: OverlayHost
    let dialog: DialogView
    let body: TallBody
    let memory: SizeMemory

    init(window size: NSSize = NSSize(width: 1440, height: 900), kept: DialogSize? = nil, key: DialogSizeKey? = .push)
        throws
    {
        window = OffscreenWindow(size: size, styleMask: [.titled, .resizable])
        host = try #require(OverlayHost.of(window))
        memory = SizeMemory()
        if let kept { memory.dialogSizes[DialogSizeKey.push.rawValue] = kept }
        host.dialogSizes = memory
        body = TallBody(needed: 300)
        dialog = DialogView(title: "Push", width: 760, body: body, hint: [], buttons: [], sizeKey: key)
        dialog.show(in: window)
        dialog.layoutSubtreeIfNeeded()
    }

    /// The view the window finds at `point` of the host, as it does for a click.
    func hit(_ point: NSPoint) -> NSView? {
        host.hitTest(host.convert(point, to: host.superview))
    }

    /// The resize zone at `point` of the host.
    func zone(at point: NSPoint) throws -> NSView {
        let view = try #require(hit(point))
        #expect(String(describing: type(of: view)) == "DialogResizeZone")
        return view
    }

    /// Drags the zone at `point` by `offset`, right and down positive, and lets go after `whileHeld` ran.
    func drag(at point: NSPoint, by offset: NSSize, whileHeld: () -> Void = {}) throws {
        let zone = try zone(at: point)
        let start = host.convert(point, to: nil)
        zone.mouseDown(with: try event(.leftMouseDown, at: start))
        let end = NSPoint(x: start.x + offset.width, y: start.y - offset.height)
        zone.mouseDragged(with: try event(.leftMouseDragged, at: end))
        whileHeld()
        zone.mouseUp(with: try event(.leftMouseUp, at: end))
        dialog.layoutSubtreeIfNeeded()
    }

    /// Double-clicks the zone at `point`.
    func doubleClick(at point: NSPoint) throws {
        let zone = try zone(at: point)
        let location = host.convert(point, to: nil)
        zone.mouseDown(with: try event(.leftMouseDown, at: location, clicks: 2))
        zone.mouseUp(with: try event(.leftMouseUp, at: location, clicks: 2))
    }

    private func event(_ type: NSEvent.EventType, at location: NSPoint, clicks: Int = 1) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: clicks,
                pressure: 1
            )
        )
    }

    /// True when the card's centre is the host's, give or take the rounding of its origin.
    var isCentred: Bool {
        abs(dialog.frame.midX - host.bounds.midX) <= 1 && abs(dialog.frame.midY - host.bounds.midY) <= 1
    }
}

@MainActor
@Suite("Resizing a dialog")
struct DialogResizeTests {
    @Test("A dialog opens at its default size until a size is kept, then at the kept one, centred")
    func opensAtKeptSize() throws {
        let plain = try Shown()
        let natural = plain.dialog.frame.size
        #expect(natural.width == 760)
        let kept = try Shown(kept: DialogSize(width: 1000, height: 600))
        #expect(kept.dialog.frame.size == NSSize(width: 1000, height: 600))
        #expect(kept.isCentred)
    }

    @Test("A kept size smaller than this time's default opens at the default; a bigger window than it allows fits")
    func keptSizeLimits() throws {
        let natural = try Shown().dialog.frame.size
        let smaller = try Shown(kept: DialogSize(width: 500, height: 100))
        #expect(smaller.dialog.frame.size == natural)
        let mixed = try Shown(kept: DialogSize(width: 1000, height: 100))
        #expect(mixed.dialog.frame.size == NSSize(width: 1000, height: natural.height))
        let huge = try Shown(kept: DialogSize(width: 4000, height: 4000))
        #expect(huge.dialog.frame.size == NSSize(width: 1440 - 64, height: huge.host.bounds.height - 64))
    }

    @Test("A fixed dialog has no resize zones; a resizable one has them past its edges and corners")
    func zones() throws {
        let fixed = try Shown(key: nil)
        let frame = fixed.dialog.frame
        let outside = fixed.hit(NSPoint(x: frame.maxX + 3, y: frame.midY))
        #expect(outside.map { String(describing: type(of: $0)) } == "ClickCatcher")
        let resizable = try Shown()
        let card = resizable.dialog.frame
        for point in [
            NSPoint(x: card.maxX + 3, y: card.midY), NSPoint(x: card.minX - 3, y: card.midY),
            NSPoint(x: card.midX, y: card.minY - 3), NSPoint(x: card.midX, y: card.maxY + 3),
            NSPoint(x: card.maxX + 3, y: card.maxY + 3), NSPoint(x: card.minX + 4, y: card.minY + 4),
        ] {
            _ = try resizable.zone(at: point)
        }
        // Past the 2-point band over the border the card's own views get the click.
        let inside = resizable.hit(NSPoint(x: card.maxX - 4, y: card.midY))
        #expect(inside.map { String(describing: type(of: $0)) } != "DialogResizeZone")
    }

    @Test("Dragging an edge grows the card on both sides, kept only when the drag ends")
    func dragEdge() throws {
        let shown = try Shown()
        let natural = shown.dialog.frame.size
        let card = shown.dialog.frame
        try shown.drag(at: NSPoint(x: card.maxX + 2, y: card.midY), by: NSSize(width: 60, height: 0)) {
            #expect(shown.dialog.frame.width == natural.width + 120)
            #expect(shown.isCentred)
            #expect(shown.memory.writes == 0)
        }
        #expect(shown.memory.writes == 1)
        let bottom = shown.dialog.frame
        try shown.drag(at: NSPoint(x: bottom.midX, y: bottom.maxY + 2), by: NSSize(width: 0, height: 50))
        #expect(shown.dialog.frame.height == natural.height + 100)
        let kept = DialogSize(width: natural.width + 120, height: natural.height + 100)
        #expect(shown.memory.dialogSizes["push"] == kept)
    }

    @Test("A body given extra height by a taller card lays out into all of it")
    func bodyStretches() throws {
        let shown = try Shown(kept: DialogSize(width: 1000, height: 700))
        #expect(shown.body.frame.height > shown.body.needed)
        #expect(shown.body.frame.width == 998)
    }

    @Test("A drag never makes the card smaller than its default nor bigger than the window allows")
    func dragLimits() throws {
        let shown = try Shown()
        let natural = shown.dialog.frame.size
        let card = shown.dialog.frame
        try shown.drag(at: NSPoint(x: card.minX - 2, y: card.midY), by: NSSize(width: 200, height: 0))
        #expect(shown.dialog.frame.size == natural)
        #expect(shown.memory.dialogSizes["push"] == nil)
        let again = shown.dialog.frame
        try shown.drag(at: NSPoint(x: again.minX - 2, y: again.minY - 2), by: NSSize(width: -2000, height: -2000))
        #expect(shown.dialog.frame.size == NSSize(width: 1440 - 64, height: shown.host.bounds.height - 64))
    }

    @Test("A double click on a zone goes back to the default size and forgets the kept one")
    func doubleClickResets() throws {
        let shown = try Shown(kept: DialogSize(width: 1000, height: 600))
        let card = shown.dialog.frame
        try shown.doubleClick(at: NSPoint(x: card.maxX + 2, y: card.midY))
        #expect(shown.dialog.frame.width == 760)
        #expect(shown.isCentred)
        #expect(shown.memory.dialogSizes["push"] == nil)
    }

    @Test("A smaller window squeezes the card but leaves the kept size, which comes back as the window grows")
    func windowShrinks() throws {
        let kept = DialogSize(width: 1000, height: 600)
        let shown = try Shown(kept: kept)
        shown.window.setContentSize(NSSize(width: 800, height: 500))
        #expect(shown.dialog.frame.width == 736)
        #expect(shown.isCentred)
        #expect(shown.memory.dialogSizes["push"] == kept)
        shown.window.setContentSize(NSSize(width: 1440, height: 900))
        #expect(shown.dialog.frame.size == NSSize(width: 1000, height: 600))
    }

    @Test("Widening a squeezed card keeps the kept height the window has no room for")
    func widenSqueezed() throws {
        let shown = try Shown(kept: DialogSize(width: 1000, height: 600))
        shown.window.setContentSize(NSSize(width: 1440, height: 500))
        shown.dialog.layoutSubtreeIfNeeded()
        #expect(shown.dialog.frame.height == 436)
        let card = shown.dialog.frame
        try shown.drag(at: NSPoint(x: card.maxX + 2, y: card.midY), by: NSSize(width: 20, height: 0))
        #expect(shown.memory.dialogSizes["push"] == DialogSize(width: 1040, height: 600))
        shown.window.setContentSize(NSSize(width: 1440, height: 900))
        #expect(shown.dialog.frame.size == NSSize(width: 1040, height: 600))
    }

    @Test("A body with nothing to stretch keeps its height and the kept one through any drag")
    func dragWithoutStretch() throws {
        let shown = try Shown(kept: DialogSize(width: 1000, height: 600))
        shown.body.stretches = false
        shown.dialog.bodyDidResize()
        shown.dialog.layoutSubtreeIfNeeded()
        let natural = shown.dialog.frame.height
        #expect(natural < 600)
        let card = shown.dialog.frame
        try shown.drag(at: NSPoint(x: card.maxX + 2, y: card.maxY + 2), by: NSSize(width: 20, height: 40))
        #expect(shown.dialog.frame.size == NSSize(width: 1040, height: natural))
        #expect(shown.memory.dialogSizes["push"] == DialogSize(width: 1040, height: 600))
        shown.body.stretches = true
        shown.dialog.bodyDidResize()
        #expect(shown.dialog.frame.size == NSSize(width: 1040, height: 600))
    }
}
