import DrakkarCore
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

/// What the hook server's listening needs from the app: the panes of the agents outside the projects' tabs, and the
/// window of its notices.
@MainActor
protocol HookListeningDelegate: AnyObject {
    var panesOutsideTabs: [PaneModel] { get }
    var appNoticeWindow: NoticeWindow? { get }
}

/// The hook server the agents report to: the launchers of new agents and the tokens they carry, the server's outages,
/// Restart listening and the notices about them.
@Observable
package final class HookListening {
    /// The launchers of new agents; Restart listening replaces them with ones for the new port.
    @ObservationIgnored var launcher: Task<AgentLaunchers?, Never>?
    /// The tokens of this launch's hook endpoints, Restart listening's new ones too.
    ///
    /// A process carrying one in `DRAKKAR_TOKEN` was started by an agent of this Drakkar. Never logged or shown.
    @ObservationIgnored var agentTokens: Set<String> = []
    /// Counts the Restart listening of this launch: a restart that a newer one overtook leaves it the notices.
    @ObservationIgnored private var listeningRestarts = 0
    /// True from an outage of the hook server until Restart listening brings it back: an unsolved problem.
    package internal(set) var isHookServerDown = false
    /// The agent the outage of the hook server speaks of; `nil` when agents of several kinds run.
    @ObservationIgnored private(set) var hookServerLostAgent: AgentKind?
    /// True once "… can’t use Drakkar’s tools" was raised in this launch, shown or not.
    @ObservationIgnored private var toolsNoticeShown = false
    private let services: StoreServices
    /// Rebuilds the flow plugins for the endpoint.
    private let flows: FlowsStore
    private let appSettings: AppSettings
    /// The proxy of This Mac's agents, which their files carry; `nil` without its services.
    private let agentProxy: AgentProxyStore?
    private let noticeCenter: NoticeCenter
    /// The open projects, whose tabs hold the panes of agents.
    private let appWindows: AppWindows
    /// The app, which knows the panes and the window of the notices.
    @ObservationIgnored weak var delegate: (any HookListeningDelegate)?

    private static let log = DrakkarLog(.app)

    init(
        services: StoreServices,
        flows: FlowsStore,
        appSettings: AppSettings,
        agentProxy: AgentProxyStore?,
        noticeCenter: NoticeCenter,
        appWindows: AppWindows
    ) {
        self.services = services
        self.flows = flows
        self.appSettings = appSettings
        self.agentProxy = agentProxy
        self.noticeCenter = noticeCenter
        self.appWindows = appWindows
    }

    /// Starts the proxy of the agents with This Mac's setting, then the hook server and the launchers for it.
    func start() async {
        // Before the launchers: the agent files carry This Mac's proxy.
        await agentProxy?.start(appSettings.settings.agentProxy)
        launcher = Task { [weak self, services, flows] in
            let made = await Self.makeLauncher(services, flows: flows) { self?.agentProxy?.macProxy }
            if let made { self?.agentTokens.insert(made.token) }
            return made
        }
    }

    /// Starts the hook server, or takes its endpoint, and writes the hook files and flow plugins for it.
    ///
    /// - Parameters:
    ///   - services: The hook server and where the hook files go.
    ///   - flows: Rebuilds the flow plugins for the endpoint.
    ///   - listeningAgain: Restart listening: a new port and a new token.
    ///   - proxy: The proxy Drakkar sets for this Mac's agents, read as the files are written.
    /// - Returns: The launchers of new agents; `nil` when the server cannot listen or an agent's hook
    ///   settings cannot be written.
    static func makeLauncher(
        _ services: StoreServices,
        flows: FlowsStore,
        listeningAgain: Bool = false,
        proxy: () -> AgentProxy?
    ) async -> AgentLaunchers? {
        do {
            let endpoint =
                listeningAgain ? try await services.hookServer.listenAgain() : try await services.hookServer.start()
            // Before the launchers are handed out: an agent started with them waits for this rebuild.
            await flows.useHookEndpoint(endpoint)
            let proxy = proxy()
            var launchers: [AgentKind: any AgentLauncher] = [:]
            for adapter in services.adapters.all {
                launchers[adapter.kind] = try adapter.launcher(
                    for: endpoint,
                    environment: services.environment,
                    proxy: proxy
                )
            }
            return AgentLaunchers(endpoint: endpoint, byAgent: launchers)
        } catch {
            log.error("Hook server failed to start", error: error)
            return nil
        }
    }

    /// Follows the hook server losing its port for good, to say so in a window.
    func listenForOutages() -> Task<Void, Never> {
        let outages = services.hookServer.outages
        return Task { [weak self] in
            for await _ in outages {
                self?.hookServerLost()
            }
        }
    }

    /// Follows MCP requests whose headers an agent did not fill in, to say in a window, once a
    /// launch, that agents cannot use Drakkar's tools.
    func listenForUnexpandedHeaders() -> Task<Void, Never> {
        let requests = services.hookServer.unexpandedMCPHeaders
        return Task { [weak self] in
            for await agent in requests {
                await self?.toolsUnreachable(agent: agent)
            }
        }
    }

    /// Shows that `agent` cannot use Drakkar's tools, once a launch, with the version of its program
    /// when it tells one.
    func toolsUnreachable(agent: AgentKind) async {
        guard !toolsNoticeShown else { return }
        toolsNoticeShown = true
        var version: String?
        if let locator = services.adapters[agent]?.locator,
            case .found(let program) = await locator.locate(configuredPath: appSettings.settings.agentPaths[agent])
        {
            version = await locator.version(of: program)
        }
        // Re-check after await: the server may have been lost meanwhile, which says more.
        guard !isHookServerDown else { return }
        postHookNotice(.toolsUnreachable(agent: agent, version: version))
    }

    private func hookServerLost() {
        let panes = agentPanes
        let running = Set(panes.filter { $0.kind.isAgent && $0.exit == nil }.map(\.kind))
        // swiftlint:disable:next default_agent_fallback - no agent runs: the notice speaks of the default one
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
        let panes = agentPanes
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
        noticeCenter.post(.hookServer(kind), category: .app, in: delegate?.appNoticeWindow)
    }

    /// The panes of agents: in the open projects' tabs and outside them.
    private var agentPanes: [PaneModel] {
        guard let delegate else { return [] }
        return appWindows.projects.flatMap(\.tabs).flatMap(\.orderedPanes) + delegate.panesOutsideTabs
    }
}

extension HookListening: AgentProxyStoreDelegate {
    package func saveMacProxy(_ setting: MacProxySetting) {
        var updated = appSettings.settings
        updated.agentProxy = setting
        appSettings.saveSoon(updated)
    }

    package func macProxyChanged() {
        writeAgentFilesAgain()
    }
}
