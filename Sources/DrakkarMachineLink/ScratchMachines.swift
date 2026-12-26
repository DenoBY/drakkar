import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation
import Observation

/// Keeps the machines of the Scratch window as the app's machines tell them: the server of each tab and how it is
/// reached, and the servers' names; opens the tabs the window asks for on them.
///
/// An agent's tab on a server whose Claude sign-in expired opens without starting, and starts once that server is
/// signed in again.
@MainActor
package final class ScratchMachines: ScratchMachineDelegate, ScratchSignIns {
    package let model: ScratchMachineModel
    private weak var app: AppStore?
    private weak var machines: ServerMachines?

    package init(app: AppStore, machines: ServerMachines) {
        self.app = app
        self.machines = machines
        model = ScratchMachineModel(machines: machines.model)
        model.delegate = self
        app.scratch.signIns = self
        follow()
    }

    // MARK: - From the window

    package func perform(_ request: ScratchMachineRequest) {
        guard let app, let machines else { return }
        switch request {
        case .newTab(let program, let name):
            if name == machines.model.thisMac.name {
                app.scratch.newTab(running: program, on: nil)
                return
            }
            guard let host = app.machines.server(named: name)?.hostId else { return }
            app.scratch.newTab(running: program, on: HostID(rawValue: host))
        case .signIn(let name):
            machines.model.perform(.signIn(name))
        }
    }

    // MARK: - From the store and the machines

    package func isSignInExpired(on host: HostID) -> Bool {
        let name = app?.machines.serverName(of: host)
        return Self.isSignInExpired(name.flatMap { machines?.model.machine(named: $0) }?.health)
    }

    /// Shows what the store and the machines tell now, and again whenever that changes.
    private func follow() {
        guard let app, let machines else { return }
        withObservationTracking {
            let summaries = machines.model.servers
            let names = Dictionary(
                app.machines.servers.compactMap { server in
                    server.hostId.map { (HostID(rawValue: $0), server.name) }
                }
            ) { first, _ in first }
            let tabs = Self.servers(
                of: app.scratch.tabs.map { tab in
                    ScratchTabRun(
                        tab: tab.id,
                        machine: tab.machine,
                        screen: tab.screen,
                        endedWithMachine: tab.endedWithMachine
                    )
                },
                names: names,
                summaries: summaries
            )
            for tab in app.scratch.tabs where tab.waitsForSignIn {
                let health = tabs[tab.id].flatMap { server in summaries.first { $0.name == server.name } }?.health
                // A server gone from the list signs in no more: the tab starts on this Mac.
                let isGone = tab.machine.map { names[$0] == nil } ?? true
                if isGone || (health?.isReachable == true && !Self.isSignInExpired(health)) { startOnceFollowed(tab) }
            }
            if model.names != names { model.names = names }
            if model.tabs != tabs { model.tabs = tabs }
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
    }

    package static func servers(
        of runs: [ScratchTabRun],
        names: [HostID: String],
        summaries: [MachineSummary]
    ) -> [UUID: ScratchTabServer] {
        var servers: [UUID: ScratchTabServer] = [:]
        for run in runs {
            guard let name = run.machine.flatMap({ names[$0] }) else { continue }
            let health = summaries.first { $0.name == name }?.health
            let link = link(screen: run.screen, endedWithMachine: run.endedWithMachine, health: health)
            servers[run.tab] = ScratchTabServer(name: name, link: link)
        }
        return servers
    }

    private func startOnceFollowed(_ tab: ScratchTab) {
        Task { if tab.waitsForSignIn { tab.retry() } }
    }

    private static func isSignInExpired(_ health: MachineHealth?) -> Bool {
        if case .failed(.signInExpired)? = health { true } else { false }
    }

    /// How the window reaches the program of a tab on a server of `health`, `nil` for this Mac: while it runs, as the
    /// server answers; once an agent ended, Lost when its session ended with the server.
    package static func link(
        screen: ScratchScreen,
        endedWithMachine: Date?,
        health: MachineHealth?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> PaneLink? {
        guard let health else { return nil }
        switch screen {
        case .running: return ScratchMachineModel.link(whileRunningOn: health)
        case .ended: return endedWithMachine.map { .lost(at: MachineTime.words($0, now: now, calendar: calendar)) }
        case .starting, .agentUnready, .didNotStart: return nil
        }
    }
}
