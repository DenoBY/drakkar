import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Ends the moves left in the machines' journals (`move.list`) by a window that is gone, or a link that stayed away:
/// a move the machine it went to took goes on to its end, any other is taken back, and the workspace stays where it
/// was.
///
/// Only the machine a workspace went to knows that it took it, and a journal does not name the other machine: a move
/// whose other machine may not have been listed is ended only where that cannot leave the workspace on both machines,
/// else it waits for the other.
///
/// One window moves workspaces between the user's machines, and it leaves out the moves it runs: a move another window
/// ran would be taken back under it, the workspace still on the machine it was leaving.
package enum MoveCleanup {
    /// What the cleanup does with a move.
    package enum Step: Hashable, Sendable {
        /// The machine it went to took it: the one it left removes its copy, and both forget it.
        case finish
        /// Nothing took it: each machine takes back what it made, and the workspace stays where it was.
        case takeBack
        /// The machine that knows it cannot tell yet: it waits until the other machine is listed.
        case wait
    }

    /// What became of a move.
    package enum Outcome: Hashable, Sendable {
        /// It ended on the machine it went to, the machine it left without its copy.
        case finished
        /// It was taken back: the workspace is where it was.
        case takenBack
        /// It waits for a machine that was not listed.
        case waiting
        /// The machine it went to has the workspace, and the one it left kept its copy, as `error` tells: what changed
        /// there after the pack is only there.
        case notReleased(HostError)
        /// A step failed, as `error` tells: the next cleanup tries again.
        case failed(HostError)
    }

    /// The step of a move from what each machine's journal says of it.
    ///
    /// - Parameters:
    ///   - source: Where it is on the machine it leaves, `nil` when that machine does not know it or was not listed.
    ///   - target: Where it is on the machine it moves to, the same.
    ///   - everyMachine: True when every machine was listed: a move one machine alone knows is the other's no more.
    /// - Returns: What to do.
    package static func step(source: MoveStatus?, target: MoveStatus?, everyMachine: Bool) -> Step {
        if let target {
            guard target.step >= .committed else { return .takeBack }
            // Forgotten here while the machine it left still keeps its copy, it would be taken back there and stay on
            // both.
            return source != nil || everyMachine ? .finish : .wait
        }
        guard let source else { return .wait }
        // The machine it went to forgets it only once the one it left released it, or when it was taken back.
        if source.step >= .released { return .finish }
        return everyMachine ? .takeBack : .wait
    }

    /// Ends each move the machines' journals keep but those of `excluding`, such as the moves a window runs now.
    ///
    /// - Parameters:
    ///   - lists: What `move.list` answered, by machine.
    ///   - clients: The client of each machine listed.
    ///   - everyMachine: True when `lists` holds every machine the user has.
    ///   - excluding: Moves to leave alone.
    /// - Returns: What became of each move found.
    package static func run(
        lists: [HostID: [MoveStatus]],
        clients: [HostID: HostClient],
        everyMachine: Bool,
        excluding: Set<UUID> = []
    ) async -> [UUID: Outcome] {
        var sides: [UUID: (source: HostID?, target: HostID?)] = [:]
        var statuses: [UUID: (source: MoveStatus?, target: MoveStatus?)] = [:]
        for (machine, list) in lists {
            for status in list where !excluding.contains(status.id) {
                switch status.role {
                case .source:
                    sides[status.id, default: (nil, nil)].source = machine
                    statuses[status.id, default: (nil, nil)].source = status
                case .target:
                    sides[status.id, default: (nil, nil)].target = machine
                    statuses[status.id, default: (nil, nil)].target = status
                }
            }
        }
        var outcomes: [UUID: Outcome] = [:]
        for (id, found) in statuses {
            let source = sides[id]?.source.flatMap { clients[$0] }.map(HostWorkspaceMove.init(client:))
            let target = sides[id]?.target.flatMap { clients[$0] }.map(HostWorkspaceMove.init(client:))
            switch step(source: found.source, target: found.target, everyMachine: everyMachine) {
            case .wait:
                outcomes[id] = .waiting
            case .takeBack:
                outcomes[id] = await takeBack(id, source: source, target: target)
                guard outcomes[id] == .failed(.move(.committed)), target != nil else { continue }
                // The target took the workspace instead, as a commit cut short leaves it with work done in it since.
                outcomes[id] =
                    source != nil || everyMachine
                    ? await finish(id, source: source, target: target, released: found.source?.step) : .waiting
            case .finish:
                outcomes[id] = await finish(id, source: source, target: target, released: found.source?.step)
            }
        }
        return outcomes
    }

    /// Takes the move back on the machines that keep it, the target first: once the target took it, nothing is.
    private static func takeBack(_ id: UUID, source: HostWorkspaceMove?, target: HostWorkspaceMove?) async -> Outcome {
        do throws(HostError) {
            if let target {
                try await target.abortSessions(id)
                try await target.abort(id)
            }
            if let source {
                try await source.abortSessions(id)
                try await source.abort(id)
            }
            return .takenBack
        } catch {
            return .failed(error)
        }
    }

    /// Removes the source's copy of a move the target took, then forgets it on both.
    private static func finish(
        _ id: UUID,
        source: HostWorkspaceMove?,
        target: HostWorkspaceMove?,
        released: MoveStatus.Step?
    ) async -> Outcome {
        if let source, let released, released < .released {
            do throws(HostError) {
                try await source.release(id)
                try await source.releaseSessions(id)
            } catch .move(.changed(let paths)) {
                return .notReleased(.move(.changed(paths)))
            } catch .move(.notRemoved(let reason)) {
                return .notReleased(.move(.notRemoved(reason)))
            } catch {
                return .failed(error)
            }
        }
        do throws(HostError) {
            try await source?.finish(id)
            try await target?.finish(id)
            return .finished
        } catch {
            return .failed(error)
        }
    }
}
