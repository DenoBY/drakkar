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
            guard case .signIn(let machine, let agent)? = row.request else { return nil }
            let workspaces = workspaces(of: agent, on: machine, in: app)
            return app.appNotices.post(.signInExpired(agent, machine: machine, workspaces: workspaces))
        case .attention:
            let fix: MachineConcern.Fix =
                switch row.request {
                case .signIn(_, let agent)?: .signIn(agent)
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

    /// The workspaces where `agent` runs on the server named `name`, each once, in the windows' order.
    private static func workspaces(of agent: AgentKind, on name: String, in app: AppStore) -> [String] {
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
