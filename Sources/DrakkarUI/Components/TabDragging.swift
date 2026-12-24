import AppKit

/// A tab being dragged along a row of tabs to a new place: a project's tab strip, the title bar's project tabs.
struct TabDrag<Tab> {
    let tab: Tab
    /// Where along the tab the mouse holds it.
    let grip: CGFloat
    /// The tab's place in the row when the drag began, where Esc returns it.
    let origin: Int
    /// The left edge of the dragged tab, following the mouse.
    var x: CGFloat
    /// The place in the row it would drop at.
    var target: Int

    /// Starts dragging `tab`, at place `index` and laid out at `frame`, pressed at `x` along the row.
    init(tab: Tab, at index: Int, frame: NSRect, pressedAt x: CGFloat) {
        self.tab = tab
        grip = min(max(0, x - frame.minX), frame.width)
        origin = index
        self.x = frame.minX
        target = index
    }

    /// Aims the dragged tab, at place `index` of the row laid out at `natural`, with its left edge at `left`, at
    /// a place within `span`; true when the place changed.
    ///
    /// The dragged tab passes another once its middle is past the middle of the room both take.
    mutating func aim(left: CGFloat, within span: ClosedRange<Int>, natural: [NSRect], index: Int) -> Bool {
        let width = natural[index].width
        var start = natural[span.lowerBound].minX
        var aimed = span.lowerBound
        for other in span where other != index {
            let otherWidth = natural[other].width
            if left + width / 2 > start + (otherWidth + width) / 2 { aimed += 1 }
            start += otherWidth
        }
        defer { target = aimed }
        return aimed != target
    }

    /// Frames of the row laid out at `natural`: the dragged tab, at place `index`, where the mouse holds it and
    /// the others in order around the place it would drop at.
    func frames(natural: [NSRect], index: Int) -> [NSRect] {
        guard target < natural.count else { return natural }
        var order = Array(natural.indices)
        order.remove(at: index)
        order.insert(index, at: target)
        var frames = natural
        var left: CGFloat = 0
        for slot in order {
            frames[slot].origin.x = left
            left += natural[slot].width
        }
        frames[index].origin.x = x
        return frames
    }
}

/// A tab just dropped and where every tab was seen as it was let go, for the slide into their places.
struct TabLanding<Tab> {
    let tab: Tab
    private let shown: [AnyHashable: CGFloat]
    private let key: (Tab) -> AnyHashable

    /// Notes `tab` dropped, the left edge of every tab as seen in `shown`.
    init(tab: Tab, shown: [(tab: Tab, x: CGFloat)]) where Tab: AnyObject {
        self.init(tab: tab, shown: shown) { ObjectIdentifier($0) }
    }

    init(tab: Tab, shown: [(tab: Tab, x: CGFloat)]) where Tab: Hashable {
        self.init(tab: tab, shown: shown) { $0 }
    }

    private init(tab: Tab, shown: [(tab: Tab, x: CGFloat)], key: @escaping (Tab) -> AnyHashable) {
        self.tab = tab
        self.key = key
        self.shown = Dictionary(shown.map { (key($0.tab), $0.x) }) { first, _ in first }
    }

    /// Slides each of `views`, the button of `tab(view)`, from where it was seen into its frame, where it already is.
    ///
    /// Nothing waits for the slide: in a window off the current Space or on a sleeping display it never runs.
    func slide<View: NSView>(_ views: [View], tab: (View) -> Tab?) {
        for view in views {
            guard let shownTab = tab(view), let x = shown[key(shownTab)], x != view.frame.minX
            else { continue }
            let slide = CABasicAnimation(keyPath: "position.x")
            slide.isAdditive = true
            slide.fromValue = x - view.frame.minX
            slide.toValue = 0
            slide.duration = TabSlide.duration
            slide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            view.layer?.add(slide, forKey: "slide")
        }
    }
}

/// How tabs move around one dragged along their row, as a browser's tab strip does.
enum TabSlide {
    /// How long the other tabs take to slide aside for a dragged one, and the dropped one to settle.
    static let duration: TimeInterval = 0.15

    /// Puts `views` at `frames`; all but `dragged` slide there when `animated`.
    static func place(_ views: [NSView], at frames: [NSRect], animated: Bool, dragged: NSView?) {
        for (view, frame) in zip(views, frames) where view.frame != frame {
            if animated, view !== dragged {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = duration
                    view.animator().frame = frame
                }
            } else {
                view.frame = frame
            }
        }
    }
}

/// A press on a tab followed in a loop of its own until the mouse is up: the row is the whole drop target and
/// Esc must cancel.
@MainActor
enum TabPress {
    /// Hands every mouse move, the release and keys of the press to `handle` until it returns true.
    ///
    /// While `isDragging` the loop wakes every frame and calls `followEdge` with the mouse's window x, so a tab
    /// held at a cut edge keeps the row moving; a mouse moving at the edge sends events faster than that, and the
    /// row still takes one step a frame.
    static func track(
        in window: NSWindow,
        from mouseDown: NSEvent,
        isDragging: () -> Bool,
        followEdge: (CGFloat) -> Void,
        handle: (NSEvent) -> Bool
    ) {
        var mouse = mouseDown.locationInWindow.x
        var lastEdgeStep = Date.distantPast
        func stepEdge() {
            lastEdgeStep = Date()
            followEdge(mouse)
        }
        while true {
            let wake = isDragging() ? Date(timeIntervalSinceNow: TabOverflowMetrics.edgeFrame) : Date.distantFuture
            guard
                let event = window.nextEvent(
                    matching: [.leftMouseDragged, .leftMouseUp, .keyDown],
                    until: wake,
                    inMode: .eventTracking,
                    dequeue: true
                )
            else {
                stepEdge()
                continue
            }
            if event.type == .leftMouseDragged { mouse = event.locationInWindow.x }
            if handle(event) { return }
            if event.type == .leftMouseDragged, -lastEdgeStep.timeIntervalSinceNow >= TabOverflowMetrics.edgeFrame {
                stepEdge()
            }
        }
    }
}
