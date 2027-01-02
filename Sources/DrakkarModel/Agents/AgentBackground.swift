#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What an agent's events told about its background work: which subagents and other tasks
/// run, and which subagent asks the user.
///
/// A subagent's own events do not change the agent's status, except a question or a permission prompt:
/// the agent's turn ends with its own end of turn, and while background subagents, shells, monitors or
/// workflows still run the agent waits for them (`waiting · 2 agents · 1 shell`) instead of being done.
///
/// The ``BackgroundWork`` the end of a turn or of a subagent lists is the truth about which run; the start
/// and end of subagents keep the set where an event has no list, and a lost end (a subagent stopped from
/// `/tasks`, one that failed) is corrected by the next list. No event tells of a task's end: the agent
/// wakes with its result, and the next list no longer has it; a task with a ``RunningTask/deadline`` is
/// over once it passes, even when nothing wakes.
///
/// A subagent that waits for a shell or monitor it started (``RunningTask/owner``) counts as a running
/// agent, and its task is not counted on its own, even one that listens on a port: Claude Code gives the
/// subagent's result only once that task ends, and a run of tests or scenarios that listens a while would
/// pass for a server. Only the agent's own shells are checked for servers. A subagent that gave its final
/// result (``BackgroundWork/delivered``) no longer holds, nor do the tasks it left running: one forgotten, such
/// as a loop that never ends, would hold the agent until someone stops the subagent.
///
/// A shell that serves (listens on a TCP port, such as `npm run dev`) never ends on its own: it is not
/// waited for once found. A server binds within seconds of its start, so a shell that has not bound within
/// the checks' bind window since its first check is not checked again. It serves once it listens through
/// the checks' settle time with its processes quiet: a server waits for requests, while a test run that
/// listens on a port of its own for a while keeps working and ends.
///
/// Nor is a shell waited for whose command is known never to end (``RunningTask/neverEnds``), such as `caffeinate -di`.
package struct AgentBackground: Sendable, Hashable {
    /// Subagents that started or asked and have not stopped, by id.
    package private(set) var running: Set<String> = []
    /// The other background tasks of the last list, by id.
    package private(set) var tasks: [String: BackgroundTaskKind] = [:]
    /// The commands of the shells of the last list, by id.
    package private(set) var commands: [String: String] = [:]
    /// Shells found to serve.
    package private(set) var servers: Set<String> = []
    /// Shells of the last list whose command never ends on its own.
    package private(set) var endless: Set<String> = []
    /// The subagent that started each task of the last list, by task id, when the agent told.
    package private(set) var taskOwners: [String: String] = [:]
    /// Subagents of the last list that gave their final result: neither they nor what they left running hold.
    package private(set) var delivered: Set<String> = []
    /// When each task of the last list with a time limit is over at the latest, by task id.
    package private(set) var deadlines: [String: Date] = [:]
    /// When each shell was first checked for a server.
    package private(set) var probeStarts: [String: ContinuousClock.Instant] = [:]
    /// When each shell that listens on a port of its own was first found to with its processes quiet, in
    /// checks with no break.
    package private(set) var listeningSince: [String: ContinuousClock.Instant] = [:]
    /// The processor time the processes of each shell had used at its last check.
    package private(set) var processorTimes: [String: ProcessorReading] = [:]
    /// The subagent whose question or permission prompt is up.
    package private(set) var asking: String?
    /// The pane's status under that question: what it goes back to once the question is answered.
    package var statusUnderAsk: AgentStatus?
    /// What the agent itself asked under that question, while it was asking too.
    package var askUnder: AgentAsk?
    private var askedUnderAt: Date?
    private var isAskUnderAnswered = false
    /// True from an end of turn the notice of ended background work waits for until the agent's next prompt: the agent
    /// wakes with it right after.
    package private(set) var wakeExpected = false
    private var agentsOutlivingTurn: Set<String> = []
    private var unlistedAgentsSincePrompt: Set<String> = []
    private var unlistedTasksSincePrompt: [String: BackgroundTaskKind] = [:]

    package init() {}

    /// Subagent `id` started.
    package mutating func start(_ id: String) {
        running.insert(id)
        delivered.remove(id)
    }

    /// Subagent `id` went on after it gave its final result, such as when a task it left running woke it: it holds
    /// again.
    package mutating func wentOn(_ id: String) {
        delivered.remove(id)
    }

    /// Subagent `id` stopped.
    package mutating func stop(_ id: String) {
        running.remove(id)
        unlistedAgentsSincePrompt.remove(id)
    }

    package mutating func take(_ run: HelperLaunch.Run, afterCallOf id: String) {
        switch run {
        case .finished:
            // The call returned its subagent's answer, even when the subagent's end got lost.
            stop(id)
            taskOwners = taskOwners.filter { $0.value != id }
        case .background: agentsOutlivingTurn.insert(id)
        case .other: break
        }
    }

    /// Takes `list`, the session's background subagents in flight, as the ones that run; `stopping`,
    /// the subagent whose end sent it, is over.
    package mutating func take(_ list: Set<String>, stopping: String? = nil) {
        running = list
        unlistedAgentsSincePrompt = []
        if let stopping { running.remove(stopping) }
    }

    /// Takes the session's other background tasks in flight that `work` lists as the ones that run, with
    /// the commands of its shells and who started each.
    package mutating func take(tasksOf work: BackgroundWork) {
        let list = work.tasks
        unlistedTasksSincePrompt = [:]
        tasks = list.mapValues(\.kind)
        commands = list.compactMapValues(\.command)
        taskOwners = list.compactMapValues(\.owner)
        deadlines = list.compactMapValues(\.deadline)
        delivered = work.delivered ?? []
        servers.formIntersection(list.keys)
        endless = Set(list.filter(\.value.neverEnds).keys)
        probeStarts = probeStarts.filter { list[$0.key] != nil }
        listeningSince = listeningSince.filter { list[$0.key] != nil }
        processorTimes = processorTimes.filter { list[$0.key] != nil }
    }

    /// Takes the end of the agent's turn; `wakeExpected` tells that a notice of ended background work follows it.
    package mutating func endTurn(wakeExpected: Bool) {
        self.wakeExpected = wakeExpected
        unlistedAgentsSincePrompt = []
        unlistedTasksSincePrompt = [:]
        agentsOutlivingTurn = workingAgents
    }

    /// Takes the prompt that woke the agent (``AgentEvent/Kind/promptSubmitted(by:title:line:)`` by `.wake`): the
    /// wake it was expecting came.
    package mutating func woke(withEndOf finished: Set<String>) {
        wakeExpected = false
        drop(finished)
    }

    /// The earliest deadline of the tasks the agent or its subagents wait for; `nil` when none has one.
    package var nextDeadline: Date? {
        deadlines.filter { !servers.contains($0.key) }.values.min()
    }

    /// Takes the tasks whose deadline is not after `now` as over, as a list without them would.
    ///
    /// The agent wakes with the end of a task of its own, as with one that ended in its turn; a subagent's
    /// task wakes that subagent, which may be over, so nothing wakes the agent for it.
    ///
    /// - Returns: The ids of the tasks it took as over.
    package mutating func expire(at now: Date) -> Set<String> {
        let over = Set(deadlines.filter { $0.value <= now }.keys)
        guard !over.isEmpty else { return [] }
        if over.contains(where: isOwnTask) { wakeExpected = true }
        drop(over)
        return over
    }

    private mutating func drop(_ over: Set<String>) {
        guard !over.isEmpty else { return }
        tasks = tasks.filter { !over.contains($0.key) }
        unlistedTasksSincePrompt = unlistedTasksSincePrompt.filter { !over.contains($0.key) }
        commands = commands.filter { !over.contains($0.key) }
        taskOwners = taskOwners.filter { !over.contains($0.key) }
        deadlines = deadlines.filter { !over.contains($0.key) }
        servers.subtract(over)
        probeStarts = probeStarts.filter { !over.contains($0.key) }
        listeningSince = listeningSince.filter { !over.contains($0.key) }
        processorTimes = processorTimes.filter { !over.contains($0.key) }
    }

    /// Notes that the shells `ids` are checked for servers at `now`; the first check of each counts.
    package mutating func noteProbed(_ ids: some Sequence<String>, at now: ContinuousClock.Instant) {
        for id in ids where probeStarts[id] == nil { probeStarts[id] = now }
    }

    /// Takes a check at `now` of the shells `probed`, whose processes do what `activity` says.
    ///
    /// A shell whose processes used `busyShare` of a processor or more since its last check works: it listens
    /// from this check on, as one that did not listen before.
    ///
    /// - Returns: The shells that have listened quietly for `settle` since the check that first found them so:
    ///   they serve.
    package mutating func noteActivity(
        _ activity: [String: ShellActivity],
        among probed: some Sequence<String>,
        at now: ContinuousClock.Instant,
        settle: Duration,
        busyShare: Double
    ) -> Set<String> {
        var serving: Set<String> = []
        for id in probed {
            let read = activity[id]
            let last = processorTimes[id]
            processorTimes[id] = read.map { ProcessorReading(at: now, used: $0.processorTime) }
            guard let read, read.listens else {
                listeningSince[id] = nil
                continue
            }
            let busy = last.map { $0.share(until: ProcessorReading(at: now, used: read.processorTime)) >= busyShare }
            if busy == true || listeningSince[id] == nil { listeningSince[id] = now }
            if let since = listeningSince[id], now - since >= settle { serving.insert(id) }
        }
        return serving
    }

    /// Notes that the shells `ids` serve; a subagent's task is waited for whatever it does.
    package mutating func noteServers(_ ids: Set<String>) {
        servers.formUnion(ids.intersection(tasks.keys).filter { taskOwners[$0] == nil })
    }

    /// The background work as the user's prompt leaves it: nothing holds the agent until the next list says so, but
    /// a session cron, which the prompt leaves due; which tasks serve and since when each is checked is kept
    /// for it.
    package func forgettingWork() -> AgentBackground {
        var fresh = AgentBackground()
        fresh.tasks = tasks.filter { $0.value == .cron }
        fresh.servers = servers
        fresh.probeStarts = probeStarts
        fresh.listeningSince = listeningSince
        fresh.processorTimes = processorTimes
        fresh.agentsOutlivingTurn = agentsOutlivingTurn
        fresh.unlistedAgentsSincePrompt = countedAgents.intersection(agentsOutlivingTurn)
        fresh.unlistedTasksSincePrompt = countedTasks.filter { $0.value != .cron }
        return fresh
    }

    func outlivesTurn(_ id: String) -> Bool { agentsOutlivingTurn.contains(id) }

    package var countedAgents: Set<String> { workingAgents.union(unlistedAgentsSincePrompt) }

    private var countedTasks: [String: BackgroundTaskKind] {
        tasks.filter { isOwnTask($0.key) }.merging(unlistedTasksSincePrompt) { listed, _ in listed }
    }

    package var countedTaskCounts: BackgroundTaskCounts { BackgroundTaskCounts(countedTasks.values) }

    package var standing: StandingBackground {
        StandingBackground(
            agents: countedAgents,
            tasks: Dictionary(
                uniqueKeysWithValues: countedTasks.map { ($0, RunningTask(kind: $1, deadline: deadlines[$0])) }
            ),
            unlistedSincePrompt: unlistedAgentsSincePrompt.subtracting(workingAgents)
                .union(unlistedTasksSincePrompt.keys.filter { tasks[$0] == nil }),
            servers: servers
        )
    }

    package mutating func take(_ standing: StandingBackground) {
        let unlisted = standing.unlistedSincePrompt
        let listed = standing.tasks.filter { !unlisted.contains($0.key) }
        take(standing.agents.subtracting(unlisted))
        take(tasksOf: BackgroundWork(tasks: listed))
        unlistedAgentsSincePrompt = standing.agents.intersection(unlisted)
        unlistedTasksSincePrompt = standing.tasks.filter { unlisted.contains($0.key) }.mapValues(\.kind)
        servers = standing.servers
        agentsOutlivingTurn = standing.agents
    }

    /// Subagents that run or wait for a running task they started, but for those that gave their final result.
    package var workingAgents: Set<String> {
        running.union(tasks.keys.compactMap { taskOwners[$0] }).subtracting(delivered)
    }

    /// True while background subagents or other tasks of the agent run that it waits for.
    package var hasWork: Bool {
        !workingAgents.isEmpty || tasks.keys.contains(where: isOwnTask)
    }

    /// The running tasks other than subagents that the agent waits for, by kind; a subagent's task counts
    /// as its subagent.
    package var taskCounts: BackgroundTaskCounts {
        BackgroundTaskCounts(
            tasks.compactMap { id, kind in isOwnTask(id) ? kind : nil }
        )
    }

    /// Whether the agent waits for task `id` itself: no subagent started it, and it neither serves nor runs forever.
    private func isOwnTask(_ id: String) -> Bool {
        !servers.contains(id) && !endless.contains(id) && taskOwners[id] == nil
    }

    /// The commands of the agent's own running shells to check for servers at `now`, by id: not found to
    /// serve, and first checked less than `window` ago, not yet, or found to listen.
    package func shellsToProbe(at now: ContinuousClock.Instant, within window: Duration) -> [String: String] {
        commands.filter { id, _ in
            tasks[id] == .shell && isOwnTask(id)
                && (probeStarts[id].map { now - $0 < window } ?? true || listeningSince[id] != nil)
        }
    }

    /// Notes that subagent `id` asks the user, over the pane's `status` and what the pane asks.
    package mutating func ask(_ id: String, over status: AgentStatus, asking ask: AgentAsk?, since date: Date?) {
        // It asks, so it runs, even if its start got lost.
        running.insert(id)
        delivered.remove(id)
        if asking == nil {
            goOnUnder(status, asking: ask, since: date)
        }
        asking = id
    }

    package mutating func goOnUnder(_ status: AgentStatus, asking ask: AgentAsk?, since date: Date?) {
        statusUnderAsk = status
        askUnder = status == .needsYou ? ask : nil
        askedUnderAt = status == .needsYou ? date : nil
        isAskUnderAnswered = false
    }

    /// Notes that what the agent itself asked was answered at `date`; ``statusUnderAsk`` stays, as the session registry
    /// must not end the subagent's question by what it tells of the agent's own.
    package mutating func answerUnder(at date: Date) {
        guard statusUnderAsk == .needsYou, askedUnderAt.map({ $0 < date }) != false else { return }
        askUnder = nil
        isAskUnderAnswered = true
    }

    /// Ends the question that is up.
    ///
    /// - Returns: The status under it.
    package mutating func endAsk() -> AgentStatus? {
        defer {
            asking = nil
            statusUnderAsk = nil
            askUnder = nil
            askedUnderAt = nil
            isAskUnderAnswered = false
        }
        return isAskUnderAnswered ? .working : statusUnderAsk
    }

    /// The status of a pane whose agent reports `status`: the end of a turn while background subagents
    /// or other tasks run waits for them.
    package func resting(_ status: AgentStatus) -> AgentStatus {
        switch status {
        case .done where hasWork || wakeExpected, .waiting: .waiting(agents: workingAgents.count, tasks: taskCounts)
        default: status
        }
    }
}

package struct StandingBackground: Sendable, Hashable, Codable {
    package var agents: Set<String>
    package var tasks: [String: RunningTask]
    package var unlistedSincePrompt: Set<String>
    package var servers: Set<String>

    package init(
        agents: Set<String> = [],
        tasks: [String: RunningTask] = [:],
        unlistedSincePrompt: Set<String> = [],
        servers: Set<String> = []
    ) {
        self.agents = agents
        self.tasks = tasks
        self.unlistedSincePrompt = unlistedSincePrompt
        self.servers = servers
    }
}

/// The processor time a shell's processes had used at a check.
package struct ProcessorReading: Sendable, Hashable {
    package var at: ContinuousClock.Instant
    package var used: Duration

    /// The share of one processor the processes used from this reading to `later`; zero when time did not
    /// pass or processes that used some are gone.
    package func share(until later: ProcessorReading) -> Double {
        let elapsed = later.at - at
        guard elapsed > .zero, later.used > used else { return 0 }
        return (later.used - used) / elapsed
    }
}
