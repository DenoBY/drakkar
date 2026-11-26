import DrakkarModel
import DrakkarServices
import Foundation

/// A notice about the hook server, in the window in front.
///
/// The lost server stays an unsolved problem until Restart listening. When an agent stops filling in the
/// variables of the headers Drakkar writes, only its MCP requests say so, as `.toolsUnreachable`; hooks that
/// lost theirs leave a line in the log and no notice.
package struct HookServerNotice: Identifiable, Sendable, Hashable {
    package enum Kind: Sendable, Hashable {
        /// The server stopped listening and could not get its port back: no statuses, no flow
        /// checks. The problem stays until Restart listening, and the notice comes back when an agent
        /// starts while the server is still down.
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

    /// The notice in the center.
    package let id: UUID
    package let kind: Kind
    /// The window that shows it.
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
        // Re-check after await: the server may have been lost meanwhile, which says more.
        guard !isHookServerDown else { return }
        postHookNotice(.toolsUnreachable(agent: agent, version: version))
    }

    private func hookServerLost() {
        let panes = projects.flatMap(\.tabs).flatMap(\.orderedPanes) + panesOutsideTabs
        let running = Set(panes.filter { $0.kind.isAgent && $0.exit == nil }.map(\.kind))
        let agent = running.count > 1 ? nil : running.first ?? .defaultAgent
        hookServerLostAgent = agent
        isHookServerDown = true
        postHookNotice(.lost(agent: agent))
    }

    /// Shows "Drakkar lost touch with …" again, gone from the stack earlier, as `agent` starts while the
    /// hook server is still down: that agent reports nothing until Restart listening.
    func remindOfLostHookServer(agent: AgentKind) {
        guard isHookServerDown, !isLostNoticeShown else { return }
        postHookNotice(.lost(agent: agent))
    }

    /// True while a window's stack shows that the hook server is lost.
    private var isLostNoticeShown: Bool {
        noticeCenter.stacks.values.joined().contains { notice in
            if case .hookServer(let kind) = notice.content { kind.isLost } else { false }
        }
    }

    /// Restart listening: the hook server takes a new port and a new token, the hook files and the
    /// flow plugins are written for it, and agents started from now on reach it.
    ///
    /// Agents that already run keep the old address; when there are any, a notice says to restart
    /// them. When the server cannot listen at all, the notice that it is lost comes back and new
    /// agents start with the launcher they had, without statuses, as before the restart.
    package func restartListening() async {
        for notice in noticeCenter.stacks.values.joined() {
            if case .hookServer = notice.content { noticeCenter.dismiss(notice.id, reason: .acted) }
        }
        // An outage during the restart sets it again; no reminder while the restart runs.
        isHookServerDown = false
        let panes = projects.flatMap(\.tabs).flatMap(\.orderedPanes) + panesOutsideTabs
        let startedEarlier = panes.contains { $0.kind.isAgent && $0.exit == nil && $0.command != nil }
        let previous = launcher
        let attempt = Task { [weak self, services, flows] in
            // After the files written before: theirs would replace those of the new port.
            _ = await previous?.value
            let made = await Self.makeLauncher(services, flows: flows, listeningAgain: true) {
                self?.agentProxy?.macProxy
            }
            if let made { self?.agentTokens.insert(made.token) }
            return made
        }
        let rebuilt = Task { () -> AgentLaunchers? in
            if let made = await attempt.value { return made }
            return await previous?.value
        }
        launcher = rebuilt
        listeningRestarts += 1
        let restart = listeningRestarts
        let made = await attempt.value
        // Re-check after await: an outage or another restart may have come meanwhile; files written again for a new
        // proxy leave the restart its say.
        guard listeningRestarts == restart, !isHookServerDown else { return }
        guard made != nil else {
            hookServerLost()
            return
        }
        guard startedEarlier else { return }
        postHookNotice(.listeningAgain)
    }

    /// Starts the proxy of the agents: This Mac's setting from the settings, saved through them, and the agent files
    /// written again whenever This Mac's proxy changes.
    func startAgentProxy() async {
        guard let agentProxy else { return }
        agentProxy.save = { [weak self] setting in
            guard let self else { return }
            var updated = settings
            updated.agentProxy = setting
            saveSettingsSoon(updated)
        }
        agentProxy.onMacProxyChange = { [weak self] in self?.writeAgentFilesAgain() }
        await agentProxy.start(settings.agentProxy)
    }

    /// Writes the agent files for the endpoint of the launchers again, as This Mac's proxy changed: agents started
    /// from now on take the new one; those at work keep theirs.
    ///
    /// The hook server is left as it is: a lost one waits for Restart listening, which writes the files for its new
    /// port after these.
    func writeAgentFilesAgain() {
        let previous = launcher
        let services = services
        launcher = Task { [weak self] () -> AgentLaunchers? in
            guard let made = await previous?.value else { return nil }
            do {
                // Read after await: the proxy now, a later change waits for this.
                let proxy = self?.agentProxy?.macProxy
                var launchers: [AgentKind: any AgentLauncher] = [:]
                for adapter in services.adapters.all {
                    launchers[adapter.kind] = try adapter.launcher(
                        for: made.endpoint,
                        environment: services.environment,
                        proxy: proxy
                    )
                }
                return AgentLaunchers(endpoint: made.endpoint, byAgent: launchers)
            } catch {
                DrakkarLog(.agents).error("Agent files not written again for a new proxy", error: error)
                return made
            }
        }
    }

    private func postHookNotice(_ kind: HookServerNotice.Kind) {
        noticeCenter.post(.hookServer(kind), category: .app, in: appNoticeWindow)
    }
}
