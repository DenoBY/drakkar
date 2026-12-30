import DrakkarModel
import DrakkarProtocol

/// Keeps the machine awake while its own work goes on, when the user's setting asks for it, and lets it sleep a while
/// after the work stops: the pause covers the gaps between an agent's turns, so the hold does not flap.
///
/// An agent that waits for an answer a paired phone may give holds it too.
///
/// A process that ends releases its hold with it, so a crashed host never keeps the machine awake.
final class AwakeKeeper {
    /// What works on the machine.
    var work = MachineWork()
    /// The status the `machine` topic last told.
    var told: AwakeStatus?
    private(set) var setting: KeepAwake
    private let hold: (any SleepHold)?
    let lid: (any LidState)?
    let power: (any PowerSource)?
    private let releaseDelay: Duration
    private var heldFor: String?
    /// The release due after the delay, by its number: a later change makes an earlier one stale.
    private var dueRelease: Int?
    private var releases = 0

    /// - Parameters:
    ///   - hold: The machine's hold, `nil` for a machine that does not sleep on its own.
    ///   - lid: The machine's lid, `nil` for a machine that tells nothing of one.
    ///   - power: The machine's power, `nil` for a machine that tells nothing of it.
    ///   - setting: The user's setting.
    ///   - releaseDelay: How long nothing has to work before the hold goes.
    init(
        hold: (any SleepHold)?,
        lid: (any LidState)? = nil,
        power: (any PowerSource)? = nil,
        setting: KeepAwake,
        releaseDelay: Duration
    ) {
        self.hold = hold
        self.lid = lid
        self.power = power
        self.setting = setting
        self.releaseDelay = releaseDelay
    }

    deinit {
        if heldFor != nil { hold?.release() }
    }

    /// Whether the setting lets work hold the machine by the power it runs from now.
    private var mayHold: Bool {
        setting.enabled && (setting.onBattery || power?.current != .battery)
    }

    /// What the host tells of it, with what closing the machine's lid does and what powers it.
    var status: AwakeStatus {
        let power = power?.current
        return AwakeStatus(
            enabled: setting.enabled,
            canHold: hold != nil,
            holding: heldFor != nil,
            agents: work.agents,
            runs: work.runCount,
            waiting: work.waiting > 0 ? work.waiting : nil,
            lid: lid?.current,
            power: power,
            onBattery: power?.hasBattery == true ? setting.onBattery : nil
        )
    }

    /// Changes the user's setting; ``settle()`` applies it.
    func set(_ setting: KeepAwake) {
        self.setting = setting
    }

    /// Holds the machine while it works and the setting is on, and lets it go at once when the setting is off, or off
    /// on battery and the machine runs from it.
    ///
    /// A hold the machine refused is asked for again at the next change.
    /// - Returns: The release to make with ``release(_:)`` after `delay`, once the work stopped; `nil` when none is
    ///   due.
    func settle() -> (ticket: Int, delay: Duration)? {
        guard let hold else { return nil }
        if mayHold, work.isBusy {
            dueRelease = nil
            let reason = reason
            if heldFor != reason { heldFor = hold.hold(reason: reason) ? reason : nil }
            return nil
        }
        guard heldFor != nil else { return nil }
        guard mayHold, releaseDelay > .zero else {
            releaseNow()
            return nil
        }
        guard dueRelease == nil else { return nil }
        releases += 1
        dueRelease = releases
        return (releases, releaseDelay)
    }

    /// Lets the machine sleep, unless work came back since the release was asked for.
    ///
    /// - Returns: True when the hold went.
    func release(_ ticket: Int) -> Bool {
        guard dueRelease == ticket else { return false }
        releaseNow()
        return true
    }

    private func releaseNow() {
        dueRelease = nil
        heldFor = nil
        hold?.release()
    }

    /// Why the machine is held, as its list of what keeps it awake names it.
    private var reason: String {
        var parts: [String] = []
        if work.agents > 0 { parts.append(plural(work.agents, "agent") + " working") }
        if work.waiting > 0 { parts.append(plural(work.waiting, "agent") + " waiting for you") }
        if work.runCount > 0 {
            parts.append(plural(work.runCount, "automation") + " running")
        }
        return "Drakkar: " + parts.joined(separator: ", ")
    }
}
