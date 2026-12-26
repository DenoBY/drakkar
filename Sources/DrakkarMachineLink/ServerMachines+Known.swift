import DrakkarCore
import DrakkarModel
import DrakkarState

extension ServerMachines {
    /// Keeps what the panel of a server that answers shows of it, over what was kept before: its panel shows it while
    /// the server does not answer, on later launches too.
    func keepKnown(_ detail: MachineDetail, of server: SavedServer) {
        let now = ServerFacts(
            system: detail.system,
            architecture: detail.architecture,
            hostBuild: detail.hostVersion,
            agents: detail.agents.mapValues { ServerAgentFacts(version: $0.version, account: $0.signIn?.account) },
            hasGitKey: detail.git?.hasKey,
            commits: detail.commits
        )
        let known = (server.known ?? ServerFacts()).overlaid(with: now)
        guard known != server.known else { return }
        store.update(server.name) { $0.known = known }
    }

    /// Puts the facts a server told last into its panel where this run has not read them: a launch that has not
    /// reached it yet shows its page as it was.
    func fillKnown(_ known: ServerFacts, into detail: inout MachineDetail) {
        detail.system = detail.system ?? known.system
        detail.architecture = detail.architecture ?? known.architecture
        detail.hostVersion = detail.hostVersion ?? known.hostBuild
        // Whether it is this Mac's version is told once it answers.
        for agent in AgentKind.agents where detail.agents[agent]?.version == nil {
            guard let version = known[agent]?.version else { continue }
            detail.agents[agent, default: MachineAgentFacts()].version = version
        }
        detail.commits = detail.commits ?? known.commits
        if detail.git == nil, let hasKey = known.hasGitKey {
            detail.git = hasKey ? GitFacts() : .noKey
        }
    }
}
