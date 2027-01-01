/// The user's setting of what may keep a machine awake: its agents and automations while they work.
package struct KeepAwake: Sendable, Hashable {
    package var enabled: Bool
    package var onBattery: Bool

    package init(enabled: Bool, onBattery: Bool = true) {
        self.enabled = enabled
        self.onBattery = onBattery
    }
}
