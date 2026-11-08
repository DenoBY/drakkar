import DrakkarModel
import DrakkarServices
import Foundation

/// What a pane's agent events told about the background work of its agent: which subagents and other tasks
/// run, and which subagent asks the user.
///
/// A subagent's own events do not change the pane's status, except a question or a permission prompt:
/// the agent's turn ends with its own end of turn, and while background subagents, shells, monitors or
/// workflows still run the pane waits for them (`waiting · 2 agents · 1 shell`) instead of being done.
///
/// The ``BackgroundWork`` the end of a turn or of a subagent lists is the truth about which run; the start
/// and end of subagents keep the set where an event has no list, and a lost end (a subagent stopped from
/// `/tasks`, one that failed) is corrected by the next list. No event tells of a task's end: the agent
/// wakes with its result, and the next list no longer has it; a task with a ``RunningTask/deadline`` is
/// over once it passes, even when nothing wakes.
///
/// A subagent that waits for a shell or monitor it started (``RunningTask/owner``) counts as a running
/// agent, and its task is not counted on its own. A server it started is found like the agent's own and
/// holds neither.
///
/// A shell that serves (listens on a TCP port, such as `npm run dev`) never ends on its own: it is not
/// waited for once found. A server binds within seconds of its start, so a shell that has not within
/// ``AppStore/serverBindWindow`` of its first check is not checked again. It serves once it listens through
/// ``AppStore/serverSettle`` with its processes quiet: a server waits for requests, while a test run that
/// listens on a port of its own for a while keeps working and ends.
struct PaneSubagents: Equatable {
    /// Subagents that started or asked and have not stopped, by id.
    private(set) var running: Set<String> = []
    /// The other background tasks of the last list, by id.
    private(set) var tasks: [String: BackgroundTaskKind] = [:]
    /// The commands of the shells of the last list, by id.
    private(set) var commands: [String: String] = [:]
    /// Shells found to serve.
    private(set) var servers: Set<String> = []
    /// The subagent that started each task of the last list, by task id, when the agent told.
    private(set) var taskOwners: [String: String] = [:]
    /// When each task of the last list with a time limit is over at the latest, by task id.
    private(set) var deadlines: [String: Date] = [:]
    /// When each shell was first checked for a server.
    private(set) var probeStarts: [String: ContinuousClock.Instant] = [:]
    /// When each shell that listens on a port of its own was first found to with its processes quiet, in
    /// checks with no break.
    private(set) var listeningSince: [String: ContinuousClock.Instant] = [:]
    /// The processor time the processes of each shell had used at its last check.
    private(set) var processorTimes: [String: ProcessorReading] = [:]
    /// The subagent whose question or permission prompt is up.
    private(set) var asking: String?
    /// The pane's status under that question: what it goes back to once the question is answered.
    var statusUnderAsk: AgentStatus?
    /// What the agent itself asked under that question, while it was asking too.
    var askUnder: AgentAsk?
    /// True from an end of turn whose list misses a task started in its turn until the agent's next prompt:
    /// that task ended in the turn, and the agent wakes with its result right after.
    private(set) var wakeExpected = false

    mutating func start(_ id: String) {
        running.insert(id)
    }

    mutating func stop(_ id: String) {
        running.remove(id)
    }

    /// Takes `list`, the session's background subagents in flight, as the ones that run; `stopping`,
    /// the subagent whose end sent it, is over.
    mutating func take(_ list: Set<String>, stopping: String? = nil) {
        running = list
        if let stopping { running.remove(stopping) }
    }

    /// Takes the session's other background tasks in flight that `work` lists as the ones that run, with
    /// the commands of its shells and who started each.
    mutating func take(tasksOf work: BackgroundWork) {
        let list = work.tasks
        tasks = list.mapValues(\.kind)
        commands = list.compactMapValues(\.command)
        taskOwners = list.compactMapValues(\.owner)
        deadlines = list.compactMapValues(\.deadline)
        servers.formIntersection(list.keys)
        probeStarts = probeStarts.filter { list[$0.key] != nil }
        listeningSince = listeningSince.filter { list[$0.key] != nil }
        processorTimes = processorTimes.filter { list[$0.key] != nil }
    }

    /// Takes the end of the agent's turn; `wakeExpected` tells that a task it started in the turn ended.
    mutating func endTurn(wakeExpected: Bool) {
        self.wakeExpected = wakeExpected
    }

    /// Takes the prompt that woke the agent (``AgentEvent/Kind/promptSubmitted(by:title:)`` by `.wake`): the
    /// wake it was expecting came.
    mutating func woke() {
        wakeExpected = false
    }

    /// Forgets which tasks subagent `id` started: it is over, so a task of it still listed is the agent's.
    mutating func forgetTasks(of id: String) {
        taskOwners = taskOwners.filter { $0.value != id }
    }

    /// The earliest deadline of the tasks the agent or its subagents wait for; `nil` when none has one.
    var nextDeadline: Date? {
        deadlines.filter { !servers.contains($0.key) }.values.min()
    }

    /// Takes the tasks whose deadline is not after `now` as over, as a list without them would.
    ///
    /// The agent wakes with the end of a task of its own, as with one that ended in its turn; a subagent's
    /// task wakes that subagent, which may be over, so nothing wakes the agent for it.
    ///
    /// - Returns: The ids of the tasks it took as over.
    mutating func expire(at now: Date) -> Set<String> {
        let over = Set(deadlines.filter { $0.value <= now }.keys)
        guard !over.isEmpty else { return [] }
        if over.contains(where: isOwnTask) { wakeExpected = true }
        tasks = tasks.filter { !over.contains($0.key) }
        commands = commands.filter { !over.contains($0.key) }
        taskOwners = taskOwners.filter { !over.contains($0.key) }
        deadlines = deadlines.filter { !over.contains($0.key) }
        servers.subtract(over)
        probeStarts = probeStarts.filter { !over.contains($0.key) }
        listeningSince = listeningSince.filter { !over.contains($0.key) }
        processorTimes = processorTimes.filter { !over.contains($0.key) }
        return over
    }

    /// Notes that the shells `ids` are checked for servers at `now`; the first check of each counts.
    mutating func noteProbed(_ ids: some Sequence<String>, at now: ContinuousClock.Instant) {
        for id in ids where probeStarts[id] == nil { probeStarts[id] = now }
    }

    /// Takes a check at `now` of the shells `probed`, whose processes do what `activity` says.
    ///
    /// A shell whose processes used `busyShare` of a processor or more since its last check works: it listens
    /// from this check on, as one that did not listen before.
    ///
    /// - Returns: The shells that have listened quietly for `settle` since the check that first found them so:
    ///   they serve.
    mutating func noteActivity(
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

    /// Notes that the shells `ids` serve.
    mutating func noteServers(_ ids: Set<String>) {
        servers.formUnion(ids.intersection(tasks.keys))
    }

    /// The background work as the user's prompt leaves it: nothing runs until the next list says so, but
    /// a session cron, which the prompt leaves due; which tasks serve and since when each is checked is kept
    /// for it.
    func forgettingWork() -> PaneSubagents {
        var fresh = PaneSubagents()
        fresh.tasks = tasks.filter { $0.value == .cron }
        fresh.servers = servers
        fresh.probeStarts = probeStarts
        fresh.listeningSince = listeningSince
        fresh.processorTimes = processorTimes
        return fresh
    }

    /// Subagents that run or wait for a running task they started that does not serve.
    var workingAgents: Set<String> {
        running.union(tasks.keys.filter { !servers.contains($0) }.compactMap { taskOwners[$0] })
    }

    /// True while background subagents or other tasks of the agent run that it waits for.
    var hasWork: Bool {
        !workingAgents.isEmpty || tasks.keys.contains(where: isOwnTask)
    }

    /// The running tasks other than subagents that the agent waits for, by kind; a subagent's task counts
    /// as its subagent.
    var taskCounts: BackgroundTaskCounts {
        BackgroundTaskCounts(
            tasks.compactMap { id, kind in isOwnTask(id) ? kind : nil }
        )
    }

    /// Whether the agent waits for task `id` itself: no subagent started it and it does not serve.
    private func isOwnTask(_ id: String) -> Bool {
        !servers.contains(id) && taskOwners[id] == nil
    }

    /// The commands of the running shells to check for servers at `now`, by id: not found to serve, and
    /// first checked less than `window` ago, not yet, or found to listen; a subagent's shells are among them.
    func shellsToProbe(at now: ContinuousClock.Instant, within window: Duration) -> [String: String] {
        commands.filter { id, _ in
            tasks[id] == .shell && !servers.contains(id)
                && (probeStarts[id].map { now - $0 < window } ?? true || listeningSince[id] != nil)
        }
    }

    /// Notes that subagent `id` asks the user, over the pane's `status` and what the pane asks.
    mutating func ask(_ id: String, over status: AgentStatus, asking ask: AgentAsk?) {
        // It asks, so it runs, even if its start got lost.
        running.insert(id)
        if asking == nil {
            statusUnderAsk = status
            askUnder = status == .needsYou ? ask : nil
        }
        asking = id
    }

    /// Ends the question that is up.
    ///
    /// - Returns: The status under it.
    mutating func endAsk() -> AgentStatus? {
        defer {
            asking = nil
            statusUnderAsk = nil
            askUnder = nil
        }
        return statusUnderAsk
    }

    /// The status of a pane whose agent reports `status`: the end of a turn while background subagents
    /// or other tasks run waits for them.
    func resting(_ status: AgentStatus) -> AgentStatus {
        switch status {
        case .done where hasWork || wakeExpected, .waiting: .waiting(agents: workingAgents.count, tasks: taskCounts)
        default: status
        }
    }
}

/// The processor time a shell's processes had used at a check.
struct ProcessorReading: Equatable {
    var at: ContinuousClock.Instant
    var used: Duration

    /// The share of one processor the processes used from this reading to `later`; zero when time did not
    /// pass or processes that used some are gone.
    func share(until later: ProcessorReading) -> Double {
        let elapsed = later.at - at
        guard elapsed > .zero, later.used > used else { return 0 }
        return (later.used - used) / elapsed
    }
}

extension PaneModel {
    /// Takes the status one of the agent's events or one of its subagents' says, and `ask`, what the event
    /// asks of the user; a usage limit starts over at `limitResetsAt`.
    func applyStatus(of event: AgentEvent, ask: AgentAsk?, limitResetsAt: Date? = nil) {
        if let id = event.subagentID {
            applySubagentStatus(of: event, id: id, ask: ask)
            return
        }
        let wasAsked = subagents.asking != nil
        noteSubagents(inOwn: event)
        guard var reported = event.status else {
            if event.endsSession, wasAsked || status.isWaiting { setStatus(.idle, at: event) }
            return
        }
        if reported.isLimit { reported = .limit(resetsAt: limitResetsAt) }
        let own = subagents.resting(reported)
        // A subagent's question stays up over the agent's own work; it goes on under it. The agent's own
        // question shows and stays once the subagent's is answered.
        if subagents.asking != nil {
            subagents.statusUnderAsk = own
            subagents.askUnder = own == .needsYou ? ask : nil
            guard own == .needsYou else { return }
        }
        setStatus(own, at: event)
        self.ask = own == .needsYou ? ask : nil
    }

    /// Takes what an event of the agent itself tells about its subagents and its turn.
    private func noteSubagents(inOwn event: AgentEvent) {
        switch event.kind {
        case .promptSubmitted(by: .user, _):
            // The user's prompt: a lost end of a subagent or a task's end must not keep the pane waiting;
            // the next list tells which still run. The agent's own prompt that wakes it with a background
            // task's result continues the work.
            subagents = subagents.forgettingWork()
        case .promptSubmitted:
            subagents.woke()
        case .sessionEnded:
            subagents = PaneSubagents()
        case .helperLaunched(let launch) where launch.run == .finished:
            // The call returned its subagent's answer, even when the subagent's end got lost.
            if let id = launch.subagent {
                subagents.stop(id)
                subagents.forgetTasks(of: id)
            }
        case .turnEnded(_, let work), .turnFailed(_, _, _, let work), .limitReached(_, let work):
            if let work {
                subagents.take(work.agents)
                subagents.take(tasksOf: work)
            }
            subagents.endTurn(wakeExpected: work?.wakeExpected ?? false)
            // A turn ends only once a foreground subagent's question is over: one still up is a
            // background subagent's.
            if let asker = subagents.asking, !subagents.running.contains(asker) { _ = subagents.endAsk() }
        default:
            break
        }
    }

    /// Takes an event of subagent `id`: its start and stop count, a question makes the pane need the
    /// user, the asker's next event takes that back.
    private func applySubagentStatus(of event: AgentEvent, id: String, ask: AgentAsk?) {
        switch event.kind {
        case .subagentStarted:
            subagents.start(id)
        case .subagentEnded(let work, _):
            subagents.stop(id)
            if let work {
                subagents.take(work.agents, stopping: id)
                subagents.take(tasksOf: work)
            }
        case .turnFailed, .limitReached:
            // An API error ended it; no end of the subagent follows.
            subagents.stop(id)
        default:
            break
        }
        if case .needsUser(let activity, _) = event.kind {
            subagents.ask(id, over: status, asking: self.ask)
            statusDetail = activity
            setStatus(.needsYou, at: event)
            self.ask = ask
            return
        }
        if subagents.asking == id {
            // Answered, or the asker went on or stopped another way.
            let under = subagents.askUnder
            let back = subagents.resting(subagents.endAsk() ?? .working)
            setStatus(back, at: event)
            self.ask = back == .needsYou ? under : nil
        } else if let under = subagents.statusUnderAsk {
            subagents.statusUnderAsk = subagents.resting(under)
        } else if status.isWaiting, subagents.resting(status) != status {
            setStatus(subagents.resting(status), at: event)
        }
    }

    /// Takes `ids`, background shells of the agent found to serve: an agent whose turn is over and that
    /// waited only for them is done, one that waits for more waits for the rest.
    func noteServers(_ ids: Set<String>) {
        subagents.noteServers(ids)
        if let under = subagents.statusUnderAsk {
            subagents.statusUnderAsk = subagents.resting(under)
        } else if status.isWaiting {
            let rested = subagents.hasWork ? subagents.resting(status) : .done
            guard rested != status else { return }
            status = rested
            lastActivity = Date()
        }
    }

    /// Takes the background tasks whose deadline is not after `now` as over: an agent whose turn is over and
    /// that waited only for them is done, or waits to wake when one of them was its own.
    ///
    /// - Returns: The ids of the tasks it took as over.
    func expireTasks(at now: Date) -> Set<String> {
        let over = subagents.expire(at: now)
        guard !over.isEmpty else { return [] }
        if let under = subagents.statusUnderAsk {
            subagents.statusUnderAsk = subagents.resting(under)
        } else if status.isWaiting {
            let rested = subagents.resting(.done)
            if rested != status {
                status = rested
                lastActivity = Date()
            }
        }
        return over
    }

    /// The agent's last background subagent stopped and the agent did not take up its result: the
    /// turn is over.
    func finishWaiting() {
        guard status == .waiting(agents: 0) else { return }
        status = .done
        lastActivity = Date()
    }

    private func setStatus(_ new: AgentStatus, at event: AgentEvent) {
        status = new
        hookStatusDate = event.receivedAt ?? Date()
        lastActivity = hookStatusDate
        if new == .working { isQuietAfterRestore = false }
    }
}

nonisolated extension AgentStatus {
    /// True while the agent's turn is over and its background subagents or other tasks, or the workspaces
    /// it created still work.
    package var isWaiting: Bool {
        if case .waiting = self { return true }
        return false
    }
}
