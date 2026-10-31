import AppKit
import Testing

@testable import DrakkarUI

@MainActor
@Suite("Menu anchor")
struct MenuAnchorTests {
    @Test("Only a view in a window takes the box, whichever was made last")
    func onlyViewInWindowTakesBox() {
        let box = MenuAnchorBox()
        let shown = MenuAnchorView()
        shown.box = box
        let window = OffscreenWindow(size: NSSize(width: 100, height: 100), styleMask: [])
        window.contentView?.addSubview(shown)
        #expect(box.view === shown)

        // The variant ViewThatFits measures but does not show: made later, never in a window.
        let measured = MenuAnchorView()
        measured.box = box
        measured.viewDidMoveToWindow()
        #expect(box.view === shown)
        #expect(box.view?.window === window)
    }
}
