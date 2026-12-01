import DrakkarState
import DrakkarUI

/// Tells Settings › General why this Mac is kept awake now: from what this Mac's host tells, with the agents at work
/// in the servers' places beside, which never need this Mac awake.
@MainActor
package final class SettingsAwake {
    private weak var app: AppStore?
    private weak var settings: SettingsModel?
    /// What closing the lid does on this Mac; it changes as a display or power is connected.
    package var lid: AwakeNow.Lid {
        didSet { if lid != oldValue { tell() } }
    }
    private var loop: ObservationLoop?

    /// - Parameters:
    ///   - app: The app's store.
    ///   - settings: The Settings window's model.
    ///   - lid: What closing the lid does on this Mac.
    package init(app: AppStore, settings: SettingsModel, lid: AwakeNow.Lid = .unknown) {
        self.app = app
        self.settings = settings
        self.lid = lid
    }

    /// Tells Settings now, and again whenever the host's status or the servers' agents change.
    package func start() {
        loop = ObservationLoop { [weak self] in self?.tell() }
    }

    private func tell() {
        let awake = collect()
        if settings?.awake != awake { settings?.awake = awake }
    }

    private func collect() -> AwakeNow? {
        guard let app, let status = app.thisMacAwake.status else { return nil }
        let servers = app.serverAgentsAtWork.compactMap { host, agents in
            app.machines.serverName(of: host).map { (machine: $0, agents: agents) }
        }
        return AwakeNow(status, serverAgents: servers.sorted { $0.machine < $1.machine }, lid: lid)
    }
}
