import AppKit

/// A document view that lays its rows out again for a new width, which a plain frame change does not.
protocol ClipWidthDocument: NSView {
    func resize(width: CGFloat)
}

/// A document view that takes a new clip width: it lays itself out again and asks its owner to as well.
package class ClipWidthView: FlippedView, ClipWidthDocument {
    /// Runs when the clip view narrows or widens after the owner laid the rows out.
    var onResize: (() -> Void)?

    func resize(width: CGFloat) {
        setFrameSize(NSSize(width: width, height: frame.height))
        needsLayout = true
        onResize?()
    }
}

/// What a scroll view keeps clear of its scrollers.
package enum ScrollerRoom {
    /// Nothing: the content's own padding keeps its text off the strip, and the scroller lies over the rest.
    case none
    /// The strips, whether or not there is anything to scroll, so the content never changes width: for text
    /// and code that runs to the edge.
    case always
    /// The right strip while the document is taller than the view: for rows that run to the edge in a list
    /// that mostly fits, whose insets stay even until a scroller can show.
    case whileScrolling
}

/// The scroll view of the app: its ``ChromeScroller``s lie over the content and show as they do over a terminal.
package class ChromeScrollView: NSScrollView {
    /// Keeps the document as wide as the clip view when the clip view changes.
    package var tracksContentWidth = false

    /// What the content keeps clear of the scrollers: covered text and clicks that move the content instead.
    package var scrollerRoom = ScrollerRoom.none {
        didSet { tile() }
    }

    /// The content's padding inside the scroll view.
    ///
    /// The clip view stops short of its sides while the scrollers stay at the edge. The document is laid out at
    /// ``contentSize``, as if the scroll view were that much smaller.
    package var clipInsets = NSEdgeInsets() {
        didSet { tile() }
    }

    /// Whether the right strip was kept clear while the document overflowed, at the last tile.
    private var keptRoomForOverflow = false
    /// Whether AppKit is tiling: it can tile again from inside, and only the outer tile insets the clip view.
    private var isTiling = false

    private var overflows: Bool {
        (documentView?.frame.height ?? 0) > frame.height
    }

    /// `scrollWheel(with:)` only reads the position, which does not stand in the way of responsive scrolling.
    override package class var isCompatibleWithResponsiveScrolling: Bool { true }

    override package func scrollWheel(with event: NSEvent) {
        let before = contentView.bounds.origin
        super.scrollWheel(with: event)
        guard contentView.bounds.origin != before else { return }
        (verticalScroller as? ChromeScroller)?.noteUserScrolled()
        (horizontalScroller as? ChromeScroller)?.noteUserScrolled()
    }

    override package func tile() {
        guard !isTiling else {
            super.tile()
            return
        }
        let origin = contentView.bounds.origin
        isTiling = true
        super.tile()
        isTiling = false
        let clip = clearedClipFrame(from: contentView.frame)
        if clip != contentView.frame { contentView.frame = clip }
        // `super.tile()` gave the clip view its full size for a moment, which pulls a view at its end back.
        let kept = contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size)).origin
        if kept != contentView.bounds.origin {
            contentView.setBoundsOrigin(kept)
            reflectScrolledClipView(contentView)
        }
        followContentWidth()
    }

    /// The clip view's `frame` without the padding and what the scrollers need clear.
    private func clearedClipFrame(from frame: NSRect) -> NSRect {
        var clip = frame
        clip.origin.x += clipInsets.left
        clip.origin.y += clipInsets.top
        clip.size.width = max(0, clip.width - clipInsets.left - clipInsets.right)
        clip.size.height = max(0, clip.height - clipInsets.top - clipInsets.bottom)
        switch scrollerRoom {
        case .none:
            break
        case .always:
            clip.size.width = max(0, clip.width - ScrollerMetrics.strip)
            if hasHorizontalScroller { clip.size.height = max(0, clip.height - ScrollerMetrics.strip) }
        case .whileScrolling:
            keptRoomForOverflow = overflows
            if keptRoomForOverflow { clip.size.width = max(0, clip.width - ScrollerMetrics.strip) }
        }
        return clip
    }

    private func followContentWidth() {
        guard tracksContentWidth, contentSize.width > 0, let document = documentView else { return }
        let width = contentSize.width
        guard document.frame.width != width else { return }
        if let document = document as? ClipWidthDocument {
            document.resize(width: width)
        } else {
            document.setFrameSize(NSSize(width: width, height: document.frame.height))
        }
    }

    override package func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        // A document that grew or shrank past the view brings or drops the strip. Narrowed rows only get
        // taller, so this does not flip back.
        if scrollerRoom == .whileScrolling, overflows != keptRoomForOverflow { tile() }
    }

    override package init(frame: NSRect) {
        super.init(frame: frame)
        verticalScroller = ChromeScroller()
        horizontalScroller = ChromeScroller()
        // The scrollers hide themselves by what they have to scroll; AppKit's hiding would flip with the strips.
        autohidesScrollers = false
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

extension NSView {
    /// `rect` (default: the visible part) without the strips the scroll view's scrollers take clicks in.
    ///
    /// The scrollers set their own cursor; the I-beam of the content must not extend under them.
    package func rectClear(ofScrollersIn rect: NSRect? = nil) -> NSRect {
        var result = rect ?? visibleRect
        guard let scroll = enclosingScrollView else { return result }
        for scroller in [scroll.verticalScroller, scroll.horizontalScroller] {
            guard let scroller, !scroller.isHidden, scroller.superview != nil else { continue }
            if let chrome = scroller as? ChromeScroller, !chrome.isScrollable { continue }
            let strip = convert(scroller.bounds, from: scroller)
            if scroller.bounds.height > scroller.bounds.width {
                result.size.width = min(result.width, max(strip.minX - result.minX, 0))
            } else if isFlipped {
                result.size.height = min(result.height, max(strip.minY - result.minY, 0))
            } else {
                let cut = max(strip.maxY - result.minY, 0)
                result.origin.y += cut
                result.size.height = max(result.height - cut, 0)
            }
        }
        return result
    }
}
