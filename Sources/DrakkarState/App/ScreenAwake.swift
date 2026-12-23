import DrakkarModel
import Observation

/// The user's switch that keeps this Mac's screen on, and with it the Mac awake and unlocked, whatever its agents do.
///
/// It is off at every launch: forgotten on, it would drain the battery.
@MainActor
@Observable
package final class ScreenAwake {
    package private(set) var isOn = false
    @ObservationIgnored private let hold: (any SleepHold)?

    init(hold: (any SleepHold)?) {
        self.hold = hold
    }

    package func toggle() {
        guard let hold else { return }
        if isOn {
            hold.release()
            isOn = false
        } else {
            isOn = hold.hold(reason: "Drakkar: screen kept on")
        }
    }
}
