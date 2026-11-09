import DrakkarModel
import DrakkarProtocol
import Observation
import os

/// A machine Drakkar works on, and the client of its host.
package struct Machine: Identifiable, Sendable {
    package let id: HostID
    /// The client of the machine's host: the only way to the machine's data.
    package let client: HostClient
}

/// The machines and the clients of their hosts: this Mac, whose host runs in the app.
@MainActor
@Observable
package final class MachineStore {
    /// This Mac: its host's engine runs in the app, behind the same client as a server's.
    package let thisMac: Machine
    @ObservationIgnored private let connectToThisMac: @Sendable () async -> any HostTransport
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private var isStopped = false
    /// The connection ended while an attempt to connect still ran: the attempt tries again when it ends.
    @ObservationIgnored private var endedDuringAttempt = false
    @ObservationIgnored private var retryDelay = MachineStore.firstRetryDelay
    /// Whether the first attempt to connect ended connected; `nil` while it runs.
    @ObservationIgnored private var firstAttemptConnected: Bool?
    @ObservationIgnored private var firstAttemptWaiters: [CheckedContinuation<Bool, Never>] = []

    private static let log = Logger(subsystem: "dev.drakkar", category: "machines")
    private static let firstRetryDelay = Duration.milliseconds(100)
    private static let longestRetryDelay = Duration.seconds(5)

    package init(thisMac host: LocalHost) {
        thisMac = Machine(id: host.hostId, client: host.client)
        connectToThisMac = host.connect
    }

    /// Connects to this Mac's host, and again whenever the connection ends: this Mac is always online.
    func start() {
        guard watch == nil, !isStopped else { return }
        // The task holds the client's state changes, not the client: they finish when the client goes.
        let changes = thisMac.client.stateChanges
        watch = Task { [weak self] in
            for await state in changes {
                self?.follow(state)
            }
        }
        connect(after: .zero)
    }

    /// Waits for the first attempt to connect to this Mac's host to end.
    ///
    /// - Returns: True when it connected; false when it did not, such as when the host never answered the handshake,
    ///   or the store stopped first.
    func firstAttempt() async -> Bool {
        if let firstAttemptConnected { return firstAttemptConnected }
        return await withCheckedContinuation { firstAttemptWaiters.append($0) }
    }

    /// Closes the connections, before the app quits.
    func stop() async {
        isStopped = true
        endFirstAttempt(connected: false)
        watch?.cancel()
        connecting?.cancel()
        watch = nil
        connecting = nil
        await thisMac.client.disconnect()
    }

    private func follow(_ state: HostClient.State) {
        switch state {
        case .connected:
            retryDelay = Self.firstRetryDelay
        case .disconnected:
            guard !isStopped else { return }
            guard connecting == nil else {
                endedDuringAttempt = true
                return
            }
            retry()
        case .connecting:
            break
        }
    }

    private func connect(after delay: Duration) {
        let client = thisMac.client
        let connectToThisMac = connectToThisMac
        connecting = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            let transport = await connectToThisMac()
            var connected = false
            do throws(HostError) {
                try await client.connect(over: transport)
                connected = true
            } catch {
                // A handshake cut short by `stop()` is the app quitting, not a failure.
                if !Task.isCancelled {
                    Self.log.error("This Mac's host did not connect: \(error.kind, privacy: .public)")
                }
            }
            self?.attemptEnded(connected: connected)
        }
    }

    private func attemptEnded(connected: Bool) {
        connecting = nil
        endFirstAttempt(connected: connected)
        guard endedDuringAttempt else { return }
        endedDuringAttempt = false
        if !isStopped { retry() }
    }

    /// Tells the waiters of ``firstAttempt()`` how the first attempt ended; later attempts tell nothing.
    private func endFirstAttempt(connected: Bool) {
        guard firstAttemptConnected == nil else { return }
        firstAttemptConnected = connected
        for waiter in firstAttemptWaiters { waiter.resume(returning: connected) }
        firstAttemptWaiters = []
    }

    private func retry() {
        connect(after: retryDelay)
        retryDelay = min(retryDelay * 2, Self.longestRetryDelay)
    }
}
