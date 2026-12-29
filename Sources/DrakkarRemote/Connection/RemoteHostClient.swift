import DrakkarModel
import DrakkarProtocol
import Foundation

/// A server's `HostClient`, kept connected: it connects over a `RemoteLink`, notices the drop and
/// reconnects with backoff, at once after the Mac wakes or the network changes.
///
/// - The connection is live while the handshake and the heartbeat say so (`HostClient`), not while
///   an ssh process merely runs.
/// - A failure that only the user can fix (a refused key, a dismissed prompt, a host key that
///   changed, no `drakkar-host`) stops reconnecting until `reconnectNow()`: a password prompt must
///   not come back every few seconds. Only the first connect and the user's Reconnect may ask; an
///   automatic reconnect that would ask stops with `signInNeeded` instead.
/// - A host that answers with another `hostId` than the machine's is never online, until the user takes it for the
///   machine (``takeHost(_:)``); a machine without one takes the first host that answers.
/// - With an installer, a machine without this build's host, or whose host answers with another build, gets it
///   installed (`updating`), and the next connect runs it: its daemon takes over from the old one by handover. A
///   machine whose host folder is another host's, or no host's yet, gets nothing before the user takes that host.
///   One with a newer build than this Mac's keeps it and gets nothing: it needs this Mac updated.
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
        /// This build's host is being installed on the machine.
        case updating
        /// Attempts stopped until the user acts.
        case needsAttention(Problem)
    }

    /// What the user has to act on.
    package enum Problem: Sendable, Hashable {
        /// ssh could not sign in or run the host.
        case ssh(SSHFailure)
        /// The host refused the handshake.
        case refused(HostError)
        /// Another host answered, or its folder is another host's: the address now leads to another server, or it was
        /// reinstalled.
        case wrongHost(AnotherHost)
        /// This build's host could not be installed.
        case install(HostInstallFailure)
    }

    /// The host at a machine's address in place of the machine's own.
    package struct AnotherHost: Sendable, Hashable {
        /// Its id; `nil` when none was made there yet, so the first host to start there makes one.
        package var id: HostID?
        /// Its build; `nil` when only its folder was read, before an install.
        package var build: String?

        package init(id: HostID?, build: String? = nil) {
            self.id = id
            self.build = build
        }
    }

    /// How the attempts to reach a machine that does not answer go, for the strip that tells it.
    ///
    /// Why the last one failed and when, when the next one starts, and the one under way; empty while connected.
    package struct Tries: Sendable, Hashable {
        /// Who started the attempt under way.
        package enum Attempt: Sendable, Hashable {
            /// The client on its own, after its pause, a wake or a change of network.
            case automatic
            /// The user, with Reconnect: they wait for it.
            case user
        }

        /// Why the last attempt failed; `nil` before one failed since the last connect, or when ssh told nothing.
        package var failure: SSHFailure?
        /// When the last attempt failed.
        package var failedAt: Date?
        /// When the next attempt starts on its own; `nil` while one runs, or when none starts without the user.
        package var nextAt: Date?
        /// The attempt under way, `nil` between attempts.
        package var attempt: Attempt?

        package init(failure: SSHFailure? = nil, failedAt: Date? = nil, nextAt: Date? = nil, attempt: Attempt? = nil) {
            self.failure = failure
            self.failedAt = failedAt
            self.nextAt = nextAt
            self.attempt = attempt
        }
    }

    /// Timings of reconnecting.
    package struct Configuration: Sendable {
        package var backoff = Backoff()
        /// How long after a drop the machine counts as offline rather than reconnecting.
        package var offlineAfter: Duration = .seconds(30)
        /// How long a connection that looks online has to answer a PING after the Mac woke or the network changed.
        package var probeLimit: Duration = .seconds(3)
        /// How long it has to answer another before its ssh master is closed: a slow network may be carrying an upload.
        package var secondProbeLimit: Duration = .seconds(2)

        package init() {}
    }

    private enum Outcome {
        case connected(InitializeResult, any HostTransport)
        /// The machine has no host of this build, or one of another build answered; `confirmed` once that host's
        /// handshake told it is the machine's.
        case install(confirmed: Bool)
        /// A failure that trying again may get past, with what ssh told of it; `nil` when it told nothing.
        case retry(SSHFailure?)
        case attention(Problem)
        case cancelled
    }

    /// When the connection was lost: the wall clock for the window, the monotonic clock for `offlineAfter`.
    private struct Drop {
        var date = Date()
        var at = ContinuousClock.now
    }

    private enum Kick: Equatable {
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
    /// Every change of `tries`, for the one owner that shows it.
    package nonisolated let triesChanges: AsyncStream<Tries>
    /// How the attempts to reach the machine go.
    package private(set) var tries = Tries()
    private let triesContinuation: AsyncStream<Tries>.Continuation
    private let link: any RemoteLink
    private let installer: (any HostInstalling)?
    private let systemEvents: any SystemEventSource
    private let configuration: Configuration
    private let statusContinuation: AsyncStream<Status>.Continuation
    /// The readers of ``statuses()``, by id.
    private var observers: [UUID: AsyncStream<Status>.Continuation] = [:]
    private var loop: Task<Void, Never>?
    private var listener: Task<Void, Never>?
    private var expectedHost: HostID?
    private var waiting: (continuation: AsyncStream<Kick>.Continuation, takesSystem: Bool)?
    /// A kick that came while no pause waited: the next pause is skipped.
    private var missedKick: Kick?
    /// The number of the last attempt to connect that started, counted from the start.
    private var attemptsStarted = 0
    /// The callers of ``attemptNow()``, by the number of the attempt each waits to end.
    private var attemptWaiters: [(attempt: Int, continuation: CheckedContinuation<Bool, Never>)] = []
    /// The install under way: the user's Reconnect stops it and tries again at once.
    private var installing: Task<Result<Void, HostInstallFailure>, Never>?

    /// Whether a kick waits for the next pause.
    var hasMissedKick: Bool { missedKick != nil }
    /// Whether a connection that looks online is being checked after a wake or a change of network.
    private(set) var probing = false
    private var foundSilenceBehindHealthyLink = false
    private var stopped = false

    /// Creates the client of a machine; nothing connects until `start()`.
    ///
    /// - Parameters:
    ///   - client: The machine's `HostClient`; this object is the one consumer of its `stateChanges`.
    ///   - expectedHost: The machine's `hostId`; `nil` before the first install, when any is taken.
    ///   - link: The way to the machine, normally an `SSHConnection`.
    ///   - installer: Puts this build's host on the machine; `nil` leaves a machine without it `needsAttention`.
    ///   - systemEvents: Wake and network changes.
    ///   - configuration: Timings of reconnecting.
    package init(
        client: HostClient,
        expectedHost: HostID? = nil,
        link: any RemoteLink,
        installer: (any HostInstalling)? = nil,
        systemEvents: any SystemEventSource,
        configuration: Configuration = Configuration()
    ) {
        self.client = client
        self.expectedHost = expectedHost
        self.link = link
        self.installer = installer
        self.systemEvents = systemEvents
        self.configuration = configuration
        (statusChanges, statusContinuation) = AsyncStream.makeStream(of: Status.self)
        (triesChanges, triesContinuation) = AsyncStream.makeStream(of: Tries.self)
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

    /// Takes the host that answered in place of the machine's for the machine from now on, as Use this server asks.
    ///
    /// The next attempt connects to it: ``reconnectNow()`` makes it.
    ///
    /// - Parameter host: The host the user agreed to; `nil` for the first host to start there, where none was yet.
    /// - Returns: Whether it was taken: false once another host answered since, or the client moved on.
    package func takeHost(_ host: HostID?) -> Bool {
        guard case .needsAttention(.wrongHost(let answered)) = status, answered.id == host else { return false }
        Self.log.notice("Server \(machine): takes the host that answered, \(Self.words(of: host))")
        expectedHost = host
        return true
    }

    /// Tries now, as ``reconnectNow()``, and waits for the end of the attempt it starts.
    ///
    /// A failed attempt may leave the status as it was (`offline` since the same moment): this tells its end anyway.
    ///
    /// - Returns: Whether that attempt connected; true at once while online, false once stopped.
    package func attemptNow() async -> Bool {
        if case .online = status { return true }
        guard !stopped, loop != nil else { return false }
        // The attempt under way, if any, started before the kick: the next one is the user's.
        let attempt = attemptsStarted + 1
        kick(.user)
        return await withCheckedContinuation { attemptWaiters.append((attempt, $0)) }
    }

    /// Disconnects for good and stops Drakkar's ssh master; pending calls fail with `offline`.
    ///
    /// The app calls it for every machine when it quits, so no master of Drakkar's stays signed in.
    package func stop() async {
        await stop(keepingLink: false)
    }

    /// Disconnects for good; pending calls fail with `offline`.
    ///
    /// - Parameter keepingLink: Whether the ssh master stays signed in, for commands its owner still runs over it and
    ///   then closes it itself, as Remove machine deletes the host's folder once the host it stopped is gone.
    package func stop(keepingLink: Bool) async {
        guard !stopped else { return }
        stopped = true
        listener?.cancel()
        loop?.cancel()
        await loop?.value
        await client.disconnect()
        await client.abandonPending()
        if !keepingLink { await link.close() }
        endAttempts(connected: false)
        publish(.stopped)
        publish(Tries())
        statusContinuation.finish()
        triesContinuation.finish()
        observers.values.forEach { $0.finish() }
        observers = [:]
    }

    /// The status now, then each change until the client stops, for any number of readers beside the one of
    /// ``statusChanges``: a wait for the machine follows it rather than asking the status again and again.
    package func statuses() -> AsyncStream<Status> {
        let (stream, continuation) = AsyncStream.makeStream(of: Status.self)
        continuation.yield(status)
        guard !stopped else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        observers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.dropObserver(id) }
        }
        return stream
    }

    private func dropObserver(_ id: UUID) {
        observers[id] = nil
    }

    // MARK: - Loop

    /// Where the loop is between attempts.
    private struct LoopState {
        /// Attempts since the last connect that went through or the user acted.
        var attempts = 0
        var lost: Drop?
        /// Whether the next attempt is the user's and may ask; the first connect is.
        var interactive = true
        /// Whether this build was installed since the last connect that went through: another install would not help.
        var installed = false
    }

    private func run() async {
        var changes = client.stateChanges.makeAsyncIterator()
        var state = LoopState()
        while !Task.isCancelled {
            publishAttempt(state)
            attemptsStarted += 1
            let number = attemptsStarted
            // A user's kick during an automatic attempt makes it theirs: what they wait for is under way.
            let starter: Tries.Attempt = state.interactive ? .user : .automatic
            changeTries {
                $0.attempt = starter
                $0.nextAt = nil
            }
            let outcome = await attempt(interactive: state.interactive)
            state.interactive = false
            attemptEnded(number, outcome)
            changeTries { $0.attempt = nil }
            switch outcome {
            case .cancelled:
                return
            case .install(let confirmed):
                guard await install(&state, confirmed: confirmed) else { return }
            case .attention(let problem):
                await needsUser(problem, &state)
            case .retry(let failure):
                failed(failure)
                await retry(&state)
            case .connected(let result, let transport):
                state.installed = false
                publish(Tries())
                publish(.online(result))
                guard await disconnected(&changes) else { return }
                let reason = await reasonOfDrop(transport)
                guard !Task.isCancelled else { return }
                logDrop(reason)
                failed(reason ?? .timedOut)
                if let reason, !reason.retriesOnItsOwn {
                    await needsUser(.ssh(reason), &state)
                } else {
                    (state.attempts, state.lost) = (0, Drop())
                    await retry(&state)
                }
            }
        }
    }

    private func reasonOfDrop(_ transport: any HostTransport) async -> SSHFailure? {
        let reason = await link.ended(transport)
        defer { foundSilenceBehindHealthyLink = false }
        return foundSilenceBehindHealthyLink ? .timedOut : reason
    }

    /// Tells the callers of ``attemptNow()`` waiting for attempt `number` or an earlier one how it ended; an attempt
    /// that leads to an install ends with the attempt after it, and one that connected ends every wait.
    private func attemptEnded(_ number: Int, _ outcome: Outcome) {
        if case .install = outcome { return }
        if case .connected = outcome {
            // A kick that came during the attempt asked for what it did: no attempt follows while online.
            missedKick = nil
            endAttempts(connected: true)
        } else {
            endAttempts(connected: false, through: number)
        }
    }

    /// Resumes the callers of ``attemptNow()`` waiting for attempt `number` or an earlier one; all of them by default.
    private func endAttempts(connected: Bool, through number: Int = .max) {
        let ended = attemptWaiters.filter { $0.attempt <= number }
        attemptWaiters.removeAll { $0.attempt <= number }
        for waiter in ended { waiter.continuation.resume(returning: connected) }
    }

    /// Installs this build's host after a connect found none there, or another build; on a machine with a host of its
    /// own, only where its folder is still that host's.
    ///
    /// - Parameters:
    ///   - state: The loop's state.
    ///   - confirmed: Whether the host there already answered as the machine's.
    /// - Returns: `false` when the loop was cancelled meanwhile.
    private func install(_ state: inout LoopState, confirmed: Bool) async -> Bool {
        guard let installer, !state.installed else {
            await needsUser(state.installed ? .install(.notTakenUp) : .ssh(.commandNotFound), &state)
            return true
        }
        do throws(HostInstallFailure) {
            // Megabytes of the binary would go for nothing to an install the user has not taken.
            if !confirmed, let expectedHost,
                let another = Self.another(try await installer.installedHost(), than: expectedHost)
            {
                guard !Task.isCancelled else { return false }
                await needsUser(.wrongHost(another), &state)
                return true
            }
            guard !Task.isCancelled else { return false }
        } catch {
            guard !Task.isCancelled else { return false }
            await installFailed(error, &state)
            return true
        }
        publish(.updating)
        let installing = Task { await Self.result(of: installer) }
        self.installing = installing
        let result = await withTaskCancellationHandler {
            await installing.value
        } onCancel: {
            installing.cancel()
        }
        self.installing = nil
        guard !Task.isCancelled else { return false }
        switch result {
        case .success:
            state.installed = true
            (state.attempts, state.lost) = (0, nil)
        case .failure where installing.isCancelled:
            // The user's Reconnect: their attempt starts now, and installs anew if the host is still missing.
            missedKick = nil
            (state.attempts, state.lost, state.interactive) = (0, nil, true)
        case .failure(let error):
            await installFailed(error, &state)
        }
        return true
    }

    private static func result(of installer: any HostInstalling) async -> Result<Void, HostInstallFailure> {
        do throws(HostInstallFailure) {
            try await installer.install()
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func installFailed(_ error: HostInstallFailure, _ state: inout LoopState) async {
        if error.retriesOnItsOwn {
            await retry(&state)
        } else {
            await needsUser(.install(error), &state)
        }
    }

    /// The host a machine's folder belongs to when it is not `expected`; `nil` when it is, or when the folder does not
    /// tell, and the install goes on as before.
    private static func another(_ installed: InstalledHost, than expected: HostID) -> AnotherHost? {
        switch installed {
        case .host(let id): id == expected ? nil : AnotherHost(id: id)
        case .newID: AnotherHost(id: nil)
        case .unreadable: nil
        }
    }

    /// Shows the attempt about to start; after an install the machine stays `updating` until the connect to the new
    /// build is through.
    private func publishAttempt(_ state: LoopState) {
        if state.installed, state.lost == nil { return }
        publish(state.lost.map(lostStatus) ?? .connecting)
    }

    /// Shows the problem and waits for the user; their attempt starts afresh.
    private func needsUser(_ problem: Problem, _ state: inout LoopState) async {
        if case .ssh(let failure) = problem { failed(failure) }
        state.interactive = await attention(problem)
        (state.attempts, state.lost, state.installed) = (0, nil, false)
    }

    /// Counts a failed attempt and waits out its pause.
    private func retry(_ state: inout LoopState) async {
        state.lost = state.lost ?? Drop()
        state.attempts += 1
        state.interactive = await pause(after: state.attempts, lost: state.lost)
    }

    /// One connect: ssh, then the handshake, then the host's identity.
    private func attempt(interactive: Bool) async -> Outcome {
        let transport: any HostTransport
        do {
            transport = try await link.open(interactive: interactive)
        } catch {
            guard !Task.isCancelled else { return .cancelled }
            return error.retriesOnItsOwn ? .retry(error) : .attention(.ssh(error))
        }
        let result: InitializeResult
        do {
            switch try await handshake(over: transport) {
            case .connected(let answer): result = answer
            case .anotherHost(let answer):
                return .attention(.wrongHost(AnotherHost(id: answer.hostId, build: answer.build)))
            }
        } catch {
            let hostAnsweredOnTheChannel = error != .offline
            guard !hostAnsweredOnTheChannel else { return Task.isCancelled ? .cancelled : .attention(.refused(error)) }
            // The channel may tell more than the handshake: no drakkar-host there, a refused key.
            let reason = await link.ended(transport)
            guard !Task.isCancelled else { return .cancelled }
            if reason == .commandNotFound { return .install(confirmed: false) }
            if let reason, !reason.retriesOnItsOwn { return .attention(.ssh(reason)) }
            return .retry(reason)
        }
        return await outcome(of: result, over: transport)
    }

    private func outcome(of result: InitializeResult, over transport: any HostTransport) async -> Outcome {
        if let newer = NewerServer(among: [result.build], than: client.build) {
            await client.disconnect()
            return .attention(.install(.serverIsNewer(newer)))
        }
        // The proxy of this build answers only for a daemon of its build or a newer one: another build there is
        // another binary in this build's folder.
        if installer != nil, case .connected(_, .hostUpdateNeeded) = await client.state {
            await client.disconnect()
            return .install(confirmed: true)
        }
        return .connected(result, transport)
    }

    /// Runs the handshake with the machine's host; another host is hung up on before the client counts as connected,
    /// so nothing waiting goes to it.
    ///
    /// The first host to answer a machine without one is the machine's from now on: another one later is not taken
    /// unasked.
    private func handshake(over transport: any HostTransport) async throws(HostError) -> HostClient.Handshake {
        if let expectedHost { return try await client.connect(over: transport, expecting: expectedHost) }
        let answer = try await client.connect(over: transport)
        if expectedHost == nil { expectedHost = answer.hostId }
        return .connected(answer)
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

    /// Waits before the next attempt, or not at all after a kick that came meanwhile.
    ///
    /// - Returns: Whether the user ended the pause, so the next attempt may ask.
    private func pause(after attempt: Int, lost: Drop?) async -> Bool {
        if let lost { publish(lostStatus(lost)) }
        if let kick = missedKick {
            missedKick = nil
            return kick == .user
        }
        let delay = configuration.backoff.delay(after: attempt)
        changeTries { $0.nextAt = Date().addingTimeInterval(Self.seconds(delay)) }
        return await wait(for: delay, takesSystem: true) == .user
    }

    /// Notes a failed attempt: why, and now.
    private func failed(_ failure: SSHFailure?) {
        changeTries {
            $0.failure = failure
            $0.failedAt = Date()
        }
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    /// Shows the problem and waits for the user.
    ///
    /// - Returns: `true`: the next attempt is the user's.
    private func attention(_ problem: Problem) async -> Bool {
        publish(.needsAttention(problem))
        // An attempt that led to an install ends here when the install stops for the user.
        endAttempts(connected: false, through: attemptsStarted)
        if missedKick == .user {
            missedKick = nil
            return true
        }
        missedKick = nil
        _ = await wait(for: nil, takesSystem: false)
        return true
    }

    /// Waits for `delay`, or until a kick it takes; `nil` waits for the kick alone.
    ///
    /// - Returns: The kick that ended the wait, `nil` when the delay ran out.
    private func wait(for delay: Duration?, takesSystem: Bool) async -> Kick? {
        let (kicks, continuation) = AsyncStream.makeStream(of: Kick.self)
        waiting = (continuation, takesSystem)
        let timer = delay.map { delay in
            Task {
                try? await Task.sleep(for: delay)
                continuation.finish()
            }
        }
        var kick: Kick?
        for await received in kicks {
            kick = received
            break
        }
        timer?.cancel()
        waiting = nil
        return kick
    }

    private func kick(_ kick: Kick) {
        if kick == .user, tries.attempt == .automatic { changeTries { $0.attempt = .user } }
        if kick == .user, let installing {
            installing.cancel()
            return
        }
        if let waiting {
            if kick == .user || waiting.takesSystem { waiting.continuation.yield(kick) }
            return
        }
        if case .online = status {
            guard kick == .system, !probing else { return }
            probing = true
            let attempt = attemptsStarted
            Task { await probe(attempt) }
            return
        }
        // Mid-attempt: remembered, so the next pause does not swallow it.
        if missedKick != .user { missedKick = kick }
    }

    /// Checks a connection that looks online after the Mac woke or the network changed, and drops it when the host
    /// does not answer: a channel over a dead network can still look open to ssh until its keepalives run out, and
    /// the heartbeat would notice only after its misses.
    ///
    /// - Parameter attempt: The attempt that connected it.
    private func probe(_ attempt: Int) async {
        defer { probing = false }
        let looksUp = await link.isHealthy()
        if looksUp, await client.answers(within: configuration.probeLimit) { return }
        // Re-check after await: the connection may have dropped, and another come up, meanwhile.
        guard isStillOnline(since: attempt) else { return }
        if looksUp, await link.giveUpSilentControl(unless: { await self.answersAfterAll(since: attempt) }) { return }
        guard isStillOnline(since: attempt) else { return }
        missedKick = .system
        await client.disconnect()
    }

    private func isStillOnline(since attempt: Int) -> Bool {
        guard case .online = status else { return false }
        return !stopped && attemptsStarted == attempt
    }

    private func answersAfterAll(since attempt: Int) async -> Bool {
        if await client.answers(within: configuration.secondProbeLimit) { return true }
        guard isStillOnline(since: attempt) else { return true }
        // Before the master closes: the channel ends with it, and the loop goes on.
        (missedKick, foundSilenceBehindHealthyLink) = (.system, true)
        return false
    }

    private func changeTries(_ change: (inout Tries) -> Void) {
        var next = tries
        change(&next)
        publish(next)
    }

    private func publish(_ tries: Tries) {
        guard tries != self.tries else { return }
        self.tries = tries
        triesContinuation.yield(tries)
    }

    private func publish(_ status: Status) {
        guard status != self.status else { return }
        self.status = status
        logChange(to: status)
        statusContinuation.yield(status)
        for observer in observers.values { observer.yield(status) }
    }

    // MARK: - Log

    private static let log = DrakkarLog(.remote)

    /// The machine as the log names it: the start of its host id, which holds no user data, unlike its name and
    /// address; `new` before its first install.
    private var machine: String {
        Self.words(of: expectedHost)
    }

    /// A host as the log names it: the start of its id, `new host` before it has one.
    private static func words(of host: HostID?) -> String {
        host.map { "host \($0.rawValue.prefix(8))" } ?? "new host"
    }

    /// Writes a change of where the machine is: each one once, as `publish` drops a status that did not change.
    private func logChange(to status: Status) {
        switch status {
        case .stopped: Self.log.info("Server \(machine): stopped")
        case .connecting: Self.log.info("Server \(machine): connecting")
        case .online(let result): Self.log.notice("Server \(machine): online, build \(result.build)")
        case .reconnecting: Self.log.notice("Server \(machine): reconnecting")
        case .offline: Self.log.notice("Server \(machine): offline")
        case .updating: Self.log.notice("Server \(machine): installing this build's host")
        case .needsAttention(let problem): logProblem(problem)
        }
    }

    private func logProblem(_ problem: Problem) {
        let needs = "Server \(machine): needs the user"
        switch problem {
        case .ssh(let failure): Self.log.error("\(needs), ssh", error: failure)
        case .refused(let error): Self.log.error("\(needs), refused", error: error)
        case .wrongHost(let host): Self.log.error("\(needs), another host answered", detail: Self.words(of: host.id))
        case .install(let failure): Self.log.error("\(needs), install", error: failure)
        }
    }

    /// Writes why a connection that was online dropped.
    ///
    /// - Parameter reason: What ssh told, its last lines in the detail; `nil` when the host stopped answering.
    private func logDrop(_ reason: SSHFailure?) {
        guard let reason else {
            Self.log.notice("Server \(machine): the connection dropped, the host stopped answering")
            return
        }
        Self.log.notice("Server \(machine): the connection dropped", error: reason)
    }
}
