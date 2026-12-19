import DrakkarModel
import DrakkarProtocol
import DrakkarState
import Foundation
import Observation

/// The machine of the Scratch window as its header shows it: the button follows the machine the Scratch agent runs
/// on, a pick starts a new session on the machine picked, the history labels each server's session, and a start a
/// server refused, or one on a server whose Claude sign-in expired, says why with Sign in again….
///
/// A start that waits for a sign-in goes ahead once that server's sign-in is fine again.
@MainActor
package final class ScratchMachines: ScratchMachineDelegate {
    package let model: ScratchMachineModel
    private weak var app: AppStore?
    private weak var machines: ServerMachines?
    /// The store's machine the button last followed; `.none` before the first look.
    private var followed: HostID??
    /// The words of the refusal the window shows, so the same one does not show twice.
    private var shownRefusal: String?
    /// The server whose start waits for its Claude sign-in, by name.
    private var waitsForSignIn: String?

    package init(app: AppStore, machines: ServerMachines) {
        self.app = app
        self.machines = machines
        model = ScratchMachineModel(machines: machines.model) { [weak app] in app?.scratch.isBusy ?? false }
        model.delegate = self
        machines.scratch = self
        follow()
    }

    /// The server named `old` is named `new` now.
    func renamed(_ old: String, to new: String) {
        model.renamed(old, to: new)
        if waitsForSignIn == old { waitsForSignIn = new }
    }

    /// The words of a start on `server` whose agent's sign-in expired.
    static func signInExpired(on server: String) -> String {
        "\(MachineFailure.signInExpiredTitle(on: server))."
    }

    // MARK: - From the window

    package func perform(_ request: ScratchMachineRequest) {
        guard let app, let machines else { return }
        switch request {
        case .start(let name):
            let host =
                name == machines.model.thisMac.name
                ? nil : app.machines.server(named: name)?.hostId.map(HostID.init(rawValue:))
            guard name == machines.model.thisMac.name || host != nil else { return }
            // Back from a start that waited for a sign-in: the agent of the window's machine still runs.
            if waitsForSignIn != nil, host == app.scratch.machine, app.scratch.pane != nil {
                waitsForSignIn = nil
                model.follow(name)
                return
            }
            waitsForSignIn = nil
            guard let host else {
                app.scratch.start(on: nil)
                return
            }
            if case .failed(.signInExpired) = machines.model.machine(named: name)?.health {
                waitsForSignIn = name
                model.failedToStart(Self.signInExpired(on: name))
                return
            }
            app.scratch.start(on: host)
        case .signIn(let name):
            machines.model.perform(.signIn(name))
        }
    }

    // MARK: - From the store and the machines

    /// Shows what the store and the machines tell now, and again whenever that changes.
    private func follow() {
        guard let app, let machines else { return }
        let (machine, hosts, screen, servers, ended) = withObservationTracking {
            (
                app.scratch.machine, app.scratch.sessionMachines, app.scratch.screen, machines.model.servers,
                app.scratch.endedWithMachine
            )
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        model.sessions = hosts.compactMapValues { app.machines.serverName(of: $0) }
        let link = Self.link(
            screen: screen,
            endedWithMachine: ended,
            health: machine.flatMap { host in servers.first { $0.name == name(of: host) }?.health }
        )
        if model.link != link { model.link = link }
        if followed != .some(machine) {
            followed = .some(machine)
            waitsForSignIn = nil
            shownRefusal = nil
            model.follow(name(of: machine))
        }
        if let waiting = waitsForSignIn {
            startOnceSignedIn(waiting, servers: servers)
        } else {
            showRefusal(of: screen, on: machine)
        }
    }

    /// Starts the session that waits for the sign-in of `server` once that is fine, the button still on it.
    private func startOnceSignedIn(_ server: String, servers: [MachineSummary]) {
        guard model.current == server, let summary = servers.first(where: { $0.name == server }) else {
            waitsForSignIn = nil
            return
        }
        switch summary.health {
        case .failed(.signInExpired): return
        default: break
        }
        guard summary.health.isReachable, let host = app?.machines.server(named: server)?.hostId else { return }
        waitsForSignIn = nil
        model.follow(server)
        app?.scratch.start(on: HostID(rawValue: host))
    }

    /// Shows why a server refused to start the agent, once; a start since takes it off.
    private func showRefusal(of screen: ScratchScreen, on machine: HostID?) {
        guard machine != nil, case .didNotStart(.refused(let words)) = screen else {
            if shownRefusal != nil {
                shownRefusal = nil
                model.follow(model.current)
            }
            return
        }
        guard shownRefusal != words else { return }
        shownRefusal = words
        model.failedToStart(words)
    }

    /// How the window reaches its agent on a server of `health`, `nil` for this Mac: while it runs, as the server
    /// answers; once it ended, Lost when its session ended with the server.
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
        case .starting, .agentMissing, .didNotStart: return nil
        }
    }

    /// The name of `machine` as the button shows it: this Mac's for `nil` and for a server gone from the list.
    private func name(of machine: HostID?) -> String {
        machine.flatMap { app?.machines.serverName(of: $0) } ?? model.machines.thisMac.name
    }
}
