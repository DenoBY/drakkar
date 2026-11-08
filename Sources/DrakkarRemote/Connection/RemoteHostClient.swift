import DrakkarProtocol
import Foundation

/// A server's `HostClient`, kept connected: it connects over a `RemoteLink`, notices the drop and
/// reconnects with backoff, at once after the Mac wakes or the network changes.
///
/// - The connection is live while the handshake and the heartbeat say so (`HostClient`), not while
///   an ssh process merely runs.
/// - A failure that only the user can fix (a refused key, a dismissed prompt, a host key that
///   changed, no `drakkar-host`) stops reconnecting until `reconnectNow()`: a password prompt must
///   not come back every few seconds.
/// - Calls go through `client` in any status: while disconnected they fail with `offline` at once.
package actor RemoteHostClient {
    /// Where the machine is, for its status in the window.
    package enum Status: Sendable, Hashable {
        /// Not started, or stopped.
        case stopped
        /// The first connect is under way.
        case connecting
        /// Connected; the handshake's answer tells the build and whether the host needs an update.
        case online(InitializeResult)
        /// The connection dropped at `since`; attempts go on.
        case reconnecting(since: Date)
        /// Still no connection after `offlineAfter`; attempts go on at the longest pause.
        case offline(since: Date)
        /// Attempts stopped until the user acts.
        case needsAttention(Problem)
    }

    /// What the user has to act on.
    package enum Problem: Sendable, Hashable {
        /// ssh could not sign in or run the host.
        case ssh(SSHFailure)
        /// The host refused the handshake.
        case refused(HostError)
    }

    /// Timings of reconnecting.
    package struct Configuration: Sendable {
        package var backoff = Backoff()
        /// How long after a drop the machine counts as offline rather than reconnecting.
        package var offlineAfter: Duration = .seconds(30)

        package init() {}
    }

    private enum Outcome {
        case connected(InitializeResult, any HostTransport)
        case retry
        case attention(Problem)
        case cancelled
    }

    /// When the connection was lost: the wall clock for the window, the monotonic clock for `offlineAfter`.
    private struct Drop {
        var date = Date()
        var at = ContinuousClock.now
    }

    private enum Kick {
        /// The user asked: it also ends `needsAttention`.
        case user
        /// The Mac woke or the network changed.
        case system
    }

    /// The machine's client: every call to the host goes through it.
    package nonisolated let client: HostClient
    /// Every change of `status`, for the one owner that shows it.
    package nonisolated let statusChanges: AsyncStream<Status>
    /// Where the machine is.
    package private(set) var status = Status.stopped
    private let link: any RemoteLink
    private let systemEvents: any SystemEventSource
    private let configuration: Configuration
    private let statusContinuation: AsyncStream<Status>.Continuation
    private var loop: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var waiting: (continuation: AsyncStream<Void>.Continuation, takesSystem: Bool)?
    private var stopped = false

    /// Creates the client of a machine; nothing connects until `start()`.
    ///
    /// - Parameters:
    ///   - client: The machine's `HostClient`; this object is the one consumer of its `stateChanges`.
    ///   - link: The way to the machine, normally an `SSHConnection`.
    ///   - systemEvents: Wake and network changes.
    ///   - configuration: Timings of reconnecting.
    package init(
        client: HostClient,
        link: any RemoteLink,
        systemEvents: any SystemEventSource,
        configuration: Configuration = Configuration()
    ) {
        self.client = client
        self.link = link
        self.systemEvents = systemEvents
        self.configuration = configuration
        (statusChanges, statusContinuation) = AsyncStream.makeStream(of: Status.self)
    }

    /// Starts connecting and keeps the connection up until `stop()`.
    package func start() {
        guard loop == nil, !stopped else { return }
        let events = systemEvents.events()
        listener = Task { [weak self] in
            for await _ in events {
                await self?.kick(.system)
            }
        }
        loop = Task { await self.run() }
    }

    /// Tries now: skips the pause before the next attempt, and ends `needsAttention`.
    package func reconnectNow() {
        kick(.user)
    }

    /// Disconnects for good and stops Drakkar's ssh master; pending calls fail with `offline`.
    package func stop() async {
        guard !stopped else { return }
        stopped = true
        listener?.cancel()
        loop?.cancel()
        await loop?.value
        await client.disconnect()
        await client.abandonPending()
        await link.close()
        publish(.stopped)
        statusContinuation.finish()
    }

    // MARK: - Loop

    private func run() async {
        var changes = client.stateChanges.makeAsyncIterator()
        var attempts = 0
        var lost: Drop?
        while !Task.isCancelled {
            publish(lost.map(lostStatus) ?? .connecting)
            switch await attempt() {
            case .cancelled:
                return
            case .attention(let problem):
                await attention(problem)
                (attempts, lost) = (0, nil)
            case .retry:
                lost = lost ?? Drop()
                attempts += 1
                await pause(after: attempts, lost: lost)
            case .connected(let result, let transport):
                publish(.online(result))
                guard await disconnected(&changes) else { return }
                let reason = await link.ended(transport)
                guard !Task.isCancelled else { return }
                if let reason, !reason.retriesOnItsOwn {
                    await attention(.ssh(reason))
                    (attempts, lost) = (0, nil)
                } else {
                    (attempts, lost) = (1, Drop())
                    await pause(after: attempts, lost: lost)
                }
            }
        }
    }

    /// One connect: ssh, then the handshake.
    private func attempt() async -> Outcome {
        let transport: any HostTransport
        do {
            transport = try await link.open()
        } catch {
            guard !Task.isCancelled else { return .cancelled }
            return error.retriesOnItsOwn ? .retry : .attention(.ssh(error))
        }
        do {
            return .connected(try await client.connect(over: transport), transport)
        } catch {
            // The channel may tell more than the handshake: no drakkar-host there, a refused key.
            let reason = await link.ended(transport)
            guard !Task.isCancelled else { return .cancelled }
            if let reason, !reason.retriesOnItsOwn { return .attention(.ssh(reason)) }
            return error == .offline ? .retry : .attention(.refused(error))
        }
    }

    /// Waits until the client's connection ends.
    ///
    /// - Returns: `false` when the loop was cancelled instead.
    private func disconnected(_ changes: inout AsyncStream<HostClient.State>.Iterator) async -> Bool {
        while let state = await changes.next(isolation: self) {
            // The stream also holds the states of earlier attempts: only the client's present state counts.
            if state == .disconnected, await client.state == .disconnected { return true }
        }
        return false
    }

    private func lostStatus(_ lost: Drop) -> Status {
        ContinuousClock.now - lost.at >= configuration.offlineAfter
            ? .offline(since: lost.date) : .reconnecting(since: lost.date)
    }

    private func pause(after attempt: Int, lost: Drop?) async {
        if let lost { publish(lostStatus(lost)) }
        await wait(for: configuration.backoff.delay(after: attempt), takesSystem: true)
    }

    private func attention(_ problem: Problem) async {
        publish(.needsAttention(problem))
        await wait(for: nil, takesSystem: false)
    }

    /// Waits for `delay`, or until a kick it takes; `nil` waits for the kick alone.
    private func wait(for delay: Duration?, takesSystem: Bool) async {
        let (kicks, continuation) = AsyncStream.makeStream(of: Void.self)
        waiting = (continuation, takesSystem)
        let timer = delay.map { delay in
            Task {
                try? await Task.sleep(for: delay)
                continuation.finish()
            }
        }
        for await _ in kicks {
            break
        }
        timer?.cancel()
        waiting = nil
    }

    private func kick(_ kick: Kick) {
        guard let waiting, kick == .user || waiting.takesSystem else { return }
        waiting.continuation.yield()
    }

    private func publish(_ status: Status) {
        guard status != self.status else { return }
        self.status = status
        statusContinuation.yield(status)
    }
}
