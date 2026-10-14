import AppKit

/// A scroller that shows the pointing hand over its track and knob.
final class ChromeScroller: NSScroller {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

/// The scroll view of the app: its scrollers show the pointing hand, not the cursor of the content below.
package class ChromeScrollView: NSScrollView {
    override package init(frame: NSRect) {
        super.init(frame: frame)
        verticalScroller = ChromeScroller()
        horizontalScroller = ChromeScroller()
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
