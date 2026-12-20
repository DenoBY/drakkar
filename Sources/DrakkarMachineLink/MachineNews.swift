import DrakkarModel
import DrakkarState
import Foundation

/// Tells the news of the machines in the window's stack: a row of the bell as it begins, a host that started anew
/// under the sessions of open panes.
@MainActor
package enum MachineNews {
    /// Tells `row` of the bell as it began: an expired sign-in with the agents that wait, a concern with its fix; a
    /// host that fails tells nothing here, its red row does.
    ///
    /// - Returns: The notice's id; `nil` when nothing was told.
    package static func tell(_ row: MachineBell.Row, in app: AppStore) -> UUID? {
        switch row.kind {
        case .problem:
            guard row.request == .signIn(row.machine) else { return nil }
            return app.appNotices.post(.signInExpired(machine: row.machine, agents: agents(on: row.machine, in: app)))
        case .attention:
            let fix: MachineConcern.Fix =
                switch row.request {
                case .signIn?: .signIn
                case .showKey?: .gitAccess
                default: .settings
                }
            let concern = MachineConcern(
                machine: row.machine,
                title: row.title,
                text: row.text,
                link: row.link,
                fix: fix
            )
            return app.appNotices.post(.attention(concern))
        }
    }

    /// The workspaces whose agent panes run on the server named `name`, each once, in the windows' order.
    private static func agents(on name: String, in app: AppStore) -> [String] {
        guard let id = app.machines.server(named: name)?.hostId else { return [] }
        var names: [String] = []
        for (store, tab) in app.appNotices.agentTabs(on: HostID(rawValue: id)) {
            let workspace = store.workspace(of: tab).name
            if !names.contains(workspace) { names.append(workspace) }
        }
        return names
    }

    /// Tells that the host of the server `host` started anew under the sessions of `panes`, which ended with it at
    /// `at`: Show goes to the tab of the first.
    ///
    /// - Returns: The notice's id; `nil` without a server of that id.
    @discardableResult
    package static func tellRestart(
        of host: HostID,
        panes: [(store: ProjectStore, tab: TabModel)],
        at: Date,
        in app: AppStore
    ) -> UUID? {
        guard let name = app.machines.serverName(of: host), let first = panes.first else { return nil }
        let time = MachineTime.words(at, now: Date(), calendar: .current)
        return app.appNotices.post(
            .restarted(machine: name, sessions: panes.count, at: time),
            showing: first.tab,
            of: first.store
        )
    }
}
