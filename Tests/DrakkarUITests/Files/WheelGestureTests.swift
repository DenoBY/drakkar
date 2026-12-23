import AppKit
import Testing

@testable import DrakkarUI

@Suite("The axis of a scroll gesture")
struct WheelGestureTests {
    @Test("A gesture keeps the axis of its first move until its momentum ends")
    func keepsAxis() {
        var gesture = WheelGesture()
        #expect(gesture.axis(of: .init(x: 0, y: 0, phase: .began)) == nil)
        #expect(gesture.axis(of: .init(x: 5, y: 1, phase: .changed)) == .horizontal)
        #expect(gesture.axis(of: .init(x: 1, y: 9, phase: .changed)) == .horizontal)
        #expect(gesture.axis(of: .init(x: 0, y: 0, phase: .ended)) == .horizontal)
        #expect(gesture.axis(of: .init(x: 0, y: 3, momentum: .changed)) == .horizontal)
        #expect(gesture.axis(of: .init(x: 0, y: 0, momentum: .ended)) == .horizontal)
        #expect(gesture.axis(of: .init(x: 1, y: 4, phase: .began)) == .vertical)
        #expect(gesture.axis(of: .init(x: 9, y: 0, phase: .changed)) == .vertical)
    }

    @Test("Fingers rested and lifted without a move leave the gesture to the page around")
    func restedFingers() {
        var gesture = WheelGesture()
        #expect(gesture.axis(of: .init(x: 0, y: 0, phase: .mayBegin)) == nil)
        #expect(gesture.axis(of: .init(x: 0, y: 0, phase: .cancelled)) == .vertical)
    }

    @Test("A mouse wheel without phases goes by each of its events")
    func wheelWithoutPhases() {
        var gesture = WheelGesture()
        #expect(gesture.axis(of: .init(x: 6, y: 0)) == .horizontal)
        #expect(gesture.axis(of: .init(x: 0, y: 6)) == .vertical)
    }
}
