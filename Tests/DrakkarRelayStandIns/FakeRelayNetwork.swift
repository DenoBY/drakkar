#if DEBUG
import DrakkarHost
import DrakkarLink
import DrakkarModel
import Foundation
import Synchronization

package final class FakeRelayNetwork: RelayNetwork {
    package struct Dial: Sendable {
        package let address: RelayAddress
        package let room: RelayRoom
        package let proxy: AgentProxy?
    }

    private struct State {
        var relays: [RelayRoom: FakeRelay] = [:]
        var failures: [RelayDialFailure] = []
        var dials: [Dial] = []
        var sockets: [RelayRoom: [FakeRelaySocket]] = [:]
        var listeners: [UUID: AsyncStream<Void>.Continuation] = [:]
        var isDown = false
        var leastBuild: String?
    }

    private let state = Mutex(State())
    private let waitBeforeOpening: @Sendable () async -> Void
    private let other: FakeRelayNetwork?

    /// The network of another machine: the same relay, its own changes.
    package init(beside other: FakeRelayNetwork) {
        waitBeforeOpening = {}
        self.other = other
    }

    package init(waitBeforeOpening: @escaping @Sendable () async -> Void) {
        self.waitBeforeOpening = waitBeforeOpening
        other = nil
    }

    package func add(_ relay: FakeRelay) {
        state.withLock { $0.relays[relay.room] = relay }
    }

    package func fail(_ failures: RelayDialFailure...) {
        state.withLock { $0.failures += failures }
    }

    package func open(
        _ address: RelayAddress,
        room: RelayRoom,
        through proxy: AgentProxy?
    ) async throws(RelayDialFailure) -> any RelaySocket {
        state.withLock { $0.dials.append(Dial(address: address, room: room, proxy: proxy)) }
        await waitBeforeOpening()
        return try state.withLock { state throws(RelayDialFailure) in
            guard state.failures.isEmpty else { throw state.failures.removeFirst() }
            guard !state.isDown else { throw .unreachable }
            let relay =
                other?.madeRelay(in: room, at: address) ?? state.relays[room]
                ?? FakeRelay(room, address: address.host)
            state.relays[room] = relay
            relay.leastBuild = state.leastBuild
            let socket = relay.connect()
            state.sockets[room, default: []].append(socket)
            return socket
        }
    }

    private func madeRelay(in room: RelayRoom, at address: RelayAddress) -> FakeRelay {
        state.withLock { state in
            let relay = state.relays[room] ?? FakeRelay(room, address: address.host)
            state.relays[room] = relay
            return relay
        }
    }

    package func changes() -> AsyncStream<Void> {
        let (stream, listener) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        listener.onTermination = { [weak self] _ in self?.state.withLock { $0.listeners[id] = nil } }
        state.withLock { $0.listeners[id] = listener }
        return stream
    }

    package func change() {
        for listener in state.withLock({ Array($0.listeners.values) }) { listener.yield() }
    }

    package var dials: [Dial] { state.withLock { $0.dials } }
    package var listenerCount: Int { state.withLock { $0.listeners.count } }

    /// Refuses the Macs and servers of a build before `build`, from their next entry on; `nil` lets any in.
    package func require(build: String?) {
        state.withLock { $0.leastBuild = build }
    }

    /// Cuts what is open and lets nothing open until ``comeBack()``.
    package func goDown() {
        let sockets = state.withLock { state in
            state.isDown = true
            return state.relays.values.flatMap { relay in
                (state.sockets[relay.room] ?? []).map { (relay, $0) }
            }
        }
        for (relay, socket) in sockets { relay.drop(socket, code: nil) }
    }

    package func comeBack() {
        state.withLock { $0.isDown = false }
        change()
    }

    package func relay(in room: RelayRoom) -> FakeRelay? { state.withLock { $0.relays[room] } }

    package var rooms: [RelayRoom] { state.withLock { Array($0.relays.keys) } }

    package func sockets(in room: RelayRoom) -> [FakeRelaySocket] { state.withLock { $0.sockets[room] ?? [] } }
}
#endif
