import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// Which agents can start on this Mac, for every menu, dialog and page that offers them, and which one is the main one
/// until the user picks.
@Observable
package final class AgentPrograms {
    /// What the last look at each agent told; an agent left out was not looked for yet.
    package private(set) var checks: [AgentKind: AgentCheck] = [:]
    @ObservationIgnored private var attempts: [AgentKind: Int] = [:]
    private let adapters: AgentAdapterSet
    private let appSettings: AppSettings

    init(adapters: AgentAdapterSet, appSettings: AppSettings) {
        self.adapters = adapters
        self.appSettings = appSettings
    }

    /// The agents installed on this Mac, the main one always and first: a missing one says so in its tab.
    package var choices: [AgentKind] { installed(among: AgentKind.offered, first: appSettings.settings.mainAgent) }

    package func choices(for ability: AgentAbility, onServer: Bool = false) -> [AgentKind] {
        installed(
            among: AgentKind.offered(for: ability, onServer: onServer),
            first: appSettings.settings.mainAgent(for: ability, onServer: onServer)
        )
    }

    private func installed(among agents: [AgentKind], first: AgentKind) -> [AgentKind] {
        [first] + agents.filter { $0 != first && isInstalled($0) }
    }

    /// ``choices`` that are there: empty while no agent is installed.
    package var installed: [AgentKind] { choices.filter(isInstalled) }

    package func isInstalled(_ kind: AgentKind) -> Bool { checks[kind]?.found != nil }

    /// The command of `remedy` for a shell, with the program the user chose for the agent.
    package func shellCommand(_ remedy: AgentRemedy, of kind: AgentKind) -> String? {
        remedy.shellCommand(of: kind, configuredPath: appSettings.settings.agentPaths[kind])
    }

    package func refresh(_ depth: AgentCheckDepth) async {
        await withTaskGroup(of: Void.self) { group in
            for kind in AgentKind.offered { group.addTask { await self.check(kind, depth) } }
        }
    }

    /// Looks again for the agents that were not found: one may have been installed meanwhile.
    package func refreshMissing() async {
        for kind in AgentKind.offered where checks[kind] != nil && !isInstalled(kind) { await check(kind, .start) }
    }

    @discardableResult
    package func check(_ kind: AgentKind, _ depth: AgentCheckDepth) async -> AgentCheck {
        let attempt = (attempts[kind] ?? 0) + 1
        attempts[kind] = attempt
        let configured = appSettings.settings.agentPaths[kind]
        let check =
            await adapters[kind]?.check(configuredPath: configured, depth: depth)
            ?? .unready(.notFound(configuredPath: configured, lookup: kind.name))
        // Re-check after await: a later look has the newer path, and ends in its own time.
        guard attempts[kind] == attempt else { return check }
        if !Self.isSameProgramAskedLess(check, than: checks[kind]) { checks[kind] = check }
        return check
    }

    private static func isSameProgramAskedLess(_ check: AgentCheck, than earlier: AgentCheck?) -> Bool {
        guard let found = check.found, let known = earlier?.found else { return false }
        return found.program == known.program && found.version == nil && known.version != nil
    }

    package var awaitsMainAgent: Bool { AgentKind.offered.count > 1 && appSettings.settings.chosenMainAgent == nil }

    /// Saves Claude as the main agent of a user who had Drakkar before there was a choice, whatever is installed now: a
    /// lookup that failed this once must not change it for good.
    func keepDefaultMainAgent() async {
        guard awaitsMainAgent else { return }
        // swiftlint:disable:next default_agent_fallback - the choice of the main agent itself
        await saveMainAgent(.defaultAgent)
    }

    /// Picks the main agent once, when the user has not, and saves it: later work in another agent does not change it.
    ///
    /// - Parameter lastActivity: When a session of each agent was last written on this Mac.
    package func settleMainAgent(lastActivity: [AgentKind: Date]) async {
        guard awaitsMainAgent else { return }
        let installed = AgentKind.offered.filter(isInstalled)
        guard let picked = Self.mainAgent(of: installed, lastActivity: lastActivity) else { return }
        await saveMainAgent(picked)
    }

    private func saveMainAgent(_ kind: AgentKind) async {
        var updated = appSettings.settings
        updated.chosenMainAgent = kind
        await appSettings.save(updated)
    }

    /// The agent of `installed` with the freshest session, ``AgentKind/defaultAgent`` when none has a session.
    static func mainAgent(of installed: [AgentKind], lastActivity: [AgentKind: Date]) -> AgentKind? {
        let used = installed.compactMap { kind in lastActivity[kind].map { (kind, $0) } }
        // swiftlint:disable:next default_agent_fallback - the choice of the main agent itself
        return used.max { $0.1 < $1.1 }?.0 ?? installed.leading(with: .defaultAgent).first
    }
}
