import AppKit
import DrakkarProtocol
import DrakkarTestSupport
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
struct TerminalCoverViewTests {
    private func texts(_ view: NSView) -> [String] {
        view.subviews.flatMap { texts($0) } + [(view as? NSTextField)?.stringValue].compactMap(\.self)
    }

    @Test(
        arguments: [
            (DeviceKind.iPhone, "iPhone"), (.iPad, "iPad"), (DeviceKind(rawValue: "Watch"), "device"), (nil, "device"),
        ] as [(DeviceKind?, String)]
    )
    func saysWhoControlsTheTerminalAndHidesItWhole(device: DeviceKind?, word: String) throws {
        let view = TerminalCoverView()
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.show(TerminalCover(device: device, stage: .controlled))
        view.layoutSubtreeIfNeeded()
        #expect(texts(view) == ["Controlled from \(word)", "Click or press any key to take it back."])
        #expect(view.hitTest(NSPoint(x: 300, y: 200)) === view)
        #expect(view.background != nil)
        view.show(TerminalCover(stage: .arriving))
        #expect(!view.isHidden)
        #expect(texts(view).isEmpty)
        view.show(nil)
        #expect(view.isHidden)
    }

    @Test func aClickTakesTheTerminalBackAndTheWheelDoesNot() throws {
        let view = TerminalCoverView()
        var presses = 0
        view.onPress = { presses += 1 }
        let wheel = try #require(
            CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 9, wheel2: 0, wheel3: 0)
        )
        view.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        #expect(presses == 0)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )
        )
        view.mouseDown(with: click)
        #expect(presses == 1)
    }
}
