import DrakkarCore
import DrakkarServices
import Foundation

/// A notice about the hook server, in one window.
///
/// Every kind stays until it is closed. When an agent stops filling in the variables of the headers
/// Drakkar writes, only its MCP requests say so, as `.toolsUnreachable`; hooks that lost theirs leave
/// a line in the log and no notice.
package struct HookServerNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// The server stopped listening and could not get its port back: no statuses, no flow
        /// checks. It stays until Restart listening or ×, and comes back when an agent starts
        /// while the server is still down.
        ///
        /// `agent` is the agent it speaks of: the one starting, or the one that runs in the panes, the
        /// default agent when none does; `nil` when agents of several kinds run.
        case lost(agent: AgentKind?)
        /// Restart listening went through while agents started before it still run with the old
        /// address.
        case listeningAgain
        /// An agent's MCP request came with `${DRAKKAR_TOKEN}` unfilled: that agent, `version` of its
        /// program when known, no longer fills in the headers of its MCP config, and agents cannot use
        /// Drakkar's tools until Drakkar is updated. Shown once a launch; × hides it until the next one.
        case toolsUnreachable(agent: AgentKind, version: String?)

        /// Whether it is ``lost(agent:)``, of any agent.
        package var isLost: Bool {
            if case .lost = self { true } else { false }
        }
    }

    package let id = UUID()
    package let kind: Kind
    /// The window that shows it: the key one when it was raised; `nil` while no window was open,
    /// and then the first window that opens shows it.
    package let windowID: UUID?
}

extension AppStore {
    /// Follows the hook server losing its port for good, to say so in a window.
    func listenForHookOutages() {
        let outages = services.hookServer.outages
        tasks.append(
            Task { [weak self] in
                for await _ in outages {
                    self?.hookServerLost()
                }
            }
        )
    }

    /// Follows MCP requests whose headers an agent did not fill in, to say in a window, once a
    /// launch, that agents cannot use Drakkar's tools.
    func listenForUnexpandedHeaders() {
        let requests = services.hookServer.unexpandedMCPHeaders
        tasks.append(
            Task { [weak self] in
                for await agent in requests {
                    await self?.toolsUnreachable(agent: agent)
                }
            }
        )
    }

    /// Shows that `agent` cannot use Drakkar's tools, once a launch, with the version of its program
    /// when it tells one.
    func toolsUnreachable(agent: AgentKind) async {
        guard !toolsNoticeShown else { return }
        toolsNoticeShown = true
        var version: String?
        if let locator = services.adapters[agent]?.locator,
            case .found(let program) = await locator.locate(configuredPath: settings.agentPaths[agent])
        {
            version = await locator.version(of: program)
        }
        // Re-check after await: the server may have been lost meanwhile, and that notice stays.
        guard hookNotice?.kind.isLost != true else { return }
        hookNotice = HookServerNotice(
            kind: .toolsUnreachable(agent: agent, version: version),
            windowID: hookNoticeWindow()
        )
    }

    private func hookServerLost() {
        isHookServerDown = true
        let running = Set(
            projects.flatMap { project in
                project.tabs.flatMap { tab in
                    tab.orderedPanes.filter { $0.kind.isAgent && $0.exit == nil }.map(\.kind)
                }
            }
        )
        let agent = running.count > 1 ? nil : running.first ?? .defaultAgent
        hookNotice = HookServerNotice(kind: .lost(agent: agent), windowID: hookNoticeWindow())
    }

    /// Shows "Drakkar lost touch with …" again, closed with × earlier, as `agent` starts while the
    /// hook server is still down: that agent reports nothing until Restart listening.
    func remindOfLostHookServer(agent: AgentKind) {
        guard isHookServerDown, hookNotice?.kind.isLost != true else { return }
        hookNotice = HookServerNotice(kind: .lost(agent: agent), windowID: hookNoticeWindow())
    }

    /// Restart listening: the hook server takes a new port and a new token, the hook files and the
    /// flow plugins are written for it, and agents started from now on reach it.
    ///
    /// Agents that already run keep the old address; when there are any, a notice says to restart
    /// them. When the server cannot listen at all, the notice that it is lost comes back and new
    /// agents start with the launcher they had, without statuses, as before the restart.
    package func restartListening() async {
        hookNotice = nil
        // An outage during the restart sets it again; no reminder while the restart runs.
        isHookServerDown = false
        let startedEarlier = projects.contains { project in
            project.tabs.contains { tab in
                tab.orderedPanes.contains { $0.kind.isAgent && $0.exit == nil && $0.command != nil }
            }
        }
        let previous = launcher
        let attempt = Task { [weak self, services, flows] in
            let made = await Self.makeLauncher(services, flows: flows, listeningAgain: true)
            if let made { self?.agentTokens.insert(made.token) }
            return made
        }
        let rebuilt = Task { () -> AgentLaunchers? in
            if let made = await attempt.value { return made }
            return await previous?.value
        }
        launcher = rebuilt
        let made = await attempt.value
        // Re-check after await: an outage or another restart may have come meanwhile.
        guard launcher == rebuilt, !isHookServerDown else { return }
        guard made != nil else {
            hookServerLost()
            return
        }
        guard startedEarlier else { return }
        hookNotice = HookServerNotice(kind: .listeningAgain, windowID: hookNoticeWindow())
    }

    /// Removes the hook server notice `id`: closed with ×, faded, or acted on.
    package func dismissHookNotice(id: UUID) {
        guard hookNotice?.id == id else { return }
        hookNotice = nil
    }

    /// The hook server notice `window` shows: its own, or one whose window is gone, in the first window.
    package func hookNotice(in window: WindowModel) -> HookServerNotice? {
        guard let hookNotice else { return nil }
        if hookNotice.windowID == window.id { return hookNotice }
        let placed = hookNotice.windowID.map { id in windows.contains { $0.id == id } } ?? false
        return !placed && windows.first === window ? hookNotice : nil
    }

    /// The window a hook server notice goes to: the key one, else the first.
    private func hookNoticeWindow() -> UUID? {
        if let keyWindowID, windows.contains(where: { $0.id == keyWindowID }) { return keyWindowID }
        return windows.first?.id
    }
}
