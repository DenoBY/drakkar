import DrakkarModel
import DrakkarProtocol
import Foundation
import Observation

@MainActor
protocol AgentViewer: AnyObject {
    var userIsAway: Bool { get }
    func isInSight(agent agentID: String) -> Bool
}

/// Leaves the questions agents' terminals hide to those terminals once the user looks at the agent.
///
/// On this Mac the terminal is where they are answered; until then they wait for an answer from elsewhere.
@Observable
final class PendingAsksStore {
    private struct Followed {
        let client: HostClient
        let task: Task<Void, Never>
    }

    private static let log = DrakkarLog(.agents)

    private var hidden: [HostID: [PendingAsk.ID: String]] = [:]
    @ObservationIgnored private var following: [HostID: Followed] = [:]
    @ObservationIgnored private var leaving: Set<PendingAsk.ID> = []
    @ObservationIgnored private var returning: Task<Void, Never>?
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private let nextInput: @Sendable () async -> Void
    @ObservationIgnored weak var viewer: (any AgentViewer)?

    init(nextInput: @escaping @Sendable () async -> Void) {
        self.nextInput = nextInput
    }

    // MARK: - From the hosts

    func follow(_ clients: [HostID: HostClient]) {
        if !isWatching {
            isWatching = true
            watch()
        }
        for (host, followed) in following where clients[host] !== followed.client {
            followed.task.cancel()
            following[host] = nil
            hidden[host] = nil
        }
        for (host, client) in clients where following[host] == nil {
            let task = Task { [weak self] in
                for await delivery in client.follow([.pendingAsks], afterLag: .fromSnapshots) {
                    guard !Task.isCancelled else { return }
                    self?.take(delivery, from: host)
                }
            }
            following[host] = Followed(client: client, task: task)
        }
    }

    func stop() {
        isWatching = false
        following.values.forEach { $0.task.cancel() }
        following = [:]
        returning?.cancel()
        returning = nil
    }

    private func take(_ delivery: EventDelivery, from host: HostID) {
        switch delivery {
        case .snapshot(_, let snapshots):
            let payload = snapshots.first { $0.topic == .pendingAsks }?.payload
            let asks = (try? payload?.decode([PendingAsk].self)) ?? []
            let told = asks.filter(\.isHiddenInTerminal).map { ($0.id, $0.seat.pane) }
            hidden[host] = Dictionary(told) { $1 }
        case .event(let event):
            switch event.body {
            case .askAppeared(let ask) where ask.isHiddenInTerminal: hidden[host, default: [:]][ask.id] = ask.seat.pane
            case .askClosed: UUID(uuidString: event.key).map { hidden[host]?[$0] = nil }
            default: return
            }
        }
        look()
    }

    // MARK: - What the user sees

    private func watch() {
        guard isWatching else { return }
        withObservationTracking {
            look()
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
    }

    func look() {
        guard let viewer else { return }
        let seen = hidden.flatMap { host, panes in
            panes.filter { viewer.isInSight(agent: $0.value) }.map { (host: host, ask: $0.key) }
        }
        guard !seen.isEmpty else {
            returning?.cancel()
            returning = nil
            return
        }
        guard !viewer.userIsAway else { return waitForUser() }
        for (host, ask) in seen { leave(ask, on: host) }
    }

    private func waitForUser() {
        guard returning == nil else { return }
        returning = Task { [weak self, nextInput] in
            await nextInput()
            guard !Task.isCancelled else { return }
            self?.returning = nil
            self?.look()
        }
    }

    private func leave(_ ask: PendingAsk.ID, on host: HostID) {
        guard let client = following[host]?.client, leaving.insert(ask).inserted else { return }
        Task { [weak self] in
            do {
                _ = try await client.call(.agentReturnAsk, PendingAskParams(id: ask))
            } catch {
                Self.log.error("A question in sight was not left to its terminal", error: error)
            }
            self?.leaving.remove(ask)
        }
    }
}
