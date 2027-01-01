import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The scheduler's work on a host: the tick, the requests, the runs and everything they leave.
///
/// On a Mac one copy lives per data folder, in the background program, and only while something runs; on a server the
/// daemon keeps it.
package actor AutomationRunner {
    /// The longest a run may take, its steps together.
    package static let runLimit = Duration.seconds(3600)
    /// How often the schedule is read while something runs.
    package static let tickInterval = Duration.seconds(60)
    /// Why a run was stopped at its limit.
    package static let timeoutReason = AutomationRunSteps.timeoutReason
    /// A `Run now` this old is not acted on: the moment it was meant for has passed.
    private static let requestLifetime: TimeInterval = 3600
    /// Longer than a call to a server may take.
    private static let leftoverKeyAge: TimeInterval = 3600
    private static let watchLatency = Duration.seconds(1)

    /// Why a run whose process ended without settling it failed.
    static let processEndedReason = "This run's process ended before the run did."

    private struct ActiveRun {
        var context: AutomationRunContext
        /// What the run has left of its limit; `nil` for a run in its own process, which keeps its limit there.
        var budget: AutomationRunBudget?
        /// The run's steps in this process, or the following of its own process.
        var task: Task<Void, Never>?
        var stopCause: AutomationRunStopCause?
        /// Whether the run goes in a process of its own, which this copy only follows (``AutomationRunProcesses``).
        var hasOwnProcess = false
    }

    private let parts: AutomationRunnerParts
    private let news: AutomationRunnerNews
    private let catalog: any AutomationCatalog
    private let schedule: any AutomationScheduleStore
    private let places: AutomationPlaces
    private let runs: AutomationRunStore
    private let inbox: InboxFolder
    private let requests: AutomationRequestFolder
    private let cleaner: AutomationStorageCleaner
    private let modes: AutomationModeStore
    private let steps: AutomationRunSteps
    private let end: AutomationRunEnd
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation
    private var active: [UUID: ActiveRun] = [:]
    private var isDraining = false
    /// The daemon gave way: the next one schedules, and follows the runs under way.
    private var isRetired = false
    /// The ticks under way, and who waits for them to end.
    private var ticks = 0
    private var tickWaiters: [CheckedContinuation<Void, Never>] = []
    /// The log told once that no Mac's clock is kept.
    private var toldNoClock = false

    /// Creates the runner; nothing runs until asked.
    ///
    /// - Parameters:
    ///   - parts: What it works with.
    ///   - news: What it tells the engine of its runs.
    package init(parts: AutomationRunnerParts, news: AutomationRunnerNews = .none) {
        self.parts = parts
        self.news = news
        let places = parts.places
        self.places = places
        catalog = parts.store()
        schedule = FileAutomationScheduleStore(places: places)
        runs = AutomationRunStore(places: places, log: parts.log)
        inbox = InboxFolder(places: places)
        requests = AutomationRequestFolder(places: places, log: parts.log)
        cleaner = AutomationStorageCleaner(runs: runs, inbox: inbox)
        modes = AutomationModeStore(places: places)
        steps = AutomationRunSteps(parts: parts, catalog: catalog, places: places, runs: runs, inbox: inbox)
        end = AutomationRunEnd(parts: parts, places: places, runs: runs, inbox: inbox)
        (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// The runs of this copy.
    package var activeRunIDs: Set<UUID> {
        Set(active.keys)
    }

    // MARK: - The copy's life

    /// Picks up what a crashed copy left and sweeps stale failures once, then ticks until nothing runs, or for its
    /// task's life with `untilIdle: false`.
    ///
    /// - Parameters:
    ///   - interval: How often the schedule is read while something runs.
    ///   - untilIdle: True for the Mac's background program, which launchd starts again; false for a server's daemon,
    ///     whose scheduler lives as long as it does.
    /// - Returns: The exit status: 0 when nothing is left to do, or once the task is cancelled.
    package func serve(interval: Duration = AutomationRunner.tickInterval, untilIdle: Bool = true) async -> Int32 {
        await recover()
        await sweepStaleFailures()
        try? FileManager.default.createDirectory(at: requests.url, withIntermediateDirectories: true)
        let timer = Task { [wake] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                wake.yield()
            }
        }
        let events = parts.watcher?.changes(under: requests.url, latency: Self.watchLatency)
        let watch = Task { [wake] in
            guard let events else { return }
            for await _ in events { wake.yield() }
        }
        defer {
            timer.cancel()
            watch.cancel()
        }
        var reader = wakes.makeAsyncIterator()
        while true {
            await tick()
            if isRetired { return 0 }
            if untilIdle || isDraining, active.isEmpty, isDraining || !hasWaitingRequest() { return 0 }
            // A cancelled task gets no more wakes.
            guard await reader.next(isolation: self) != nil else { return 0 }
        }
    }

    private func hasWaitingRequest() -> Bool {
        !requests.pending { $0.action.isForBackgroundProgram }.isEmpty
    }

    /// Acts on a termination by the mode: launchd sends SIGTERM for `bootout`, a logout and a shutdown alike.
    ///
    /// While Drakkar is open the running ones finish, as the app quit or the user only changed the mode; `Off` wants
    /// them stopped, and at a logout or shutdown nothing else would stop them cleanly in time.
    package func receivedTermination() {
        isDraining = true
        switch modes.read() {
        case .whileOpen:
            break
        case .off:
            stopEverything(.user)
        case .always:
            stopEverything(.shutdown)
        }
        wake.yield()
    }

    /// Stops scheduling for a daemon that gives way: the next one starts the runs, and follows those under way in
    /// their processes, which this copy leaves to it.
    ///
    /// Returns once the tick under way ended: a run it starts has its record and its process before the next daemon
    /// looks for them.
    package func retire() async {
        isRetired = true
        for (id, entry) in active where entry.hasOwnProcess {
            entry.task?.cancel()
            active[id] = nil
        }
        wake.yield()
        while ticks > 0 {
            await withCheckedContinuation { tickWaiters.append($0) }
        }
    }

    /// Stops the runs under way as the user's Stop would, and starts no more, for a host that stops with them: each is
    /// recorded stopped, by its own process when it has one.
    package func stopRuns() {
        isRetired = true
        stopEverything(.user)
        wake.yield()
    }

    /// Waits for the runs under way, for tests and whoever owns the copy.
    package func waitForRuns() async {
        while let task = active.values.lazy.compactMap(\.task).first {
            await task.value
        }
    }

    // MARK: - After a crash

    /// Follows the runs whose processes still go, and marks the other runs left `running` as failed and stops what
    /// they left; a process that isn't marked stays.
    package func recover() async {
        var stale: [AutomationRun] = []
        var claims: [AutomationRunClaim] = []
        for run in runs.running() where active[run.id] == nil {
            guard let processes = parts.runProcesses else {
                stale.append(run)
                continue
            }
            guard let claim = await processes.claim(run.id) else {
                await follow(run, of: processes)
                continue
            }
            // Its process may have settled it meanwhile, and gone.
            guard runs.find(run.id)?.status == .running else {
                claim.release()
                continue
            }
            stale.append(run)
            claims.append(claim)
        }
        let marks = Set(stale.map { $0.id.uuidString.lowercased() })
        if !marks.isEmpty {
            _ = await parts.leftBehind.stop(parts.allPIDs(), carrying: DrakkarEnvironment.automationRun, oneOf: marks)
        }
        let entries = await catalog.list()
        let reason =
            parts.runProcesses == nil
            ? "Drakkar's background program stopped during this run." : Self.processEndedReason
        for var run in stale {
            let now = parts.now()
            run.status = .failed
            run.finishedAt = now
            run.reason = reason
            run.summary = "failed"
            end.write(run)
            let automation = entries.first { $0.automation?.id == run.automationID }?.automation
            let item = end.failureItem(
                run: run,
                name: automation?.name ?? "Automation",
                projectPath: automation?.projectPath,
                reason: reason,
                lastOutput: nil
            )
            await publish([item])
        }
        // The files of the runs followed stay: their processes need them.
        let followed = Set(active.keys.map { $0.uuidString.lowercased() })
        cleaner.removeLeftovers(in: places.runFiles, olderThan: nil, keeping: followed)
        for claim in claims { claim.release() }
        parts.connections.removeLeftovers(olderThan: parts.now().addingTimeInterval(-Self.leftoverKeyAge))
        await tellOfLeftNotices()
    }

    /// Follows a run that goes in its own process to its end.
    private func follow(_ run: AutomationRun, of processes: any AutomationRunProcesses) async {
        // A run a retired copy's last tick started is the next daemon's to follow.
        guard !isRetired else { return }
        // Only what it needs as it goes: its own process settles it.
        let context =
            AutomationRunStart.read(places.runStart(of: run.id))
            ?? AutomationRunContext(run: run, slug: "", name: "", trigger: .runNow)
        active[run.id] = ActiveRun(context: context, hasOwnProcess: true)
        active[run.id]?.task = Task { await self.followToEnd(run.id, of: processes) }
        await news.running(run.id, true)
    }

    /// Waits for a run's process to end, then tells of what it left, or settles the run when the process could not.
    private func followToEnd(_ id: UUID, of processes: any AutomationRunProcesses) async {
        let claim = await processes.claimAtEnd(id)
        defer { claim.release() }
        // A copy that gave way leaves the end to the next one.
        guard !Task.isCancelled, let entry = active[id] else { return }
        if var run = runs.find(id), run.status == .running {
            let automation = await catalog.list().first { $0.automation?.id == run.automationID }?.automation
            var context = entry.context
            context.name = automation?.name ?? (context.name.isEmpty ? "Automation" : context.name)
            run.sessionID = run.sessionID ?? context.run.sessionID
            var outcome = AutomationRunOutcome()
            outcome.automation = automation
            outcome.end = .failed(reason: Self.processEndedReason)
            let items = await end.settle(context, run: run, outcome: outcome, stopCause: nil)
            end.removeFiles(of: id)
            await announce(items)
        }
        await tellOfLeftNotices()
        active[id] = nil
        await news.running(id, false)
        wake.yield()
    }

    /// Tells of the Inbox items the runs' processes left, once each: a run that ended while no scheduler ran is told
    /// of by the next.
    private func tellOfLeftNotices() async {
        for name in AutomationDisk.names(in: places.runNotices) where !name.hasPrefix(".") && name.hasSuffix(".json") {
            let file = places.runNotices.appending(path: name, directoryHint: .notDirectory)
            let notices = AutomationRunNotices.read(file)
            // Gone first: another copy that reads it meanwhile tells of the same once more, at most.
            try? FileManager.default.removeItem(at: file)
            guard let notices else { continue }
            await announce(notices.items.compactMap { inbox.item($0) })
        }
    }

    // MARK: - The tick

    /// One pass: requests first, then limits, then the schedule.
    package func tick() async {
        guard !isRetired else { return }
        ticks += 1
        await pass()
        ticks -= 1
        guard ticks == 0 else { return }
        let waiters = tickWaiters
        tickWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func pass() async {
        await handleRequests()
        stopOverdueRuns()
        guard !isDraining else { return }
        guard scheduleApplies() else { return }
        let clock = clock()
        for entry in await catalog.list() where entry.isEnabled {
            await consider(entry, clock: clock)
        }
    }

    /// The clock the schedules read now; the log tells once that a server has no Mac's clock yet.
    private func clock() -> any FiringZone {
        let kept = parts.readsMacClock ? modes.timeZone() : nil
        if parts.readsMacClock, kept == nil, !toldNoClock {
            toldNoClock = true
            parts.log.error("No Mac told its time zone yet: the schedules read this machine's own")
        }
        return Self.clock(readsMacClock: parts.readsMacClock, kept: kept, own: parts.timeZone)
    }

    /// The clock the schedules read: on a server the Mac's, as it last told; else, and until then, the machine's.
    ///
    /// - Parameters:
    ///   - readsMacClock: Whether the scheduler is a server's.
    ///   - kept: The Mac's clock the server keeps, `nil` before a Mac told it.
    ///   - own: The machine's own zone.
    /// - Returns: The clock.
    package static func clock(readsMacClock: Bool, kept: AutomationTimeZone?, own: TimeZone) -> any FiringZone {
        guard readsMacClock, let kept else { return own }
        return kept
    }

    /// `Off` runs nothing by a schedule; `While Drakkar is open` only while it is.
    private func scheduleApplies() -> Bool {
        switch modes.read() {
        case .always: true
        case .whileOpen: parts.appIsRunning()
        case .off: false
        }
    }

    private func consider(_ entry: AutomationEntry, clock: any FiringZone) async {
        guard let automation = entry.automation else { return }
        for waiting in entry.news { await tell(waiting, of: automation) }
        guard automation.schedule != .manual else { return }
        let now = parts.now()
        let firing: AutomationFiring
        do throws(AutomationStoreError) {
            let since = try await schedule.since(of: automation.id, now: now)
            firing = automation.firing(
                since: max(since, entry.enabledAt ?? since),
                now: now,
                calendar: parts.calendar,
                timeZone: clock
            )
        } catch {
            parts.log.error("The schedule's file failed", error: error)
            return
        }
        switch firing {
        case .wait:
            break
        case .missed(let moment):
            recordSkipped(automation, firing: moment)
            await saveMissed(of: automation.id, firing: moment)
        case .run(let moment):
            // Due until it ran: one that came during a run starts after it ends, if still within its limit.
            guard !isActive(automation.id), await !parts.connections.stands(automation) else { return }
            // A Mac in a dark wake sleeps again within a minute and its network goes with it: the run waits, due,
            // for the first tick of a full wake.
            guard parts.wake.isFullyAwake else { return }
            await fire(entry, automation, firing: moment)
        }
    }

    private func fire(_ entry: AutomationEntry, _ automation: Automation, firing: Date) async {
        switch entry.status {
        case .runnable:
            await start(entry, automation, trigger: .schedule(firing: firing))
        case .waitsForAllow:
            record(automation, status: .waitsForAllow, reason: "\(automation.name) changed and waits for Allow.")
            await saveMissed(of: automation.id, firing: firing)
        case .broken(let reason):
            // Settings › Automations says why; an Inbox record per firing would only repeat it.
            record(automation, status: .failed, reason: reason)
            await saveMissed(of: automation.id, firing: firing)
        }
    }

    private func isActive(_ automation: UUID) -> Bool {
        active.values.contains { $0.context.run.automationID == automation }
    }

    private func saveMissed(of id: UUID, firing: Date) async {
        do throws(AutomationStoreError) {
            try await schedule.recordMissed(of: id, firing: firing)
        } catch {
            parts.log.error("The schedule's file failed", error: error)
        }
    }

    private func recordSkipped(_ automation: Automation, firing: Date) {
        let text = firing.formatted(.iso8601)
        let limit = automation.missedWithinHours
        record(automation, status: .skipped, reason: "Missed at \(text), past its limit of \(limit) h.")
    }

    /// Adds a row to Runs for a firing that did not start anything.
    @discardableResult
    private func record(_ automation: Automation, status: AutomationRun.Status, reason: String) -> AutomationRun {
        let now = parts.now()
        var run = AutomationRun(
            id: UUID(),
            automationID: automation.id,
            agent: automation.agent,
            status: status,
            startedAt: now
        )
        run.finishedAt = now
        run.reason = reason
        write(run)
        return run
    }

    /// Tells once of what waits for the user, unless a window is there to tell it.
    private func tell(_ waiting: AutomationNews, of automation: Automation) async {
        guard places.changeNotices.read()[waiting.id] != waiting.version else { return }
        let title =
            switch waiting {
            case .changed: "\(automation.name) changed"
            case .asked(let asked):
                AgentRequestText(asked.isNew ? .add : .change, "automation")
                    .title(by: asked.author.agent, of: automation.name)
            }
        do throws(AutomationStoreError) {
            try places.changeNotices.update { $0[waiting.id] = waiting.version }
        } catch {
            parts.log.error("The notices' file failed", error: error)
            return
        }
        await news.post(
            HostNotice(
                at: Timestamp(parts.now()),
                kind: .approval,
                subject: HostNotice.subject(ofAutomation: automation.id),
                title: title,
                body: "It waits for Allow."
            )
        )
        guard !parts.appIsRunning() else { return }
        await parts.banners(
            AutomationBanner(
                category: .needsYou,
                title: title,
                body: "It waits for Allow.",
                notice: automation.id
            )
        )
    }

    // MARK: - Requests

    private func handleRequests() async {
        let waiting = requests.pending { $0.action.isForBackgroundProgram }
        // Stopping goes first, whatever the order they came in.
        handleStops(among: waiting)
        // A copy on its way out starts nothing: what starts waits for the next copy.
        guard !isDraining else { return }
        for request in waiting {
            switch request.action {
            case .runNow(let automationID):
                let age = parts.now().timeIntervalSince(request.createdAt)
                if age <= Self.requestLifetime {
                    await runNow(automationID, asked: request)
                } else {
                    requests.remove(request)
                }
            case .answer(let itemID, let label):
                // It stays on disk: this copy takes it when the run ends, or the next one does.
                guard !isSessionInUse(ofItem: itemID) else { continue }
                await answer(itemID, label: label, asked: request)
            case .adoptSchedule(let automationID, let lastRun, let since):
                // The times are in the schedule before the request goes: an export reads one or the other.
                let age = parts.now().timeIntervalSince(request.createdAt)
                if age <= Self.requestLifetime {
                    do throws(AutomationStoreError) {
                        try await schedule.adopt(automationID, lastRun: lastRun, since: since)
                    } catch {
                        parts.log.error("The schedule's file failed", error: error)
                    }
                }
                requests.remove(request)
            default:
                break
            }
        }
    }

    private func handleStops(among waiting: [AutomationRequest]) {
        for request in waiting {
            switch request.action {
            case .stopAll:
                stopEverything(.user)
                requests.remove(request)
            case .stop(let runID):
                if active[runID] != nil { stop(runID, .user) }
                requests.remove(request)
            default:
                break
            }
        }
    }

    /// Starts a run the user asked for with `request`, which goes once this copy takes it.
    private func runNow(_ id: UUID, asked request: AutomationRequest) async {
        let entry = await catalog.list().first { $0.automation?.id == id }
        // Re-check after await: a copy that began to go away meanwhile leaves the request to the next one.
        guard !isRetired, !isDraining else { return }
        // Taken once: no await from here to the start, so the start does not refuse it on the way out.
        guard requests.remove(request), !isActive(id), let entry, let automation = entry.automation else { return }
        guard case .runnable = entry.status else {
            parts.log.info("A Run now of an automation that may not run was refused")
            return
        }
        await start(entry, automation, trigger: .runNow)
    }

    /// Returns whether a run of this copy holds the session behind a question: a second agent would write to it too.
    ///
    /// Another run of the automation has a session of its own, and an answer goes beside it.
    private func isSessionInUse(ofItem id: UUID) -> Bool {
        guard let item = inbox.item(id) else { return false }
        let session = item.sessionID ?? item.runID.flatMap { runs.find($0)?.sessionID }
        return active.values.contains { entry in
            // A run's own process writes its session on its record.
            let run = entry.hasOwnProcess ? runs.find(entry.context.run.id) ?? entry.context.run : entry.context.run
            return run.id == item.runID || (run.sessionID != nil && run.sessionID == session)
        }
    }

    /// Resumes the session behind a question, after the same checks as any run.
    ///
    /// The request `asked` goes once the session resumes or the answer is refused: a copy on its way out leaves it, with
    /// the answer already on the question, to the next one.
    private func answer(_ itemID: UUID, label: String, asked request: AutomationRequest) async {
        // The same answer on it is one a copy that went away wrote before it could resume the session.
        guard let item = inbox.item(itemID), case .question(let options, let given) = item.kind,
            given ?? label == label, let option = options.first(where: { $0.label == label })
        else {
            requests.remove(request)
            parts.log.info("An answer that fits no open question was refused")
            return
        }
        let session = item.sessionID ?? item.runID.flatMap { runs.find($0)?.sessionID }
        let entry = await catalog.list().first { $0.automation?.id == item.automationID }
        guard !isRetired, !isDraining else { return }
        guard let session, let entry, let automation = entry.automation else {
            requests.remove(request)
            parts.log.info("An answer whose session or automation is gone was refused")
            return
        }
        switch entry.status {
        case .runnable:
            break
        case .waitsForAllow:
            requests.remove(request)
            record(
                automation,
                status: .waitsForAllow,
                reason: "Your answer did not reach the agent: \(automation.name) changed and waits for Allow."
            )
            return
        case .broken(let reason):
            requests.remove(request)
            record(automation, status: .failed, reason: reason)
            return
        }
        do throws(AutomationStoreError) {
            try await inbox.update(itemID) { $0.kind = .question(options: options, answer: label) }
        } catch {
            requests.remove(request)
            parts.log.error("An answer was not saved", error: error)
            return
        }
        await news.dismiss(HostNotice.subject(ofInboxItem: itemID))
        // Re-check after await: a copy that began to go away meanwhile leaves the request to the next one.
        guard !isRetired, !isDraining else { return }
        // Taken once: no await from here to the start, so the start does not refuse it on the way out.
        guard requests.remove(request) else { return }
        let prompt = "The user answered your question \"\(item.title)\": \(option.label). \(option.outcome)"
        await start(entry, automation.continued(by: item.agent), trigger: .resume(sessionID: session, prompt: prompt))
    }

    // MARK: - Starting and stopping

    private func start(_ entry: AutomationEntry, _ automation: Automation, trigger: AutomationRunTrigger) async {
        // The tick may have waited while the copy retired or began to drain: what starts is the next copy's.
        guard !isRetired, !isDraining else {
            parts.log.info("A run was left to the next copy: this one is on its way out")
            return
        }
        let now = parts.now()
        var run = AutomationRun(
            id: UUID(),
            automationID: automation.id,
            agent: automation.agent,
            status: .running,
            startedAt: now
        )
        if case .resume(let session, _) = trigger { run.sessionID = session }
        do throws(AutomationStoreError) {
            // Before the record: whoever sees the run follows this file at once, and it may print nothing for long.
            try runs.createOutput(of: run)
            try runs.write(run)
        } catch {
            parts.log.error("A run's record was not written", error: error)
            return
        }
        if case .resume = trigger {
            // An answer is not a start of the schedule's: the firing it counts from stays.
        } else {
            do throws(AutomationStoreError) {
                try await schedule.recordRun(of: automation.id, at: now)
            } catch {
                // Not started: without the record the same firing would start again at every tick.
                parts.log.error("The schedule's file failed", error: error)
                await settleHere(
                    AutomationRunContext(run: run, slug: entry.slug, name: automation.name, trigger: trigger),
                    outcome: failed(ErrorText.of(error), automation)
                )
                return
            }
        }
        let context = AutomationRunContext(
            run: run,
            slug: entry.slug,
            name: automation.name,
            trigger: trigger,
            previousRun: entry.lastRun
        )
        if let processes = parts.runProcesses {
            await startProcess(of: context, automation, processes)
            return
        }
        let budget = AutomationRunBudget(of: run, now: parts.now(), awake: parts.awake)
        active[run.id] = ActiveRun(context: context, budget: budget)
        let steps = steps
        let id = run.id
        active[run.id]?.task = Task {
            let outcome = await steps.perform(context, budget: budget) { session in
                await self.sessionStarted(session, of: id)
            }
            await self.runEnded(id, outcome: outcome)
        }
        await news.running(id, true)
    }

    /// Starts a run's own process and follows it; a run whose process does not start fails here.
    private func startProcess(
        of context: AutomationRunContext,
        _ automation: Automation,
        _ processes: any AutomationRunProcesses
    ) async {
        let id = context.run.id
        try? FileManager.default.createDirectory(at: places.runFiles(of: id), withIntermediateDirectories: true)
        do throws(AutomationStoreError) {
            try AutomationRunStart.write(context, to: places.runStart(of: id))
        } catch {
            await settleHere(context, outcome: failed(ErrorText.of(error), automation))
            return
        }
        do throws(AutomationRunStartFailure) {
            try await processes.start(id)
        } catch {
            parts.log.error("A run's process did not start", error: error)
            let reason = "Drakkar couldn't start this run: \(ErrorText.of(error))"
            await settleHere(context, outcome: failed(reason, automation))
            return
        }
        await follow(context.run, of: processes)
    }

    private func failed(_ reason: String, _ automation: Automation) -> AutomationRunOutcome {
        var outcome = AutomationRunOutcome()
        outcome.automation = automation
        outcome.end = .failed(reason: reason)
        return outcome
    }

    private func sessionStarted(_ session: String, of id: UUID) {
        guard var run = active[id]?.context.run else { return }
        run.sessionID = session
        active[id]?.context.run = run
        write(run)
    }

    private func stop(_ id: UUID, _ cause: AutomationRunStopCause) {
        guard let entry = active[id], entry.stopCause == nil else { return }
        active[id]?.stopCause = cause
        if entry.hasOwnProcess {
            // Its process records why: the user's Stop is the only one a scheduler sends it.
            parts.runProcesses?.stop(id)
        } else {
            entry.task?.cancel()
        }
    }

    private func stopEverything(_ cause: AutomationRunStopCause) {
        for id in active.keys { stop(id, cause) }
    }

    /// Stops the runs of this process at their limit, in awake time; a run's own process keeps its limit itself.
    private func stopOverdueRuns() {
        for (id, entry) in active {
            guard let budget = entry.budget, budget.remaining <= .zero else { continue }
            stop(id, .timeout)
        }
    }

    // MARK: - The end of a run

    private func runEnded(_ id: UUID, outcome: AutomationRunOutcome) async {
        guard let entry = active[id] else { return }
        await settleHere(entry.context, outcome: outcome, stopCause: entry.stopCause)
        active[id] = nil
        await news.running(id, false)
        wake.yield()
    }

    /// Settles a run of this process and tells of what it left.
    private func settleHere(
        _ context: AutomationRunContext,
        outcome: AutomationRunOutcome,
        stopCause: AutomationRunStopCause? = nil
    ) async {
        let run = active[context.run.id]?.context.run ?? context.run
        let items = await end.settle(context, run: run, outcome: outcome, stopCause: stopCause)
        end.removeFiles(of: context.run.id)
        await announce(items)
    }

    /// Archives once what the rule of a good run would have archived before there was one, then leaves its mark.
    ///
    /// The mark stays unwritten while any item fails to be written, so the next copy tries again.
    func sweepStaleFailures() async {
        let marker = places.staleFailuresSwept
        guard !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return }
        var isClean = true
        for entry in await catalog.list() {
            guard let id = entry.automation?.id,
                let last = runs.runs(of: id).first(where: { $0.status == .done || $0.status == .nothingToDo })
            else { continue }
            if await !end.archiveFailures(of: id, before: last.startedAt) { isClean = false }
        }
        guard isClean else { return }
        do throws(AutomationStoreError) {
            try AutomationDisk.write(Data(), to: marker, mode: 0o600)
        } catch {
            parts.log.error("The sweep's mark was not written", error: error)
        }
    }

    /// Writes items and tells of them.
    private func publish(_ items: [InboxItem]) async {
        await announce(await end.write(items))
    }

    /// Tells of written items: the journal of notices always, a banner unless a window is there to do that.
    private func announce(_ items: [InboxItem]) async {
        let isAppRunning = parts.appIsRunning()
        for item in items {
            var category = AutomationBanner.Category.finished
            var body = item.title
            switch item.kind {
            case .question: category = .needsYou
            case .failure(let reason, _, _): body = reason
            case .report, .digest, .started: break
            }
            body = PlainMarkdown.text(body)
            await news.post(
                HostNotice(
                    at: Timestamp(parts.now()),
                    kind: .automation,
                    subject: HostNotice.subject(ofInboxItem: item.id),
                    folder: item.projectPath,
                    title: item.automationName,
                    body: body,
                    inboxItem: item.id
                )
            )
            guard !isAppRunning else { continue }
            await parts.banners(
                AutomationBanner(category: category, title: item.automationName, body: body, notice: item.id)
            )
        }
    }

    private func write(_ run: AutomationRun) {
        end.write(run)
    }
}
