import AppKit

/// A document view that lays its rows out again for a new width, which a plain frame change does not.
protocol ClipWidthDocument: NSView {
    func resize(width: CGFloat)
}

/// What a scroll view keeps clear of its scrollers.
package enum ScrollerRoom {
    /// Nothing: the content's own padding keeps its text off the strip, and the scroller lies over the rest.
    case none
    /// The right strip, whether or not there is anything to scroll, so the content never changes width, and the
    /// bottom strip while the document is wider than the view: for a text field whose text runs to the edge.
    case always
    /// Only the bottom strip, while the document is wider than the view: for rows that keep their text off the
    /// right edge by themselves and scroll sideways.
    case sideways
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

    /// The strips kept clear at the last tile.
    private var keptStrips = KeptStrips(right: false, bottom: false)
    /// Whether a tile is under way.
    private var isTiling = false
    private var needsAnotherTile = false
    private var isRetiling = false
    /// Passes one tile takes at most: a document that follows the clip view settles in the second.
    private static let tilePasses = 3

    private struct KeptStrips: Equatable {
        let right: Bool
        let bottom: Bool
    }

    /// The strips to keep clear for the document as it is now.
    private var stripsNow: KeptStrips {
        let document = documentView?.frame.size ?? .zero
        let right: Bool
        switch scrollerRoom {
        case .none, .sideways: right = false
        case .always: right = true
        case .whileScrolling: right = document.height > frame.height
        }
        let shown = frame.width - clipInsets.left - clipInsets.right - (right ? ScrollerMetrics.strip : 0)
        let roomBelow = scrollerRoom == .always || scrollerRoom == .sideways
        let bottom = roomBelow && hasHorizontalScroller && document.width > shown
        return KeptStrips(right: right, bottom: bottom)
    }

    /// `scrollWheel(with:)` only reads the position, which does not stand in the way of responsive scrolling.
    override package class var isCompatibleWithResponsiveScrolling: Bool { true }

    override package func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        if event.scrollingDeltaY != 0 { (verticalScroller as? ChromeScroller)?.noteUserScrolled() }
        if event.scrollingDeltaX != 0 { (horizontalScroller as? ChromeScroller)?.noteUserScrolled() }
    }

    override package func tile() {
        // AppKit and the document's owners tile again from inside a tile: the pass under way takes that in.
        guard !isTiling else {
            needsAnotherTile = true
            return
        }
        isTiling = true
        let origin = contentView.bounds.origin
        for _ in 0..<Self.tilePasses {
            needsAnotherTile = false
            super.tile()
            // `super.tile()` gives the clip view its full size, and a document that follows it may grow for a moment.
            clearClip()
            if !needsAnotherTile, stripsNow == keptStrips { break }
        }
        // The full size for a moment pulled a view at its end back.
        let kept = contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size)).origin
        if kept != contentView.bounds.origin { contentView.setBoundsOrigin(kept) }
        isTiling = false
        reflectScrolledClipView(contentView)
        followContentWidth()
    }

    /// Takes the padding and what the scrollers need clear off the clip view: the right strip first, as a document
    /// that follows the clip view's width only then shows whether it is wider than the view.
    private func clearClip() {
        var clip = contentView.frame
        clip.origin.x += clipInsets.left
        clip.origin.y += clipInsets.top
        clip.size.width = max(0, clip.width - clipInsets.left - clipInsets.right)
        clip.size.height = max(0, clip.height - clipInsets.top - clipInsets.bottom)
        if stripsNow.right { clip.size.width = max(0, clip.width - ScrollerMetrics.strip) }
        if clip != contentView.frame { contentView.frame = clip }
        keptStrips = stripsNow
        guard keptStrips.bottom else { return }
        clip.size.height = max(0, clip.height - ScrollerMetrics.strip)
        contentView.frame = clip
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
        // A document that grew or shrank past the view brings or drops a strip, once for each such change.
        guard !isTiling, !isRetiling, stripsNow != keptStrips else { return }
        isRetiling = true
        tile()
        isRetiling = false
    }

    override package init(frame: NSRect) {
        super.init(frame: frame)
        verticalScroller = ChromeScroller()
        horizontalScroller = ChromeScroller()
        // The scrollers hide themselves by what they have to scroll; AppKit's hiding would flip with the strips.
        autohidesScrollers = false
        stopsAtEnds()
        // AppKit's background view grows past the frame by what the clip view gives up.
        clipsToBounds = true
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

extension NSScrollView {
    /// Stops the content dead at its ends: it does not stretch past them and spring back.
    package func stopsAtEnds() {
        verticalScrollElasticity = .none
        horizontalScrollElasticity = .none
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
