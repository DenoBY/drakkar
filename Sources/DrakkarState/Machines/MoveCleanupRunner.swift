import DrakkarModel
import DrakkarProtocol
import Foundation
import os

/// Ends the moves of workspaces the machines' journals keep from a window that is gone or a link that stayed away
/// (``MoveCleanup``): at the start and whenever a server answers anew, over every machine that answers.
///
/// One cleanup runs at a time; a change that comes during one starts another after it. The moves this window runs
/// are left alone (``excluding``), read once the journals are listed: a move that starts after that is in no list.
@MainActor
package final class MoveCleanupRunner {
    /// The moves the window runs now, which a cleanup leaves alone.
    package var excluding: () -> Set<UUID> = { [] }
    /// Told what became of each move a cleanup found; the default logs it.
    package var ended: ([UUID: MoveCleanup.Outcome]) -> Void = MoveCleanupRunner.log(_:)

    private let machines: MachineStore
    private var running: Task<Void, Never>?
    private var again = false
    private var hasRun = false
    /// The servers that answered when last told: one that answers anew is listed again.
    private var reached: Set<String> = []

    nonisolated private static let logger = Logger(subsystem: "dev.drakkar", category: "machines")

    package init(machines: MachineStore) {
        self.machines = machines
    }

    /// The servers that answer changed: a server that answers anew may hold a move a cleanup could not end before.
    package func reachChanged() {
        let now = Set(machines.reached.keys)
        defer { reached = now }
        guard !hasRun || !now.subtracting(reached).isEmpty else { return }
        start()
    }

    /// Runs a cleanup now, or once the one under way ended.
    package func start() {
        guard running == nil else {
            again = true
            return
        }
        hasRun = true
        running = Task { [weak self] in
            await self?.cleanUp()
            guard let self else { return }
            running = nil
            if again {
                again = false
                start()
            }
        }
    }

    /// Returns once no cleanup runs.
    package func finished() async {
        while let running { await running.value }
    }

    private func cleanUp() async {
        var clients: [HostID: HostClient] = [machines.thisMac.id: machines.thisMac.client]
        for (name, reach) in machines.reached {
            if let link = machines.link(of: name) { clients[reach.hostId] = link.client }
        }
        let everyMachine = machines.servers.allSatisfy { machines.reached[$0.name] != nil }
        var lists: [HostID: [MoveStatus]] = [:]
        for (id, client) in clients {
            do {
                lists[id] = try await HostWorkspaceMove(client: client).list()
            } catch {
                Self.logger.error("A machine did not list its moves: \(String(describing: error), privacy: .private)")
            }
        }
        // A machine that did not list may hold the other half of a move.
        let complete = everyMachine && lists.count == clients.count
        guard lists.values.contains(where: { !$0.isEmpty }) else { return }
        let outcomes = await MoveCleanup.run(
            lists: lists,
            clients: clients,
            everyMachine: complete,
            excluding: excluding()
        )
        if !outcomes.isEmpty { ended(outcomes) }
    }

    nonisolated private static func log(_ outcomes: [UUID: MoveCleanup.Outcome]) {
        for (id, outcome) in outcomes {
            switch outcome {
            case .finished, .takenBack, .waiting:
                logger.notice(
                    "A move left in the journals: \(id, privacy: .public) \(String(describing: outcome), privacy: .public)"
                )
            case .notReleased(let error), .failed(let error):
                logger.error(
                    "A move left in the journals did not end: \(id, privacy: .public) \(String(describing: error), privacy: .private)"
                )
            }
        }
    }
}
