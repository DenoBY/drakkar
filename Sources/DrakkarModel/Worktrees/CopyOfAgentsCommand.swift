#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package struct PlacedAgent: Sendable, Hashable {
    package var agent: OpenAgent
    package var kind: AgentKind
    package var workspace: URL

    package init(_ agent: OpenAgent, kind: AgentKind, workspace: URL) {
        self.agent = agent
        self.kind = kind
        self.workspace = workspace
    }
}

extension ProjectPreferences {
    package func maker(ofUnmarkedAt path: URL) -> AgentRequester? {
        copySessions?[PathKey.normalized(path)].map { AgentRequester(session: $0) }
    }
}

extension ClassifiedWorktree {
    package var mayBeOfAgentsOwnCommand: Bool { kind == .external && marker == nil }

    package func shownAsCopy(of maker: AgentRequester, among open: [PlacedAgent], in agents: AgentRegistry)
        -> ClassifiedWorktree?
    {
        guard mayBeOfAgentsOwnCommand, let holder = maker.holder(among: open.map(\.agent)),
            let placed = open.first(where: { $0.agent.seat.pane == holder }),
            let convention = agents[placed.kind]?.worktrees
        else { return nil }
        var shown = self
        shown.kind = .agent(convention.owner(ofCopyAt: worktree.path))
        shown.parent = placed.workspace
        return shown
    }
}
