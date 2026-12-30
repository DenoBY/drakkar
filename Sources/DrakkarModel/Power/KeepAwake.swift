/// The user's setting of what may keep a machine awake: its agents and automations while they work.
package struct KeepAwake: Sendable, Hashable {
    package var enabled: Bool
    /// Whether it holds on battery too; without it the machine sleeps there as usual.
    package var onBattery: Bool

    package init(enabled: Bool, onBattery: Bool = true) {
        self.enabled = enabled
        self.onBattery = onBattery
    }
}
