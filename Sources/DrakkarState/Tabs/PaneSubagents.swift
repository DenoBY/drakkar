import DrakkarCore
import DrakkarServices
import Foundation

/// What a pane's hooks told about the background work of its agent: which subagents and other tasks run,
/// and which subagent asks the user.
///
/// A subagent's own events do not change the pane's status, except a question or a permission prompt:
/// the agent's turn ends with its own `Stop`, and while background subagents, shells, monitors or
/// workflows still run the pane waits for them (`waiting · 2 agents · 1 shell`) instead of being done.
///
/// The `background_tasks` list of `Stop` and `SubagentStop` is the truth about which run; `SubagentStart`
/// and `SubagentStop` keep the set where an event has no list, and a lost `SubagentStop` (a subagent
/// stopped from `/tasks`, one that failed) is corrected by the next list. No hook tells of a task's end:
/// Claude Code wakes the agent with its result, and the next `Stop`'s list no longer has it.
///
/// A subagent that ends its turn while a shell or monitor it started runs waits for it out of the list and
/// starts again once it is done: it counts as a running agent, and its task is not counted on its own. A
/// server it started is found like the agent's own and holds neither.
///
/// A shell that serves (listens on a TCP port, such as `npm run dev`) never ends on its own: it is not
/// waited for once found. A server binds within seconds of its start, so a shell that has not within
/// ``AppStore/serverBindWindow`` of its first check is not checked again. It serves once it listens through
/// ``AppStore/serverSettle`` with its processes quiet: a server waits for requests, while a test run that
/// listens on a port of its own for a while keeps working and ends.
struct PaneSubagents: Equatable {
    /// Subagents that started (`SubagentStart`) or asked and have not stopped, by `agent_id`.
    private(set) var running: Set<String> = []
    /// The other background tasks of the last list, by id.
    private(set) var tasks: [String: BackgroundTaskKind] = [:]
    /// The commands of the shells of the last list, by id.
    private(set) var commands: [String: String] = [:]
    /// Tasks the agent started with `Monitor`, which the list calls shells.
    private(set) var monitors: Set<String> = []
    /// Shells found to serve.
    private(set) var servers: Set<String> = []
    /// The subagent that started each task, when its hooks told.
    private(set) var owners = BackgroundTaskOwners()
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
    /// The background tasks the agent itself started since its last `Stop`, by id.
    private(set) var startedInTurn: Set<String> = []
    /// True from a `Stop` whose list misses a task started in its turn until the agent's next prompt: that
    /// task ended in the turn, and Claude Code wakes the agent with its result right after.
    private(set) var wakeExpected = false

    mutating func start(_ id: String) {
        running.insert(id)
    }

    mutating func stop(_ id: String) {
        running.remove(id)
    }

    /// Takes `list`, the session's background subagents in flight, as the ones that run; `stopping`,
    /// the subagent whose `SubagentStop` sent it, is over.
    mutating func take(_ list: Set<String>, stopping: String? = nil) {
        running = list
        if let stopping { running.remove(stopping) }
    }

    /// Takes the session's other background tasks in flight that `event` lists, if it does, as the ones
    /// that run, with the commands of its shells.
    mutating func take(tasksOf event: HookEvent) {
        guard let list = event.backgroundTasks else { return }
        tasks = list
        commands = event.backgroundCommands ?? [:]
        monitors.formIntersection(list.keys)
        servers.formIntersection(list.keys)
        probeStarts = probeStarts.filter { list[$0.key] != nil }
        listeningSince = listeningSince.filter { list[$0.key] != nil }
        processorTimes = processorTimes.filter { list[$0.key] != nil }
        owners.take(event)
    }

    /// Notes the task an event says the agent or one of its subagents started.
    mutating func noteStartedTask(of event: HookEvent) {
        owners.note(event)
        // A subagent's task wakes that subagent, not the agent.
        if event.subagentID == nil, let task = event.startedTaskID { startedInTurn.insert(task) }
    }

    /// Takes the end of the agent's turn whose `Stop` lists `running`, the background tasks that still run;
    /// `nil` when it has no list.
    mutating func endTurn(running: Set<String>?) {
        wakeExpected = running.map { !startedInTurn.isSubset(of: $0) } ?? false
        startedInTurn = []
    }

    /// Takes Claude Code's prompt that woke the agent: the wake it was expecting came.
    mutating func woke() {
        wakeExpected = false
    }

    /// Forgets which tasks subagent `id` started: it is over, so a task of it still listed is the agent's.
    mutating func forgetTasks(of id: String) {
        owners.forget(agent: id)
    }

    /// Notes that task `id` is a monitor.
    mutating func noteMonitor(_ id: String) {
        monitors.insert(id)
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

    /// The background work as the user's prompt leaves it: nothing runs until the next list says so;
    /// which tasks are monitors, which serve, since when each is checked and who started it is kept for it.
    func forgettingWork() -> PaneSubagents {
        var fresh = PaneSubagents()
        fresh.monitors = monitors
        fresh.owners = owners
        fresh.servers = servers
        fresh.probeStarts = probeStarts
        fresh.listeningSince = listeningSince
        fresh.processorTimes = processorTimes
        return fresh
    }

    /// Subagents that run or wait for a running task they started that does not serve.
    var workingAgents: Set<String> {
        running.union(owners.agents(of: tasks.keys.filter { !servers.contains($0) }))
    }

    /// True while background subagents or other tasks of the agent run that it waits for.
    var hasWork: Bool {
        !workingAgents.isEmpty || tasks.keys.contains(where: isOwnTask)
    }

    /// The running tasks other than subagents that the agent waits for, by kind; a subagent's task counts
    /// as its subagent.
    var taskCounts: BackgroundTaskCounts {
        BackgroundTaskCounts(
            tasks.compactMap { id, kind in
                guard isOwnTask(id) else { return nil }
                return monitors.contains(id) ? .monitor : kind
            }
        )
    }

    /// Whether the agent waits for task `id` itself: no subagent started it and it does not serve.
    private func isOwnTask(_ id: String) -> Bool {
        !servers.contains(id) && !owners.isSubagents(id)
    }

    /// The commands of the running shells to check for servers at `now`, by id: not found to serve, and
    /// first checked less than `window` ago, not yet, or found to listen; monitors are left out, a subagent's
    /// shells are not.
    func shellsToProbe(at now: ContinuousClock.Instant, within window: Duration) -> [String: String] {
        commands.filter { id, _ in
            tasks[id] == .shell && !monitors.contains(id) && !servers.contains(id)
                && (probeStarts[id].map { now - $0 < window } ?? true || listeningSince[id] != nil)
        }
    }

    /// Notes that subagent `id` asks the user, over the pane's `status` and what the pane asks.
    mutating func ask(_ id: String, over status: AgentStatus, asking ask: AgentAsk?) {
        // It asks, so it runs, even if its `SubagentStart` got lost.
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
    /// Takes the status one of the agent's hook events or one of its subagents' says, and `ask`, what
    /// the event asks of the user.
    func applyStatus(of event: HookEvent, ask: AgentAsk?) {
        if let monitor = event.monitorTaskID { subagents.noteMonitor(monitor) }
        subagents.noteStartedTask(of: event)
        if let id = event.subagentID {
            applySubagentStatus(of: event, id: id, ask: ask)
            return
        }
        let wasAsked = subagents.asking != nil
        noteSubagents(inOwn: event)
        guard let reported = event.agentStatus else {
            if event.name == .sessionEnd, wasAsked || status.isWaiting { setStatus(.idle, at: event) }
            return
        }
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
    private func noteSubagents(inOwn event: HookEvent) {
        switch event.name {
        case .userPromptSubmit where !event.isInjectedPrompt:
            // The user's prompt: a lost `SubagentStop` or a task's end must not keep the pane waiting;
            // the next `Stop`'s list tells which still run. Claude Code's prompt that wakes the agent with
            // a background task's result continues the work.
            subagents = subagents.forgettingWork()
        case .userPromptSubmit:
            subagents.woke()
        case .sessionEnd:
            subagents = PaneSubagents()
        case .postToolUse where event.toolStatus == "completed":
            // The `Agent` call returned its subagent's answer, even when its `SubagentStop` got lost.
            if let id = event.toolAgentID {
                subagents.stop(id)
                subagents.forgetTasks(of: id)
            }
        case .stop, .stopFailure:
            if let list = event.backgroundAgents { subagents.take(list) }
            subagents.take(tasksOf: event)
            // A failed turn wakes nobody.
            subagents.endTurn(running: event.name == .stop ? event.backgroundTasks.map { Set($0.keys) } : nil)
            // A turn ends only once a foreground subagent's question is over: one still up is a
            // background subagent's.
            if let asker = subagents.asking, !subagents.running.contains(asker) { _ = subagents.endAsk() }
        default:
            break
        }
    }

    /// Takes an event of subagent `id`: its start and stop count, a question makes the pane need the
    /// user, the asker's next event takes that back.
    private func applySubagentStatus(of event: HookEvent, id: String, ask: AgentAsk?) {
        switch event.name {
        case .subagentStart:
            subagents.start(id)
        case .subagentStop:
            subagents.stop(id)
            if let list = event.backgroundAgents { subagents.take(list, stopping: id) }
            subagents.take(tasksOf: event)
        case .stopFailure:
            // An API error ended it; no `SubagentStop` follows.
            subagents.stop(id)
        default:
            break
        }
        if event.agentStatus == .needsYou {
            subagents.ask(id, over: status, asking: self.ask)
            statusDetail = event.toolName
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

    /// The agent's last background subagent stopped and the agent did not take up its result: the
    /// turn is over.
    func finishWaiting() {
        guard status == .waiting(agents: 0) else { return }
        status = .done
        lastActivity = Date()
    }

    private func setStatus(_ new: AgentStatus, at event: HookEvent) {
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
