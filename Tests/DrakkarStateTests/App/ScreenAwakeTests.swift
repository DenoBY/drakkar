import DrakkarTestSupport
import Testing

@testable import DrakkarState

@MainActor
@Suite("Keep the screen on")
struct ScreenAwakeTests {
    @Test("A click holds the screen, the next one lets it go")
    func toggles() {
        let hold = RecordingSleepHold()
        let screen = ScreenAwake(hold: hold)
        #expect(!screen.isOn && !hold.isHeld)
        screen.toggle()
        #expect(screen.isOn && hold.isHeld)
        screen.toggle()
        #expect(!screen.isOn && !hold.isHeld)
    }

    @Test("A Mac that refuses the hold leaves the switch off")
    func refused() {
        let hold = RecordingSleepHold()
        hold.refuses.withLock { $0 = true }
        let screen = ScreenAwake(hold: hold)
        screen.toggle()
        #expect(!screen.isOn)
    }
}
