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
    package var startGrace: Duration?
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
    /// Read at each check: a scenario shortens it while the app runs.
    package var idleLimit: @Sendable () -> Duration = { .seconds(600) }
    /// The current time the turns take their facts at, a hook is read as of when it comes, and the deadlines and the
    /// ends of usage limits go by.
    package var now: @Sendable () -> Date = { Date() }
    /// The current instant the checks of shells for servers go by.
    package var instant: @Sendable () -> ContinuousClock.Instant = { .now }
    /// Runs the lapse it is given once the wake grace it is given passed; a test lapses the waits itself.
    package var afterWakeGrace: @Sendable (Duration, @escaping @Sendable () -> Void) -> Void = { grace, lapse in
        // swiftlint:disable:next unowned_task - a wait's own timer, whose lapse hops into the actor
        Task {
            try? await Task.sleep(for: grace)
            lapse()
        }
    }

    package init(wakeGrace: Duration? = nil, promptGrace: Duration? = nil, startGrace: Duration? = nil) {
        self.wakeGrace = wakeGrace
        self.promptGrace = promptGrace
        self.startGrace = startGrace
    }
}

typealias AgentLiveSources = [(kind: AgentKind, open: @Sendable () -> AsyncStream<AgentLiveNews>?)]

/// The waits and checks under way for the agents' turns, by pane.
struct AgentTurnWaits {
    /// Panes whose shells are checked for servers.
    var probing: Set<String> = []
    /// Panes whose tasks' deadlines are watched.
    var deadlines: Set<String> = []
    /// The watch of the end of each pane's usage limit; a newer limit's watch takes over.
    var limits: [String: UUID] = [:]
    var followsLiveSources = false
    var paneSources: [String: Task<Void, Never>] = [:]
    /// The last listing of each agent's processes, for a pane that stops starting after it: a listing read while it
    /// started told it nothing, and the agent's registry may not change again.
    var live: [AgentKind: [AgentPresence]] = [:]
}

/// The turns of a machine's agents.
///
/// The engine applies their events and the facts its own waits and checks find, and tells those facts on the `agents`
/// topic, so a client's turn of each agent takes the same facts in the same order.
final class EngineTurns {
    /// The turn of each agent pane of the machine.
    var kept = AgentTurns()
    /// The waits and checks under way for the agents' turns.
    private(set) var waits = AgentTurnWaits()
    let worked = WorkedWorktrees()
    /// The agents of the machine as their hooks tell, for the `agents` topic.
    var agents: HostAgents
    /// How long the engine waits, and how often it checks, for the agents' turns.
    let timings: AgentTurnTimings
    let adapters: HostAgentAdapters
    /// The workspace of each agent pane, as the clients placed it.
    let places: AgentPlaces
    /// Tells which background shells of an agent serve, `nil` on a machine that cannot.
    private let serverProbe: (any ServerProbe)?
    private let sessions: any SessionStore
    private let liveSources: AgentLiveSources
    let beats: AgentBeats
    /// The panes of the agents of Scratch this host launched, each with the folder it started in: no project, every
    /// connection this host keeps.
    private(set) var scratchFolders: [String: String] = [:]

    func startedInScratch(_ agentID: String, folder: String) {
        scratchFolders[agentID] = folder
    }

    init(
        adapters: HostAgentAdapters,
        places: AgentPlaces,
        timings: AgentTurnTimings,
        serverProbe: (any ServerProbe)?,
        sessions: any SessionStore,
        liveSources: AgentLiveSources,
        beats: AgentBeats
    ) {
        agents = HostAgents(adapters: adapters)
        self.adapters = adapters
        self.places = places
        self.timings = timings
        self.serverProbe = serverProbe
        self.sessions = sessions
        self.liveSources = liveSources
        self.beats = beats
    }

    subscript(agentID: String) -> AgentTurns.Entry? { kept[agentID] }

    func readTitle(of key: String, on engine: isolated some TurnsEngine) {
        guard let session = agents.untitledSession(of: key) else { return }
        let folder = URL(filePath: places.workspace(of: key)?.folder ?? "/", directoryHint: .isDirectory)
        engine.background.run { [weak engine, sessions] in
            guard let title = await sessions.title(of: session, in: folder) else { return }
            await engine?.isolated {
                // Re-check after await: it may have been renamed meanwhile, or gone on in another session.
                guard $0.turns.agents.untitledSession(of: key) == session else { return }
                $0.turns.take(title, of: session, by: key, on: $0)
            }
        }
    }

    func renamed(
        _ session: AgentSession,
        to name: String,
        inOpenTab open: String?,
        on engine: isolated some TurnsEngine
    ) {
        let title = SessionTitle(text: name, source: .custom)
        let running = agents.records.values.filter { $0.agent == session.agent && $0.sessionID == session.id }
        for record in running { take(title, of: session, by: record.key, on: engine) }
        guard let open, !running.contains(where: { $0.agentID == open }) else { return }
        let notice = AgentNotice.titled(agentID: open, session: session.id, title)
        engine.publish(.agentNotice(notice, source: "session.title"), key: open)
    }

    func take(
        _ title: SessionTitle,
        of session: AgentSession,
        by key: String,
        on engine: isolated some TurnsEngine
    ) {
        guard agents.take(title, of: session, by: key), let agentID = agents.records[key]?.agentID else { return }
        let notice = AgentNotice.titled(agentID: agentID, session: session.id, title)
        engine.publish(.agentNotice(notice, source: "session.title"), key: agentID)
    }

    var entries: [String: AgentTurns.Entry] { kept.entries }

    func kind(of agentID: String) -> AgentKind { kept.kind(of: agentID) }

    func update<Result>(_ agentID: String, _ change: (inout AgentTurns.Entry) -> Result) -> Result? {
        kept.update(agentID, change)
    }

    /// The open agent panes of the machine with their turns: those a client launched an agent in, not retired.
    var open: [String: AgentTurn] {
        kept.entries.compactMapValues { $0.isAgentPane && !$0.turn.isRetired ? $0.turn : nil }
    }

    /// Whether the engine checks the background shells of the agent in the pane `agentID` for servers.
    func checksShells(ofAgent agentID: String) -> Bool {
        waits.probing.contains(agentID)
    }

    func knows(pane agentID: String) -> Bool { kept[agentID] != nil || agents.records[agentID]?.agentID != nil }

    func forget(_ agentID: String) {
        kept.forget(agentID)
        agents.forget(pane: agentID)
        scratchFolders.removeValue(forKey: agentID)
        waits.paneSources.removeValue(forKey: agentID)?.cancel()
    }

    /// Applies an agent's event to its pane's turn and starts the waits it calls for.
    ///
    /// - Returns: The status the agent showed before the event, `nil` when the event changed no turn.
    @discardableResult
    func followTurn(of event: AgentEvent, on engine: isolated some TurnsEngine) -> AgentStatus? {
        guard let agentID = event.paneID else { return nil }
        if event.subagentID == nil, let entry = kept[agentID], entry.turn.owns(event) {
            engine.followAnswer(event, of: agentID, hold: entry.turn.hold)
            if event.isUserPrompt, entry.turn.startsWithPrompt, engine.worksInAgentsWorkspace(agentID) {
                _ = kept.update(agentID) { $0.turn.isLaunchedByAgent = true }
            }
        }
        if event.subagentID == nil, kept[agentID]?.turn.owns(event) ?? true {
            engine.followIdleEnd(event, of: agentID)
            engine.followAsks(event, of: agentID)
            engine.followTerminal(event, of: agentID)
        }
        // Its turn goes on or another starts: the next end of turn waits for reports again.
        if event.subagentID == nil, event.isPrompt { engine.endReportWait(of: agentID) }
        let wasBusy = kept[agentID]?.turn.displayStatus.isBusy == true
        // What the hook tells, such as when the usage limit it ran into starts over, is as of when it came: read later,
        // under load, a limit that started over meanwhile would have no time left to end on.
        guard var change = kept.read(event, now: event.receivedAt ?? timings.now()) else { return nil }
        // Done just now: in error or at the usage limit instead when its workspaces brought one in this turn.
        var outcome = TurnOutcome.goesOn
        if wasBusy, let ended = kept.endTurn(of: agentID, now: timings.now()) {
            change.after = ended.turn
            outcome = ended.outcome
        }
        startWaits(of: agentID, change, startsSession: event.startsSession, on: engine)
        engine.workFoldersMoved(of: agentID, from: change.before.workFolders, to: change.after.workFolders)
        if Self.changesCount(from: change.before, to: change.after) { engine.scheduleWorkCount() }
        if Self.goesIdle(from: change.before, to: change.after) {
            engine.scheduleMergedChildren(after: agentID)
        }
        let step = change.after.deferredDeleteStep(after: event, outcome: outcome)
        engine.follow(step, ofDeferredDeleteOf: agentID)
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
    private func followProcess(of agentID: String, after fact: AgentTurnFact, on engine: isolated some TurnsEngine) {
        switch fact {
        case .exited, .launched: engine.dropDeferredDelete(of: agentID, tells: true)
        case .retired: engine.dropDeferredDelete(of: agentID, tells: false)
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
    func takeTold(_ told: ToldTurnFact, on engine: isolated some TurnsEngine) {
        take(told.told.fact, of: told.told.agentID, kind: told.agent, origin: told.origin, on: engine)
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
    ///   - engine: The engine.
    /// - Returns: True when the fact changed the turn.
    @discardableResult
    func take(
        _ fact: AgentTurnFact,
        of agentID: String,
        kind: AgentKind? = nil,
        origin: String?,
        tellsUnchanged: Bool = false,
        on engine: isolated some TurnsEngine
    ) -> Bool {
        engine.followWork(of: agentID, after: fact)
        let wasWaiting = kept[agentID]?.turn.status.isWaiting == true
        let now = timings.now()
        let taken = kept.take(fact, of: agentID, kind: kind, now: now)
        guard taken != nil || tellsUnchanged else { return false }
        let notice = AgentNotice.turn(agentID: agentID, fact, origin: origin)
        engine.publish(.agentNotice(notice, source: RPCMethod.agentTurn.name), key: agentID)
        guard var change = taken else { return false }
        // A wait for the agent's background work that ends its turn ends it as its Stop would, as the window's does.
        var step = DeferredDeleteStep.after(change.hold)
        if Self.endsTurn(fact, wasWaiting: wasWaiting), let ended = kept.endTurn(of: agentID, now: now) {
            change.after = ended.turn
            step = ended.turn.deferredDeleteStep(afterWait: fact, outcome: ended.outcome)
        }
        engine.followWork(of: agentID, from: change.before.status, to: change.after.status)
        engine.followQuestion(ofTurnOf: agentID)
        startWaits(of: agentID, (change.before, change.after), startsSession: false, on: engine)
        engine.workFoldersMoved(of: agentID, from: change.before.workFolders, to: change.after.workFolders)
        // A launch makes its pane an agent pane, which the count reads too.
        let launch = if case .launched = fact { true } else { false }
        if launch { awaitStart(of: agentID, on: engine) }
        if launch || Self.changesCount(from: change.before, to: change.after) {
            engine.scheduleWorkCount()
        }
        if Self.goesIdle(from: change.before, to: change.after) {
            engine.scheduleMergedChildren(after: agentID)
        }
        engine.follow(step, ofDeferredDeleteOf: agentID)
        followProcess(of: agentID, after: fact, on: engine)
        // What the engine found, such as a wake that never came, ends a turn as an event would; what a client told it
        // saw itself, as its launch. The release by the workspaces the agent created is no news: each of them told of
        // its own end; nor is an idle that settled without an end of turn.
        if origin == nil, Self.tells(fact) {
            engine.notifyTurn(of: agentID, from: change.before.displayStatus, event: nil)
        }
        return true
    }

    /// Starts what a change of the turn of the pane `agentID` calls for: the wait for its wake, for the prompt it was
    /// launched with, for the end of its usage limit, the deadlines of its tasks and the checks of its shells.
    private func startWaits(
        of agentID: String,
        _ change: (before: AgentTurn, after: AgentTurn),
        startsSession: Bool,
        on engine: isolated some TurnsEngine
    ) {
        followLiveSources(on: engine)
        guard let entry = kept[agentID] else { return }
        let (before, after) = change
        // Its launch may have come after its first hook, and the registry was read while it started.
        if before.isStarting, !after.isStarting, let live = waits.live[entry.kind] {
            adopt(live, by: entry.kind, of: agentID, on: engine)
        }
        if after.status == .waiting(agents: 0), before.status != after.status {
            awaitWake(of: agentID, since: after.hookStatusDate, kind: entry.kind, on: engine)
        }
        if startsSession, after.startsWithPrompt {
            awaitPrompt(of: agentID, launch: entry.launches, kind: entry.kind, on: engine)
        }
        if after.status.limitResetsAt != nil, before.status != after.status { watchLimit(of: agentID, on: engine) }
        watchDeadlines(of: agentID, on: engine)
        probeShells(of: agentID, on: engine)
        engine.followIdleEnd(ofTurnOf: agentID)
        engine.followAsks(ofTurnOf: agentID)
    }

    func wakeGrace(of kind: AgentKind) -> Duration {
        timings.wakeGrace ?? adapters.agents.timings(of: kind).wakeGrace
    }

    // MARK: - Waits

    /// Ends the turn of an agent whose last background work ended unless it wakes within its grace: no event of it
    /// since `since`.
    private func awaitWake(of agentID: String, since: Date?, kind: AgentKind, on engine: isolated some TurnsEngine) {
        timings.afterWakeGrace(wakeGrace(of: kind)) { [weak engine] in
            engine?.queueTake(.wakeLapsed(since: since), of: agentID)
        }
    }

    /// Ends the start of an agent launched with its prompt when the prompt does not come within its grace of the
    /// session's start, unless its program started again meanwhile (`launch`).
    private func awaitPrompt(of agentID: String, launch: Int, kind: AgentKind, on engine: isolated some TurnsEngine) {
        let grace = timings.promptGrace ?? adapters.agents.timings(of: kind).promptGrace
        engine.background.follow { [weak engine] in
            guard (try? await Task.sleep(for: grace)) != nil else { return }
            engine?.queueLapse(.prompt, of: agentID, launch: launch)
        }
    }

    private func awaitStart(of agentID: String, on engine: isolated some TurnsEngine) {
        guard let entry = kept[agentID], let own = adapters.agents.timings(of: entry.kind).startGrace else { return }
        let grace = timings.startGrace ?? own
        engine.background.follow { [weak engine] in
            guard (try? await Task.sleep(for: grace)) != nil else { return }
            engine?.queueLapse(.firstEvent, of: agentID, launch: entry.launches)
        }
    }

    enum StartWait: Sendable {
        case prompt, firstEvent
    }

    func lapse(_ wait: StartWait, of agentID: String, launch: Int, on engine: isolated some TurnsEngine) {
        guard let entry = kept[agentID], entry.launches == launch else { return }
        switch wait {
        case .prompt: take(.promptLapsed, of: agentID, origin: nil, on: engine)
        case .firstEvent where entry.hasToldSinceLaunch: break
        case .firstEvent: take(.startAsks(Self.startQuestion), of: agentID, origin: nil, on: engine)
        }
    }

    func terminalEnded(ofAgent agentID: String?, on engine: isolated some TurnsEngine) {
        guard let agentID, kept[agentID]?.turn.isStarting == true else { return }
        // No hook tells the end of an agent whose session never started, and no window may be there to tell its code.
        take(.exited(code: 1), of: agentID, origin: nil, on: engine)
    }

    static let startQuestion = "A question in its terminal"

    /// Makes the agent at the usage limit idle once the limit starts over; nothing tells when but its time, and a
    /// limit without one lasts until the agent's next event.
    private func watchLimit(of agentID: String, on engine: isolated some TurnsEngine) {
        let watch = UUID()
        waits.limits[agentID] = watch
        engine.background.follow { [weak engine] in
            while let wait = await engine?.isolated({ $0.turns.endLimit(of: agentID, watch: watch, on: $0) }) {
                guard (try? await Task.sleep(for: wait)) != nil else { break }
            }
            await engine?.isolated { $0.turns.dropLimitWatch(of: agentID, watch: watch) }
        }
    }

    /// Ends the limit of the pane `agentID` once its time is past, while `watch` is its watch.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func endLimit(of agentID: String, watch: UUID, on engine: isolated some TurnsEngine) -> Duration? {
        guard waits.limits[agentID] == watch, let resetsAt = kept[agentID]?.turn.status.limitResetsAt else {
            return nil
        }
        let left = resetsAt.timeIntervalSince(timings.now())
        if left > 0 { return min(.seconds(left), timings.checkInterval) }
        take(.limitEnded, of: agentID, origin: nil, on: engine)
        return nil
    }

    private func dropLimitWatch(of agentID: String, watch: UUID) {
        if waits.limits[agentID] == watch { waits.limits[agentID] = nil }
    }

    /// Ends the background tasks of an agent whose turn is over as their deadlines pass: no event tells that a task
    /// with a time limit is over.
    private func watchDeadlines(of agentID: String, on engine: isolated some TurnsEngine) {
        guard nextDeadline(of: agentID) != nil, waits.deadlines.insert(agentID).inserted else { return }
        engine.background.follow { [weak engine] in
            while let wait = await engine?.isolated({ $0.turns.expireTasks(of: agentID, on: $0) }) {
                guard (try? await Task.sleep(for: wait)) != nil else { break }
            }
            await engine?.isolated { $0.turns.dropDeadlineWatch(of: agentID) }
        }
    }

    /// Ends the tasks of the pane `agentID` whose deadline passed.
    ///
    /// - Returns: How long to wait before the next check; `nil` when there is nothing more to check.
    private func expireTasks(of agentID: String, on engine: isolated some TurnsEngine) -> Duration? {
        guard let next = nextDeadline(of: agentID) else { return nil }
        let now = timings.now()
        let left = next.timeIntervalSince(now)
        if left > 0 { return min(.seconds(left), timings.checkInterval) }
        take(.tasksExpired(at: now), of: agentID, origin: nil, on: engine)
        // The tasks left may have deadlines of their own: this watch goes on for them.
        return nextDeadline(of: agentID) == nil ? nil : .zero
    }

    private func dropDeadlineWatch(of agentID: String) {
        waits.deadlines.remove(agentID)
    }

    /// The earliest deadline of the tasks the agent in the pane `agentID` waits for; `nil` unless its turn is over and
    /// it waits.
    private func nextDeadline(of agentID: String) -> Date? {
        guard let turn = kept[agentID]?.turn, turn.exit == nil, turn.status.isWaiting else { return nil }
        return turn.background.nextDeadline
    }

    // MARK: - Servers

    /// Checks the background shells of an agent that waits for them for servers, every
    /// ``AgentTurnTimings/serverProbeInterval`` until none is left to check or the agent works again.
    private func probeShells(of agentID: String, on engine: isolated some TurnsEngine) {
        guard serverProbe != nil, !shellsToProbe(of: agentID).isEmpty, waits.probing.insert(agentID).inserted
        else { return }
        let interval = timings.serverProbeInterval
        engine.background.follow { [weak engine] in
            while await engine?.isolated({ await $0.turns.probeShellsOnce(of: agentID, on: $0) }) == true {
                guard (try? await Task.sleep(for: interval)) != nil else { break }
            }
        }
    }

    /// Checks the shells of the pane `agentID` once; the last check lets the pane's checks go in the same turn of the
    /// actor, so a wait that starts right after it starts checking again rather than finding them still under way.
    ///
    /// - Returns: True while there is more to check.
    private func probeShellsOnce(of agentID: String, on engine: isolated some TurnsEngine) async -> Bool {
        let more = await probeShellsAndTell(of: agentID, on: engine)
        if !more { waits.probing.remove(agentID) }
        return more
    }

    /// Checks the shells of the pane `agentID` once and tells the servers it found.
    ///
    /// - Returns: True while there is more to check.
    private func probeShellsAndTell(of agentID: String, on engine: isolated some TurnsEngine) async -> Bool {
        guard let serverProbe else { return false }
        let shells = shellsToProbe(of: agentID)
        guard !shells.isEmpty else { return false }
        // The registry has not listed the agent's process yet.
        guard let entry = kept[agentID], let pid = entry.processID else { return true }
        let probedAt = timings.instant()
        kept.update(agentID) { $0.turn.background.noteProbed(shells.keys, at: probedAt) }
        let activity = await serverProbe.activity(of: shells, under: pid)
        // Re-check after the probe: the agent may work again or start anew, its pane may have closed.
        guard kept[agentID]?.launches == entry.launches else { return false }
        let probed = shells.keys.filter { shellsToProbe(of: agentID)[$0] != nil }
        guard !probed.isEmpty else { return false }
        let timings = timings
        let servers =
            kept.update(agentID) { entry in
                entry.turn.background.noteActivity(
                    activity,
                    among: probed,
                    at: timings.instant(),
                    settle: timings.serverSettle,
                    busyShare: timings.serverBusyShare
                )
            } ?? []
        if !servers.isEmpty { take(.serversFound(servers), of: agentID, origin: nil, on: engine) }
        return !shellsToProbe(of: agentID).isEmpty
    }

    /// The background shells to check for servers, by id, of the pane `agentID`: none unless its turn is over and it
    /// waits.
    private func shellsToProbe(of agentID: String) -> [String: String] {
        guard let turn = kept[agentID]?.turn, turn.exit == nil, turn.status.isWaiting else { return [:] }
        return turn.background.shellsToProbe(at: timings.instant(), within: timings.serverBindWindow)
    }

    // MARK: - Live sources

    func followLiveSources(on engine: isolated some TurnsEngine) {
        guard !waits.followsLiveSources else { return }
        waits.followsLiveSources = true
        for (kind, open) in liveSources {
            guard let told = open() else { continue }
            engine.background.follow { [weak engine] in
                for await news in told {
                    switch news {
                    case .running(let live):
                        await engine?.isolated {
                            $0.turns.waits.live[kind] = live
                            $0.turns.adopt(live, by: kind, on: $0)
                        }
                    case .notice(let notice): engine?.queueLive(notice)
                    }
                }
            }
        }
    }

    func followLiveSource(
        at address: String?,
        ofPane agentID: String,
        kind: AgentKind,
        on engine: isolated some TurnsEngine
    ) {
        waits.paneSources.removeValue(forKey: agentID)?.cancel()
        guard let address, let told = adapters[kind]?.liveSource(at: address, ofPane: agentID) else { return }
        waits.paneSources[agentID] = engine.background.follow { [weak engine] in
            for await news in told {
                switch news {
                case .running(let live): engine?.queueLive(live, of: kind, inPane: agentID)
                case .notice(let notice): engine?.queueLive(notice)
                }
            }
            await engine?.isolated {
                // Cancelled, it was replaced by the source of the pane's next start.
                if !Task.isCancelled { $0.turns.waits.paneSources[agentID] = nil }
            }
        }
    }

    /// Follows the agent that a person started in a shell pane, once its first hook tells there is one.
    func followLiveSource(ofPaneThatTold event: AgentEvent, on engine: isolated some TurnsEngine) {
        guard let agentID = event.paneID, waits.paneSources[agentID] == nil, !event.endsSession,
            let address = adapters[event.agent]?.liveSourceAddress(ofPane: agentID)
        else { return }
        followLiveSource(at: address, ofPane: agentID, kind: event.agent, on: engine)
    }

    /// Follows the agent of a pane a client placed, which works since before this host started.
    func followLiveSource(leftInPane agentID: String, on engine: isolated some TurnsEngine) {
        guard waits.paneSources[agentID] == nil else { return }
        for kind in AgentKind.agents {
            guard let address = adapters[kind]?.liveSourceLeft(ofPane: agentID) else { continue }
            followLiveSource(at: address, ofPane: agentID, kind: kind, on: engine)
            return
        }
    }

    /// A session two processes run tells nothing.
    func adopt(
        _ live: [AgentPresence],
        by kind: AgentKind,
        of only: String? = nil,
        on engine: isolated some TurnsEngine
    ) {
        let bySession = Dictionary(grouping: live, by: \.sessionID)
        for (agentID, entry) in kept.entries where entry.kind == kind && (only == nil || agentID == only) {
            guard let session = entry.turn.sessionID, let found = bySession[session], found.count == 1 else { continue }
            let presence = found[0]
            // A starting pane may share its session with an agent outside Drakkar for a moment.
            let newProcess = !entry.turn.isStarting && entry.turn.exit == nil && entry.processID != presence.pid
            if newProcess { kept.update(agentID) { $0.processID = presence.pid } }
            let settle = UUID()
            take(.registry(presence, settle: settle), of: agentID, origin: nil, tellsUnchanged: newProcess, on: engine)
            if kept[agentID]?.turn.idleSettle == settle {
                awaitSettle(of: agentID, settle: settle, kind: entry.kind, on: engine)
            }
        }
    }

    func sessionAddress(among agentIDs: [String], from sender: String) -> AgentSessionAddress? {
        let kind = kind(of: sender)
        guard let tool = adapters[kind]?.agent.sessionMessageTool else { return nil }
        let reachable = agentIDs.compactMap { agentID -> (address: AgentSessionAddress, ended: Date)? in
            guard agentID != sender, self.kind(of: agentID) == kind, let turn = kept[agentID]?.turn, turn.exit == nil,
                let session = turn.sessionID, let process = onlyProcess(of: session, by: kind),
                let address = AgentSessionAddress(address: process.address, name: process.name, tool: tool)
            else { return nil }
            return (address, turn.lastTurnEnd?.date ?? .distantPast)
        }
        return reachable.max { $0.ended < $1.ended }?.address
    }

    func mayBeIdle(session: String?, of kind: AgentKind) -> Bool {
        guard waits.live[kind] != nil else { return true }
        guard let session, let process = onlyProcess(of: session, by: kind) else { return false }
        return process.status != .busy && process.status != .waiting
    }

    private func onlyProcess(of sessionID: String, by kind: AgentKind) -> AgentPresence? {
        let processes = (waits.live[kind] ?? []).filter { $0.sessionID == sessionID }
        return processes.count == 1 ? processes[0] : nil
    }

    /// Lets the registry's idle stand once no event came within the agent's grace: the registry may tell of the end
    /// of a turn before the agent does.
    private func awaitSettle(of agentID: String, settle: UUID, kind: AgentKind, on engine: isolated some TurnsEngine) {
        let grace = wakeGrace(of: kind)
        engine.background.follow { [weak engine] in
            guard (try? await Task.sleep(for: grace)) != nil else { return }
            engine?.queueTake(.idleSettled(settle), of: agentID)
        }
    }
}
