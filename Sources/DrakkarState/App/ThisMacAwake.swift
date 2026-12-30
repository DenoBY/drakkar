import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import Observation

/// This Mac's host keeping the Mac awake while the Mac's own agents and automation runs work: the user's setting goes
/// to the host (`power.keepAwake`), and what the host tells of it (`power.status`) comes back for the line under the
/// setting.
///
/// The host counts only its own machine's work: the servers' agents never need this Mac awake.
@MainActor
@Observable
package final class ThisMacAwake {
    /// What this Mac's host told last; `nil` until it told anything.
    package private(set) var status: AwakeStatus?
    @ObservationIgnored private let power: HostPower
    @ObservationIgnored private let settings: AsyncStream<KeepAwake>.Continuation
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The setting last sent, so a change of another setting sends nothing; `nil` again after the host did not take it.
    @ObservationIgnored private var told: KeepAwake?
    /// The user's setting as the window has it.
    @ObservationIgnored private var wanted: KeepAwake?
    /// True once the app quits: nothing is followed or sent any more.
    @ObservationIgnored private(set) var isStopped = false

    private static let log = DrakkarLog(.system)

    /// - Parameter client: This Mac's host.
    init(client: HostClient) {
        let power = HostPower(client: client)
        self.power = power
        // One call at a time, in order; of quick changes only the last waits, as the earlier ones no longer matter.
        let (settings, continuation) = AsyncStream.makeStream(of: KeepAwake.self, bufferingPolicy: .bufferingNewest(1))
        self.settings = continuation
        sending = Task { [weak self] in
            for await setting in settings {
                do {
                    _ = try await power.keepAwake(setting)
                } catch {
                    Self.log.error("This Mac's host did not take Keep awake", error: error)
                    self?.notTaken(setting)
                }
            }
        }
    }

    isolated deinit {
        settings.finish()
        sending?.cancel()
        following?.cancel()
    }

    /// Follows what this Mac's host tells of keeping the Mac awake, until ``stop()``.
    func follow() {
        guard following == nil, !isStopped else { return }
        let statuses = power.statuses()
        following = Task { [weak self] in
            for await status in statuses {
                self?.take(status)
            }
        }
    }

    /// Tells this Mac's host the user's setting, after every one told before; the same setting again tells nothing.
    func keepAwake(_ setting: KeepAwake) {
        wanted = setting
        guard told != setting, !isStopped else { return }
        told = setting
        settings.yield(setting)
    }

    /// Stops following the host's status and sending it the setting, before the app quits.
    func stop() {
        isStopped = true
        following?.cancel()
        following = nil
    }

    /// Takes what the host told; a setting it did not take goes again once it tells anything.
    private func take(_ status: AwakeStatus) {
        self.status = status
        guard told == nil, let wanted else { return }
        if status.enabled != wanted.enabled || status.onBattery.map({ $0 != wanted.onBattery }) == true {
            keepAwake(wanted)
        }
    }

    /// Forgets that `setting` was told: the host did not take it.
    private func notTaken(_ setting: KeepAwake) {
        if told == setting { told = nil }
    }
}

extension AppStore {
    /// Sends this Mac's host the setting Keep this Mac awake now, and again whenever it changes, and follows what the
    /// host tells of it; nothing once the app quits.
    func followAwake() {
        guard !thisMacAwake.isStopped else { return }
        thisMacAwake.follow()
        let setting = withObservationTracking {
            settings.keepAwake
        } onChange: { [weak self] in
            Task { @MainActor in self?.followAwake() }
        }
        thisMacAwake.keepAwake(setting)
    }

    /// The agents at work in the servers' places open in the windows, by machine, their background work too, as this
    /// Mac's host counts its own; an agent that waits only for the workspaces it created does not count, theirs do.
    ///
    /// They never keep this Mac awake: Settings says they don't need it.
    package var serverAgentsAtWork: [HostID: Int] {
        var counts: [HostID: Int] = [:]
        for store in placeStores {
            let working = store.tabs.flatMap(\.orderedPanes).count { pane in
                let status = pane.displayStatus
                return pane.kind.isAgent && (status == .working || status.isWaiting) && !status.waitsOnlyForWorkspaces
            }
            if working > 0 { counts[store.place.hostId, default: 0] += working }
        }
        return counts
    }
}
