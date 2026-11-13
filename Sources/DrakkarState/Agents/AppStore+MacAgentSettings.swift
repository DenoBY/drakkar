import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation
import os

private nonisolated let settingsLog = Logger(subsystem: "dev.drakkar", category: "agents")

/// What the store keeps of a server it tells the Mac's settings its agents' tools go by.
struct FollowedSettingsHost {
    let client: HostClient
    /// What the server last took since it connected, `nil` before it took any.
    var sent: MacAgentSettings?
    /// The telling under way, which the next waits for.
    var sending: Task<Void, Never>?
    /// Following the server's handshakes.
    let following: Task<Void, Never>
}

// A server's agents create workspaces with no Mac: their host goes by the Mac's settings as the Mac last told them
// (`agent.settings`): whether agents may create workspaces, the branch types, and the preferences of the server's places
// the window shows, with their setups and the commands the user approved or skipped. The window tells each server each
// time it connects and each time those change, so an answer to "Run this setup?" reaches the server's waiting agents.
extension AppStore {
    /// Tells the server `host` the Mac's settings through `client` now and each time it connects again, once per client.
    func followAgentSettings(of host: HostID, client: HostClient) {
        observeAgentSettings()
        if let followed = settingsFollowing[host], followed.client === client {
            tellAgentSettings(to: host)
            return
        }
        settingsFollowing[host]?.following.cancel()
        let following = Task { [weak self] in
            for await _ in await client.connections() {
                // A host that connects again may be a new run, which kept the file but not what it was told since.
                self?.settingsFollowing[host]?.sent = nil
                self?.tellAgentSettings(to: host)
            }
        }
        settingsFollowing[host] = FollowedSettingsHost(client: client, following: following)
        tellAgentSettings(to: host)
    }

    /// The settings the agents of the server `host` go by, as the window has them now.
    func macAgentSettings(for host: HostID) -> MacAgentSettings {
        // A folder of several repositories with each of its projects: each has its own setup and approvals.
        let roots = placeStores.filter { $0.services.server?.id == host }.flatMap { place in
            [place.project.root] + place.repository.projects.filter { !$0.isRoot }.map(\.path)
        }
        return MacAgentSettings(
            canCreateWorkspaces: settings.agentsCanCreateWorkspaces,
            branchTypes: settings.branchTypes,
            projects: roots.map { preferences(for: $0) }
        )
    }

    /// Tells the server `host` the settings as they are when the tellings before end, unless it has them: the server
    /// takes them in the order they changed.
    private func tellAgentSettings(to host: HostID) {
        guard let followed = settingsFollowing[host], followed.sent != macAgentSettings(for: host) else { return }
        let client = followed.client
        let previous = followed.sending
        settingsFollowing[host]?.sending = Task { [weak self] in
            await previous?.value
            // Re-check after await: the server may have been followed through another client, or told, meanwhile.
            guard let self, let current = self.settingsFollowing[host], current.client === client else { return }
            let told = self.macAgentSettings(for: host)
            guard current.sent != told else { return }
            do {
                _ = try await client.call(.agentSettings, told)
                if self.settingsFollowing[host]?.client === client { self.settingsFollowing[host]?.sent = told }
            } catch {
                // An offline server is told when it connects again.
                settingsLog.info("A server did not take the settings: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Tells every followed server of each change of the settings its agents go by, from now on.
    private func observeAgentSettings() {
        guard !observesAgentSettings else { return }
        observesAgentSettings = true
        watchAgentSettings()
    }

    private func watchAgentSettings() {
        withObservationTracking {
            _ = settings.agentsCanCreateWorkspaces
            _ = settings.branchTypes
            _ = preferences
            // A place found to hold several repositories tells its projects' preferences too.
            for place in placeStores { _ = place.repository }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                for host in self.settingsFollowing.keys { self.tellAgentSettings(to: host) }
                self.watchAgentSettings()
            }
        }
    }
}
