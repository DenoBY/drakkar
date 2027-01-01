import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

private nonisolated let settingsLog = DrakkarLog(.agents)

/// What the store keeps of a server it tells the Mac's settings its agents' tools go by.
struct FollowedSettingsHost {
    let client: HostClient
    /// What the server last took since it connected, `nil` before it took any.
    private(set) var sent: MacAgentSettings?
    /// How many times the server connected since the store followed it: a telling that began before the last
    /// connection may have reached the run that connection replaced.
    private(set) var connection = 0
    /// The telling under way, which the next waits for.
    var sending: Task<Void, Never>?
    /// Following the server's handshakes.
    let following: Task<Void, Never>

    init(client: HostClient, following: Task<Void, Never>) {
        self.client = client
        self.following = following
    }

    /// Notes that the server connected again: it may be a new run, which kept the file but not what it was told since.
    mutating func connected() {
        connection += 1
        sent = nil
    }

    /// Notes that the server took `settings` told while ``connection`` was `connection`; a telling from before the last
    /// connection says nothing of the server now.
    mutating func took(_ settings: MacAgentSettings, toldOn connection: Int) {
        guard connection == self.connection else { return }
        sent = settings
    }
}

// A server's agents create workspaces with no Mac: their host goes by the Mac's settings as the Mac last told them
// (`agent.settings`): whether agents may create workspaces, the branch types, and the preferences of the server's places
// the window shows, with their setups and the commands the user approved or skipped. The window tells each server each
// time it connects and each time those change, so an answer to "Run this setup?" reaches the server's waiting agents.
extension ServerAgents {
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
                self?.settingsFollowing[host]?.connected()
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
        let settings = appSettings.settings
        return MacAgentSettings(
            canCreateWorkspaces: settings.agentsCanCreateWorkspaces,
            branchTypes: settings.branchTypes,
            projects: roots.map { preferences.preferences(for: $0) },
            scratchRights: Dictionary(
                uniqueKeysWithValues: AgentKind.agents.map { ($0, settings.scratch[permissionModeOf: $0]) }
            ),
            mainAgent: settings.mainAgent,
            deletedWorkspaceBranch: settings.defaultBranchChoice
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
                if self.settingsFollowing[host]?.client === client {
                    self.settingsFollowing[host]?.took(told, toldOn: current.connection)
                }
            } catch {
                // An offline server is told when it connects again.
                settingsLog.info("A server did not take the settings", error: error)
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
            _ = appSettings.settings.agentsCanCreateWorkspaces
            _ = (appSettings.settings.branchTypes, appSettings.settings.deleteBranchWhenMerged)
            _ = (appSettings.settings.scratch, appSettings.settings.mainAgent)
            _ = preferences.revision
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
