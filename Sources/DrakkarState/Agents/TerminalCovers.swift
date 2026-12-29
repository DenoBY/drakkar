import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

package struct TerminalCover: Hashable, Sendable {
    package enum Stage: Hashable, Sendable {
        case arriving
        case controlled
        case takingBack
        case redrawing(Int)
    }

    package var device: DeviceKind?
    package internal(set) var stage: Stage

    package var word: String? { stage == .arriving ? nil : device?.word ?? "device" }
}

@Observable
package final class TerminalCovers {
    private struct Followed {
        let client: HostClient
        let task: Task<Void, Never>
    }

    private struct Controlled {
        let host: HostID
        let session: TerminalSessionID
        let control: UInt32
    }

    static let redrawLimit = Duration.seconds(1)
    private static let log = DrakkarLog(.agents)

    package private(set) var shown: [String: TerminalCover] = [:]
    @ObservationIgnored private var controlled: [String: Controlled] = [:]
    @ObservationIgnored private var endedHere: [String: UInt32] = [:]
    @ObservationIgnored private var following: [HostID: Followed] = [:]
    @ObservationIgnored private var limits: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var redraws = 0
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    // MARK: - From the hosts

    func follow(_ clients: [HostID: HostClient]) {
        for (host, followed) in following where clients[host] !== followed.client {
            followed.task.cancel()
            following[host] = nil
            releaseAll(of: host)
        }
        for (host, client) in clients where following[host] == nil {
            let task = Task { [weak self] in
                guard await client.controlsTerminals() else { return }
                for await delivery in client.follow([.terminals], afterLag: .fromSnapshots) {
                    guard !Task.isCancelled else { return }
                    self?.take(delivery, from: host)
                }
            }
            following[host] = Followed(client: client, task: task)
        }
    }

    func stop() {
        following.values.forEach { $0.task.cancel() }
        following = [:]
        limits.values.forEach { $0.cancel() }
        limits = [:]
    }

    private func take(_ delivery: EventDelivery, from host: HostID) {
        switch delivery {
        case .snapshot(_, let snapshots):
            let payload = snapshots.first { $0.topic == .terminals }?.payload
            let states = (try? payload?.decode([AgentTerminalState].self)) ?? []
            releaseAll(of: host, but: Set(states.map(\.sessionId)))
            for state in states { take(state, from: host) }
        case .event(let event):
            switch event.body {
            case .terminalChanged(let state): take(state, from: host)
            case .terminalClosed:
                let agent = controlled.first { $0.value.host == host && $0.value.session.rawValue == event.key }?.key
                if let agent { release(agent) }
            default: return
            }
        }
    }

    func take(_ state: AgentTerminalState, from host: HostID) {
        let agent = state.agentID
        guard let controller = state.controller else { return release(agent) }
        guard endedHere[agent] != state.control else { return }
        endedHere[agent] = nil
        limits.removeValue(forKey: agent)?.cancel()
        controlled[agent] = Controlled(host: host, session: state.sessionId, control: state.control)
        let cover = TerminalCover(device: controller.device, stage: .controlled)
        if shown[agent] != cover { shown[agent] = cover }
    }

    private func releaseAll(of host: HostID, but kept: Set<TerminalSessionID> = []) {
        for (agent, held) in controlled where held.host == host && !kept.contains(held.session) { release(agent) }
    }

    private func release(_ agent: String) {
        controlled[agent] = nil
        endedHere[agent] = nil
        guard let stage = shown[agent]?.stage else { return }
        if stage == .controlled { limit(agent) }
        awaitRedraw(of: agent)
    }

    package func sizeChanged(ofAgent agent: String, isHeld: Bool) {
        if isHeld, shown[agent] == nil {
            shown[agent] = TerminalCover(stage: .arriving)
        } else if !isHeld, shown[agent]?.stage == .arriving {
            shown[agent] = nil
        }
    }

    // MARK: - Back to the user

    package func takeBack(agent: String, size: TerminalGrid?) {
        guard shown[agent]?.stage == .controlled, let held = controlled.removeValue(forKey: agent) else { return }
        shown[agent]?.stage = .takingBack
        limit(agent)
        endedHere[agent] = held.control
        let client = following[held.host]?.client
        Task { [weak self] in
            do throws(HostError) {
                guard let client else { throw .offline }
                let params = TerminalControlTakeParams(sessionId: held.session, size: TerminalSize(grid: size))
                _ = try await client.call(.terminalControlTake, params)
            } catch {
                Self.log.error("A terminal was not taken back on its machine", error: error)
                if self?.endedHere[agent] == held.control { self?.endedHere[agent] = nil }
            }
            self?.awaitRedraw(of: agent)
        }
    }

    private func awaitRedraw(of agent: String) {
        guard let stage = shown[agent]?.stage else { return }
        if case .redrawing = stage { return }
        guard controlled[agent] == nil else { return }
        redraws += 1
        shown[agent]?.stage = .redrawing(redraws)
    }

    package func drawn(_ redraw: Int, agent: String) {
        if shown[agent]?.stage == .redrawing(redraw) { lift(agent) }
    }

    private func limit(_ agent: String) {
        limits[agent]?.cancel()
        limits[agent] = Task { [weak self, sleep] in
            guard (try? await sleep(Self.redrawLimit)) != nil else { return }
            self?.lift(agent)
        }
    }

    private func lift(_ agent: String) {
        limits.removeValue(forKey: agent)?.cancel()
        shown[agent] = nil
    }
}

extension HostClient {
    fileprivate nonisolated func controlsTerminals() async -> Bool {
        for await state in await states() {
            if case .connected(let host, .compatible) = state, host.capabilities.contains(.terminalControl) {
                return true
            }
        }
        return false
    }
}
