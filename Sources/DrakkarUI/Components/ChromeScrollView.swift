import AppKit

/// A scroller in the quiet overlay look in every scroller style: a thin rounded knob, no track.
///
/// Shows the pointing hand over itself. With the system setting "Show scroll bars: Always" it stays
/// visible (legacy style) but is drawn the same subtle way.
final class ChromeScroller: NSScroller {
    private var isHovered = false

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        let options: NSTrackingArea.Options = [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
    }

    /// A scroll invalidates only the old and new `rect(for: .knob)`, but the knob is drawn an inset
    /// off the edge, past that rect: the strip outside it kept the old knob as a thin line.
    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(bounds)
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        guard isHovered else { return }
        Theme.Color.scrollerSlot.nsColor.setFill()
        let width = Theme.Size.scrollerSlot
        NSBezierPath(roundedRect: thin(slotRect, width: width), xRadius: width / 2, yRadius: width / 2).fill()
    }

    override func drawKnob() {
        let width = isHovered ? Theme.Size.scrollerKnobHover : Theme.Size.scrollerKnob
        let rect = thin(self.rect(for: .knob), width: width)
        (isHovered ? Theme.Color.scrollerKnobHover : Theme.Color.scrollerKnob).nsColor.setFill()
        NSBezierPath(roundedRect: rect, xRadius: width / 2, yRadius: width / 2).fill()
    }

    /// `rect` narrowed to `width` across the scroller, kept an inset off the trailing/bottom edge.
    private func thin(_ rect: NSRect, width: CGFloat) -> NSRect {
        let inset = Theme.Size.scrollerInset
        var result = rect
        if bounds.height >= bounds.width {
            result.origin.x = bounds.maxX - width - inset
            result.size.width = width
        } else {
            result.origin.y = bounds.minY + inset
            result.size.height = width
        }
        return result
    }
}

/// A document view that lays its rows out again for a new width, which a plain frame change does not.
protocol ClipWidthDocument: NSView {
    func resize(width: CGFloat)
}

/// A document view that takes a new clip width: it lays itself out again and asks its owner to as well.
package class ClipWidthView: FlippedView, ClipWidthDocument {
    /// Runs when the clip view narrows or widens after the owner laid the rows out, as when the scroller
    /// shows or hides.
    var onResize: (() -> Void)?

    func resize(width: CGFloat) {
        setFrameSize(NSSize(width: width, height: frame.height))
        needsLayout = true
        onResize?()
    }
}

/// The scroll view of the app: its scrollers show the pointing hand, not the cursor of the content below.
package class ChromeScrollView: NSScrollView {
    /// Keeps the document as wide as the clip view, also when the scroller shows or hides later.
    ///
    /// A legacy scroller takes its width from the content, so rows keep equal left and right insets
    /// and a row's highlight ends with its rounded corner before the scroller, not cut under it.
    package var tracksContentWidth = false

    override package func tile() {
        super.tile()
        guard tracksContentWidth, contentSize.width > 0, let document = documentView else { return }
        let width = contentSize.width
        guard document.frame.width != width else { return }
        if let document = document as? ClipWidthDocument {
            document.resize(width: width)
        } else {
            document.setFrameSize(NSSize(width: width, height: document.frame.height))
        }
    }

    override package init(frame: NSRect) {
        super.init(frame: frame)
        verticalScroller = ChromeScroller()
        horizontalScroller = ChromeScroller()
        autohidesScrollers = true
    }

    @available(*, unavailable)
    package required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

extension NSView {
    /// `rect` (default: the visible part) without the strips under the scroll view's scrollers.
    ///
    /// The scrollers set their own cursor; the I-beam of the content must not extend under them.
    package func rectClear(ofScrollersIn rect: NSRect? = nil) -> NSRect {
        var result = rect ?? visibleRect
        guard let scroll = enclosingScrollView else { return result }
        for scroller in [scroll.verticalScroller, scroll.horizontalScroller] {
            guard let scroller, !scroller.isHidden, scroller.superview != nil else { continue }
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
