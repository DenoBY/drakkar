import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How long the engine waits, and how often it checks, for the turns of its machine's agents.
package struct AgentTurnTimings: Sendable {
    /// How long an agent may take to wake once its background work ended, or to settle after its registry's idle;
    /// `nil` for the agent's own (``AgentTimings/wakeGrace``).
    package var wakeGrace: Duration?
    /// How long an agent launched with its prompt may start before the prompt comes; `nil` for the agent's own.
    package var promptGrace: Duration?
    /// How often the background shells of an agent that waits for them are checked for servers.
    package var serverProbeInterval = Duration.seconds(3)
    /// How long after its first check a shell is still checked: a server binds its port within seconds.
    package var serverBindWindow = Duration.seconds(60)
    /// How long a shell listens with its processes quiet before it counts as a server.
    package var serverSettle = Duration.seconds(10)
    /// The share of a processor a shell's processes use at most while it listens and counts as quiet.
    package var serverBusyShare = 0.5
    /// The longest wait between checks of a deadline or of the end of a usage limit: the wall clock they go by can
    /// jump, such as after the machine slept.
    package var checkInterval = Duration.seconds(60)
    /// The current time the turns take their facts at, a hook is read as of when it comes, and the deadlines and the
    /// ends of usage limits go by.
    package var now: @Sendable () -> Date = { Date() }
    /// The current instant the checks of shells for servers go by.
    package var instant: @Sendable () -> ContinuousClock.Instant = { .now }
    /// Runs the lapse it is given once the wake grace it is given passed; a test lapses the waits itself.
    package var afterWakeGrace: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void = { grace, lapse in
        Task {
            try? await Task.sleep(for: grace)
            lapse()
        }
    }

    package init(wakeGrace: Duration? = nil, promptGrace: Duration? = nil) {
        self.wakeGrace = wakeGrace
        self.promptGrace = promptGrace
    }
}

/// The waits and checks under way for the agents' turns, by pane.
struct AgentTurnWaits {
    /// Panes whose shells are checked for servers.
    var probing: Set<String> = []
    /// Panes whose tasks' deadlines are watched.
    var deadlines: Set<String> = []
    /// The watch of the end of each pane's usage limit; a newer limit's watch takes over.
    var limits: [String: UUID] = [:]
    /// Follows the agents' session registry, once a turn is known.
    var registry: Task<Void, Never>?
    /// The registry's last listing, for a pane that stops starting after it: a listing read while it started told it
    /// nothing, and the registry may not change again.
    var live: [AgentPresence]?
}

// The turns of the machine's agents: the engine applies their events and the facts its own waits and checks find, and
// tells those facts on the `agents` topic, so a client's turn of each agent takes the same facts in the same order.
extension HostEngine {
    /// The turn of the agent in the pane `agentID` as the engine follows it, `nil` for a pane it knows no turn of.
    package func turn(ofAgent agentID: String) -> AgentTurn? {
        turns[agentID]?.turn
    }

    /// Whether the engine checks the background shells of the agent in the pane `agentID` for servers.
    package func checksShells(ofAgent agentID: String) -> Bool {
        turnWaits.probing.contains(agentID)
    }

    /// Applies an agent's event to its pane's turn and starts the waits it calls for.
    ///
    /// - Returns: The status the agent showed before the event, `nil` when the event changed no turn.
    @discardableResult
    func followTurn(of event: AgentEvent) -> AgentStatus? {
        guard let agentID = event.paneID else { return nil }
        if event.subagentID == nil, let entry = turns[agentID], entry.turn.owns(event) {
            followAnswer(event, of: agentID, hold: entry.turn.hold)
        }
        // Its turn goes on or another starts: the next end of turn waits for reports again.
        if event.subagentID == nil, event.isPrompt { endReportWait(of: agentID) }
        let wasBusy = turns[agentID]?.turn.displayStatus.isBusy == true
        // What the hook tells, such as when the usage limit it ran into starts over, is as of when it came: read later,
        // under load, a limit that started over meanwhile would have no time left to end on.
        guard var change = turns.read(event, now: event.receivedAt ?? turnTimings.now()) else { return nil }
        // Done just now: in error or at the usage limit instead when its workspaces brought one in this turn.
        var outcome = TurnOutcome.goesOn
        if wasBusy, let ended = turns.endTurn(of: agentID, now: turnTimings.now()) {
            change.after = ended.turn
            outcome = ended.outcome
        }
        startWaits(of: agentID, change, startsSession: event.startsSession)
        if Self.changesCount(from: change.before, to: change.after) { scheduleCount() }
        if Self.goesIdle(from: change.before, to: change.after) {
            removals.scheduleMergedChildren(after: agentID, on: self)
        }
        let step = change.after.deferredDeleteStep(after: event, outcome: outcome)
        removals.follow(step, ofDeferredDeleteOf: agentID, on: self)
        return change.before.displayStatus
    }

    /// True when a change of a turn from `before` to `after` changes what a count of the workspaces that hold their
    /// agents reads of it: most of an agent's hooks, such as each tool it runs, change nothing of it, and the count
    /// that follows a hook grows with the workspaces of the machine.
    static func changesCount(from before: AgentTurn, to after: AgentTurn) -> Bool {
        before.ownStatus != after.ownStatus || before.idleSettle != after.idleSettle || before.hold != after.hold
            || before.isStarting != after.isStarting || before.exit != after.exit
            || before.lastTurnEnd != after.lastTurnEnd || before.sessionID != after.sessionID
            || before.isRetired != after.isRetired
    }

    /// True when a change of a turn from `before` to `after` leaves the agent neither working nor waiting: it may have
    /// merged a child, or be the agent of one merged before (``EngineRemovals/scheduleMergedChildren(after:on:)``).
    static func goesIdle(from before: AgentTurn, to after: AgentTurn) -> Bool {
        before.displayStatus.isBusy && !after.displayStatus.isBusy
    }

    /// True when `fact` ends the turn of an agent that waited for its background work: no wake came, its tasks' deadline
    /// passed, or, for one that was waiting, its shells were found to serve.
    private static func endsTurn(_ fact: AgentTurnFact, wasWaiting: Bool) -> Bool {
        switch fact {
        case .wakeLapsed, .tasksExpired: true
        case .serversFound: wasWaiting
        default: false
        }
    }

    /// Drops the Delete that waited for the end of the turn of the pane `agentID` once `fact` tells its process ended
    /// or started again.
    private func followProcess(of agentID: String, after fact: AgentTurnFact) {
        switch fact {
        case .exited, .launched: removals.dropDeferredDelete(of: agentID, tells: true, on: self)
        case .retired: removals.dropDeferredDelete(of: agentID, tells: false, on: self)
        default: break
        }
    }

    /// True when a change `fact` makes of a turn may tell the user, as the window's status change of it did.
    static func tells(_ fact: AgentTurnFact) -> Bool {
        switch fact {
        case .children, .idleSettled: false
        default: true
        }
    }

    /// Takes a fact a client told about a pane's turn.
    func takeTold(_ told: ToldTurnFact) {
        take(told.told.fact, of: told.told.agentID, kind: told.agent, origin: told.origin)
    }

    /// Applies `fact` to the turn of the pane `agentID`, tells the subscribers of `agents` when it changed the turn,
    /// with the connection that told it, `nil` for one the engine found, and starts the waits the change calls for.
    ///
    /// - Parameters:
    ///   - fact: The fact.
    ///   - agentID: The pane.
    ///   - kind: The agent of a launch, whose own timings its waits take.
    ///   - origin: The connection of the client that told it, `nil` for one the engine found.
    ///   - tellsUnchanged: Tells the fact though it changed nothing, as the registry's first word of the agent's
    ///     process, which a client keeps for its own.
    /// - Returns: True when the fact changed the turn.
    @discardableResult
    func take(
        _ fact: AgentTurnFact,
        of agentID: String,
        kind: AgentKind? = nil,
        origin: String?,
        tellsUnchanged: Bool = false
    ) -> Bool {
        followWork(of: agentID, after: fact)
        let wasWaiting = turns[agentID]?.turn.status.isWaiting == true
        let now = turnTimings.now()
        let taken = turns.take(fact, of: agentID, kind: kind, now: now)
        guard taken != nil || tellsUnchanged else { return false }
        let notice = AgentNotice.turn(agentID: agentID, fact, origin: origin)
        publish(.agentNotice(notice, source: RPCMethod.agentTurn.name), key: agentID)
        guard var change = taken else { return false }
        // A wait for the agent's background work that ends its turn ends it as its Stop would, as the window's does.
        var step = DeferredDeleteStep.after(change.hold)
        if Self.endsTurn(fact, wasWaiting: wasWaiting), let ended = turns.endTurn(of: agentID, now: now) {
            change.after = ended.turn
            step = ended.turn.deferredDeleteStep(afterWait: fact, outcome: ended.outcome)
        }
        followWork(of: agentID, from: change.before.status, to: change.after.status)
        startWaits(of: agentID, (change.before, change.after), startsSession: false)
        // A launch makes its pane an agent pane, which the count reads too.
        let launch = if case .launched = fact { true } else { false }
        if launch || Self.changesCount(from: change.before, to: change.after) { scheduleCount() }
        if Self.goesIdle(from: change.before, to: change.after) {
            removals.scheduleMergedChildren(after: agentID, on: self)
        }
        removals.follow(step, ofDeferredDeleteOf: agentID, on: self)
        followProcess(of: agentID, after: fact)
        // What the engine found, such as a wake that never came, ends a turn as an event would; what a client told it
        // saw itself, as its launch. The release by the workspaces the agent created is no news: each of them told of
        // its own end; nor is an idle that settled without an end of turn.
        if origin == nil, Self.tells(fact) { notifyTurn(of: agentID, from: change.before.displayStatus, event: nil) }
        return true
    }

    /// Starts what a change of the turn of the pane `agentID` calls for: the wait for its wake, for the prompt it was
    /// launched with, for the end of its usage limit, the deadlines of its tasks and the checks of its shells.
    private func startWaits(
        of agentID: String,
        _ change: (before: AgentTurn, after: AgentTurn),
        startsSession: Bool
    ) {
        followRegistry()
        guard let entry = turns[agentID] else { return }
        let (before, after) = change
        // Its launch may have come after its first hook, and the registry was read while it started.
        if before.isStarting, !after.isStarting, let live = turnWaits.live { adoptRegistry(live, of: agentID) }
        if after.status == .waiting(agents: 0), before.status != after.status {
            awaitWake(of: agentID, since: after.hookStatusDate, kind: entry.kind)
        }
        if startsSession, after.startsWithPrompt { awaitPrompt(of: agentID, launch: entry.launches, kind: entry.kind) }
        if after.status.limitResetsAt != nil, before.status != after.status { watchLimit(of: agentID) }
        watchDeadlines(of: agentID)
        probeShells(of: agentID)
    }

    func wakeGrace(of kind: AgentKind) -> Duration {
        turnTimings.wakeGrace ?? adapters.agents.timings(of: kind).wakeGrace
    }

    // MARK: - Waits

    /// Ends the turn of an agent whose last background work ended unless it wakes within its grace: no event of it
    /// since `since`.
    private func awaitWake(of agentID: String, since: Date?, kind: AgentKind) {
        turnTimings.afterWakeGrace(wakeGrace(of: kind)) { [weak self] in
            self?.queueTake(.wakeLapsed(since: since), of: agentID)
        }
    }

    /// Ends the start of an agent launched with its prompt when the prompt does not come within its grace of the
    /// session's start, unless its program started again meanwhile (`launch`).
    private func awaitPrompt(of agentID: String, launch: Int, kind: AgentKind) {
        let grace = turnTimings.promptGrace ?? adapters.agents.timings(of: kind).promptGrace
        background.follow { [weak self] in
            guard (try? await Task.sleep(for: grace)) != nil else { return }
            self?.queuePromptLapse(of: agentID, launch: launch)
        }
    }

    func lapsePrompt(of agentID: String, launch: Int) {
        guard turns[agentID]?.launches == launch else { return }
        take(.promptLapsed, of: agentID, origin: nil)
    }

    /// Makes the agent at the usage limit idle once the limit starts over; nothing tells when but its time, and a
    /// limit without one lasts until the agent's next event.
    private func watchLimit(of agentID: String) {
        let watch = UUID()
        turnWaits.limits[agentID] = watch
        background.follow { [weak self] in
            while let wait = await self?.endLimit(of: agentID, watch: watch) {
                guard (try? await Task.sleep(for: wait)) != nil else { break }
            }
            await self?.dropLimitWatch(of: agentID, watch: watch)
        }
    }

    /// Ends the limit of the pane `agentID` once its time is past, while `watch` is its watch.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func endLimit(of agentID: String, watch: UUID) -> Duration? {
        guard turnWaits.limits[agentID] == watch, let resetsAt = turns[agentID]?.turn.status.limitResetsAt else {
            return nil
        }
        let left = resetsAt.timeIntervalSince(turnTimings.now())
        if left > 0 { return min(.seconds(left), turnTimings.checkInterval) }
        take(.limitEnded, of: agentID, origin: nil)
        return nil
    }

    private func dropLimitWatch(of agentID: String, watch: UUID) {
        if turnWaits.limits[agentID] == watch { turnWaits.limits[agentID] = nil }
    }

    /// Ends the background tasks of an agent whose turn is over as their deadlines pass: no event tells that a task
    /// with a time limit is over.
    private func watchDeadlines(of agentID: String) {
        guard nextDeadline(of: agentID) != nil, turnWaits.deadlines.insert(agentID).inserted else { return }
        background.follow { [weak self] in
            while let wait = await self?.expireTasks(of: agentID) {
                guard (try? await Task.sleep(for: wait)) != nil else { break }
            }
            await self?.dropDeadlineWatch(of: agentID)
        }
    }

    /// Ends the tasks of the pane `agentID` whose deadline passed.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func expireTasks(of agentID: String) -> Duration? {
        guard let next = nextDeadline(of: agentID) else { return nil }
        let now = turnTimings.now()
        let left = next.timeIntervalSince(now)
        if left > 0 { return min(.seconds(left), turnTimings.checkInterval) }
        take(.tasksExpired(at: now), of: agentID, origin: nil)
        // The tasks left may have deadlines of their own: this watch goes on for them.
        return nextDeadline(of: agentID) == nil ? nil : .zero
    }

    private func dropDeadlineWatch(of agentID: String) {
        turnWaits.deadlines.remove(agentID)
    }

    /// The earliest deadline of the tasks the agent in the pane `agentID` waits for; `nil` unless its turn is over and
    /// it waits.
    private func nextDeadline(of agentID: String) -> Date? {
        guard let turn = turns[agentID]?.turn, turn.exit == nil, turn.status.isWaiting else { return nil }
        return turn.background.nextDeadline
    }

    // MARK: - Servers

    /// Checks the background shells of an agent that waits for them for servers, every
    /// ``AgentTurnTimings/serverProbeInterval`` until none is left to check or the agent works again.
    private func probeShells(of agentID: String) {
        guard serverProbe != nil, !shellsToProbe(of: agentID).isEmpty, turnWaits.probing.insert(agentID).inserted
        else { return }
        let interval = turnTimings.serverProbeInterval
        background.follow { [weak self] in
            while await self?.probeShellsOnce(of: agentID) == true {
                guard (try? await Task.sleep(for: interval)) != nil else { break }
            }
        }
    }

    /// Checks the shells of the pane `agentID` once; the last check lets the pane's checks go in the same turn of the
    /// actor, so a wait that starts right after it starts checking again rather than finding them still under way.
    ///
    /// - Returns: True while there is more to check.
    private func probeShellsOnce(of agentID: String) async -> Bool {
        let more = await probeShellsAndTell(of: agentID)
        if !more { turnWaits.probing.remove(agentID) }
        return more
    }

    /// Checks the shells of the pane `agentID` once and tells the servers it found.
    ///
    /// - Returns: True while there is more to check.
    private func probeShellsAndTell(of agentID: String) async -> Bool {
        guard let serverProbe else { return false }
        let shells = shellsToProbe(of: agentID)
        guard !shells.isEmpty else { return false }
        // The registry has not listed the agent's process yet.
        guard let entry = turns[agentID], let pid = entry.processID else { return true }
        let probedAt = turnTimings.instant()
        turns.update(agentID) { $0.turn.background.noteProbed(shells.keys, at: probedAt) }
        let activity = await serverProbe.activity(of: shells, under: pid)
        // Re-check after the probe: the agent may work again or start anew, its pane may have closed.
        guard turns[agentID]?.launches == entry.launches else { return false }
        let probed = shells.keys.filter { shellsToProbe(of: agentID)[$0] != nil }
        guard !probed.isEmpty else { return false }
        let timings = turnTimings
        let servers =
            turns.update(agentID) { entry in
                entry.turn.background.noteActivity(
                    activity,
                    among: probed,
                    at: timings.instant(),
                    settle: timings.serverSettle,
                    busyShare: timings.serverBusyShare
                )
            } ?? []
        if !servers.isEmpty { take(.serversFound(servers), of: agentID, origin: nil) }
        return !shellsToProbe(of: agentID).isEmpty
    }

    /// The background shells to check for servers, by id, of the pane `agentID`: none unless its turn is over and it
    /// waits.
    private func shellsToProbe(of agentID: String) -> [String: String] {
        guard let turn = turns[agentID]?.turn, turn.exit == nil, turn.status.isWaiting else { return [:] }
        return turn.background.shellsToProbe(at: turnTimings.instant(), within: turnTimings.serverBindWindow)
    }

    // MARK: - Registry

    /// Follows the agents' session registry from the first turn the engine knows.
    private func followRegistry() {
        guard turnWaits.registry == nil else { return }
        let updates = liveSessionUpdates()
        turnWaits.registry = Task { [weak self] in
            for await live in updates {
                await self?.adoptRegistry(live)
            }
        }
    }

    /// Takes what the registry tells of each pane's session, or of the pane `only` alone.
    ///
    /// A session two processes run tells nothing.
    private func adoptRegistry(_ live: [AgentPresence], of only: String? = nil) {
        if only == nil { turnWaits.live = live }
        let bySession = Dictionary(grouping: live, by: \.sessionID)
        for (agentID, entry) in turns.entries where only == nil || agentID == only {
            guard let session = entry.turn.sessionID, let found = bySession[session], found.count == 1 else { continue }
            let presence = found[0]
            // A starting pane may share its session with an agent outside Drakkar for a moment.
            let newProcess = !entry.turn.isStarting && entry.turn.exit == nil && entry.processID != presence.pid
            if newProcess { turns.update(agentID) { $0.processID = presence.pid } }
            let settle = UUID()
            take(.registry(presence, settle: settle), of: agentID, origin: nil, tellsUnchanged: newProcess)
            if turns[agentID]?.turn.idleSettle == settle { awaitSettle(of: agentID, settle: settle, kind: entry.kind) }
        }
    }

    /// Lets the registry's idle stand once no event came within the agent's grace: the registry may tell of the end
    /// of a turn before the agent does.
    private func awaitSettle(of agentID: String, settle: UUID, kind: AgentKind) {
        let grace = wakeGrace(of: kind)
        background.follow { [weak self] in
            guard (try? await Task.sleep(for: grace)) != nil else { return }
            self?.queueTake(.idleSettled(settle), of: agentID)
        }
    }
}
