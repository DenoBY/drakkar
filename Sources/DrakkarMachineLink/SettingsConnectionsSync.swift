import DrakkarCore
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Tells Settings › Connections where the connections go: every server with Sync connections on, the offline ones
/// marked, and the last sync that failed with its reason.
@MainActor
package final class SettingsConnectionsSync {
    private weak var machines: ServerMachines?
    private weak var runner: ConnectionsSyncRunner?
    private weak var settings: SettingsModel?
    private var loop: ObservationLoop?

    /// - Parameters:
    ///   - machines: The servers as the screens show them.
    ///   - runner: The syncs of the connections.
    ///   - settings: The Settings window's model.
    package init(machines: ServerMachines, runner: ConnectionsSyncRunner, settings: SettingsModel) {
        self.machines = machines
        self.runner = runner
        self.settings = settings
    }

    /// Tells Settings now, and again whenever a server, its consent or a sync changes.
    package func start() {
        settings?.checkMachineKey = { [weak self] machine, path in await self?.checkKey(at: path, on: machine) }
        loop = ObservationLoop { [weak self] in self?.tell() }
    }

    /// Why the file at `path` on the server `machine` can't be an SSH connection's key there, `nil` when it can; its
    /// host looks at it and reads nothing of it.
    private func checkKey(at path: String, on machine: String) async -> String? {
        guard let client = machines?.store.link(of: machine)?.client else { return Self.noAnswer(machine) }
        do throws(HostError) {
            switch try await HostConnections(client: client).checkKey(path) {
            case .ok: return nil
            case .missing: return "There's no file at \(path) on \(machine)."
            case .notAFile: return "\(path) on \(machine) is not a file."
            case .readableByOthers: return "Others can read \(path) on \(machine); ssh won't use it. chmod 600 it."
            }
        } catch {
            return Self.noAnswer(machine)
        }
    }

    private static func noAnswer(_ machine: String) -> String {
        "\(machine) does not answer; try again once it does."
    }

    private func tell() {
        guard let machines, let runner else { return }
        let facts = Self.facts(
            servers: machines.store.servers,
            health: Dictionary(machines.model.servers.map { ($0.name, $0.health) }) { first, _ in first },
            outcomes: runner.outcomes
        )
        if settings?.connectionsSync != facts { settings?.connectionsSync = facts }
    }

    /// The line of Settings › Connections.
    ///
    /// - Parameters:
    ///   - servers: The servers, in the list's order.
    ///   - health: How each server is, by name.
    ///   - outcomes: How the last sync to each server ended, by name.
    ///   - now: The moment of the reading.
    ///   - calendar: How moments read.
    /// - Returns: Where the connections go, and the latest failure among the servers' last syncs.
    static func facts(
        servers: [SavedServer],
        health: [String: MachineHealth],
        outcomes: [String: ConnectionsSyncOutcome],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ConnectionsSyncFacts {
        let targets = servers.filter(\.syncConnections).map { server in
            if case .offline(let since)? = health[server.name] {
                return ConnectionsSyncFacts.Target(server.name, offlineSince: since, hostId: server.hostId)
            }
            return ConnectionsSyncFacts.Target(server.name, hostId: server.hostId)
        }
        let failures = servers.compactMap { server in
            if case .failed(let failure, let at)? = outcomes[server.name] {
                Failed(machine: server.name, failure: failure, at: at)
            } else {
                nil
            }
        }
        let latest = failures.max { $0.at < $1.at }
        return ConnectionsSyncFacts(
            targets: targets,
            failure: latest.map { latest in
                ConnectionsSyncFacts.Failure(
                    machine: latest.machine,
                    reason: reason(of: latest.failure, at: latest.at, now: now, calendar: calendar)
                )
            }
        )
    }

    /// The last sync to a machine, which failed.
    private struct Failed {
        var machine: String
        var failure: ConnectionsSyncFailure
        var at: Date
    }

    /// Why a sync failed, as the line says it after the machine: `connection dropped at 14:20`.
    static func reason(
        of failure: ConnectionsSyncFailure,
        at date: Date,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> String {
        switch failure {
        case .host(.offline):
            "connection dropped at \(MachineTime.words(date, now: now, calendar: calendar))"
        case .host(.refused(let reason)):
            "the server refused: \(reason.rawValue)"
        case .host(let error):
            "the server answered \(error.kind)"
        case .source(let error):
            String(describing: error)
        }
    }
}
