import DrakkarCore
import DrakkarModel
import Foundation
import os

private let runnerLog = Logger(subsystem: "dev.drakkar", category: "automations")

/// What the background program works with; the composition root and tests fill it in.
package struct AutomationRunnerServices: Sendable {
    package var folder: AppSupportFolder
    package var catalog: any AutomationCatalog
    package var schedule: any AutomationScheduleStore
    package var adapters: AgentAdapterSet
    package var connections: ConnectionsConfig
    package var processes: any ProcessRunner
    package var banners: any AutomationBanners
    package var sleepGuard: any SleepGuard
    package var leftBehind: any LeftBehindProcesses
    /// Every process of this Mac, to look for what a crashed copy left.
    package var allPIDs: @Sendable () -> Set<Int32>
    /// The user's environment, read only when there is something to run; `nil` when the shell gave none.
    package var resolveEnvironment: @Sendable () async -> [String: String]?
    /// Whether the app holds this data folder, by a read that never claims it.
    package var appIsRunning: @Sendable () -> Bool
    /// The settings on disk, read afresh.
    package var settings: @Sendable () async -> Settings
    package var now: @Sendable () -> Date
    /// The path of Drakkar's own binary, which the agent's subcommands start from.
    package var program: String
    package var calendar: Calendar
    package var timeZone: TimeZone

    package init(
        folder: AppSupportFolder,
        catalog: any AutomationCatalog,
        schedule: any AutomationScheduleStore,
        adapters: AgentAdapterSet,
        connections: ConnectionsConfig,
        processes: any ProcessRunner,
        banners: any AutomationBanners,
        sleepGuard: any SleepGuard,
        leftBehind: any LeftBehindProcesses,
        allPIDs: @escaping @Sendable () -> Set<Int32>,
        resolveEnvironment: @escaping @Sendable () async -> [String: String]?,
        appIsRunning: @escaping @Sendable () -> Bool,
        settings: @escaping @Sendable () async -> Settings,
        now: @escaping @Sendable () -> Date = { Date() },
        program: String,
        calendar: Calendar = Calendar(identifier: .gregorian),
        timeZone: TimeZone = .current
    ) {
        self.folder = folder
        self.catalog = catalog
        self.schedule = schedule
        self.adapters = adapters
        self.connections = connections
        self.processes = processes
        self.banners = banners
        self.sleepGuard = sleepGuard
        self.leftBehind = leftBehind
        self.allPIDs = allPIDs
        self.resolveEnvironment = resolveEnvironment
        self.appIsRunning = appIsRunning
        self.settings = settings
        self.now = now
        self.program = program
        self.calendar = calendar
        self.timeZone = timeZone
    }
}

extension AutomationRunnerServices {
    /// Reads the user's environment the way the app does, into a value: nothing is set on this process, whose
    /// children are already running.
    ///
    /// - Parameters:
    ///   - runner: Runs the shell.
    ///   - environment: This process's environment.
    /// - Returns: What ``resolveEnvironment`` calls.
    package static func shellEnvironment(
        runner: any ProcessRunner,
        environment: [String: String]
    ) -> @Sendable () async -> [String: String]? {
        {
            let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
            guard let variables = await ShellEnvironment.resolve(runner: runner, shell: shell) else { return nil }
            return ShellEnvironment.merged(app: SessionEnvironment.cleaned(environment), shell: variables)
        }
    }
}

/// The background program's work: the tick, the requests, the runs and everything they leave.
///
/// One copy lives per data folder (``AutomationBackgroundLock``), and it lives only while something runs.
package actor AutomationRunner {
    /// The longest a run may take, its steps together.
    package static let runLimit = Duration.seconds(3600)
    /// How often the schedule is read while something runs.
    package static let tickInterval = Duration.seconds(60)
    /// A `Run now` this old is not acted on: the moment it was meant for has passed.
    private static let requestLifetime: TimeInterval = 3600
    /// Longer than a call to a server may take.
    private static let leftoverKeyAge: TimeInterval = 3600
    private static let watchLatency = Duration.seconds(1)

    /// Why a run's task was cancelled.
    private enum StopCause: Sendable {
        case user
        case timeout
        case shutdown
    }

    private struct ActiveRun {
        var context: AutomationRunContext
        var task: Task<Void, Never>?
        var stopCause: StopCause?
    }

    private let services: AutomationRunnerServices
    private let places: AutomationPlaces
    private let runs: AutomationRunStore
    private let inbox: InboxFolder
    private let requests: AutomationRequestFolder
    private let cleaner: AutomationStorageCleaner
    private let modes: AutomationModeStore
    private let steps: AutomationRunSteps
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation
    private var active: [UUID: ActiveRun] = [:]
    private var isDraining = false

    /// Creates the runner; nothing runs until asked.
    package init(services: AutomationRunnerServices) {
        self.services = services
        places = AutomationPlaces(folder: services.folder)
        runs = AutomationRunStore(folder: services.folder)
        inbox = InboxFolder(folder: services.folder)
        requests = AutomationRequestFolder(folder: services.folder)
        cleaner = AutomationStorageCleaner(runs: runs, inbox: inbox)
        modes = AutomationModeStore(folder: services.folder)
        steps = AutomationRunSteps(services: services, places: places, runs: runs, inbox: inbox)
        (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    }

    /// The runs of this copy.
    package var activeRunIDs: Set<UUID> {
        Set(active.keys)
    }

    // MARK: - The copy's life

    /// Lives until nothing runs: picks up what a crashed copy left and sweeps stale failures once, then ticks.
    ///
    /// - Parameters:
    ///   - watcher: Watches the folder of requests.
    ///   - interval: How often the schedule is read while something runs.
    /// - Returns: The exit status: 0 when nothing is left to do.
    package func serve(watcher: any FileWatcher, interval: Duration = AutomationRunner.tickInterval) async -> Int32 {
        await recover()
        await sweepStaleFailures()
        try? FileManager.default.createDirectory(at: requests.url, withIntermediateDirectories: true)
        let timer = Task { [wake] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                wake.yield()
            }
        }
        let events = watcher.changes(under: requests.url, latency: Self.watchLatency)
        let watch = Task { [wake] in
            for await _ in events { wake.yield() }
        }
        defer {
            timer.cancel()
            watch.cancel()
        }
        var reader = wakes.makeAsyncIterator()
        while true {
            await tick()
            if active.isEmpty, isDraining || !hasWaitingRequest() { return 0 }
            _ = await reader.next(isolation: self)
        }
    }

    private func hasWaitingRequest() -> Bool {
        requests.pending().contains { $0.action.isForBackgroundProgram }
    }

    /// Acts on SIGTERM by the mode: launchd sends it for `bootout`, a logout and a shutdown alike.
    ///
    /// While Drakkar is open the running ones finish, as the app quit or the user only changed the mode; `Off`
    /// wants them stopped, and at a logout or shutdown nothing else would stop them cleanly in time.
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

    /// Waits for the runs under way, for tests and whoever owns the copy.
    package func waitForRuns() async {
        while let task = active.values.lazy.compactMap(\.task).first {
            await task.value
        }
    }

    // MARK: - After a crash

    /// Marks runs left `running` as failed and stops their processes; a process that isn't marked stays.
    package func recover() async {
        let stale = runs.running().filter { active[$0.id] == nil }
        let marks = Set(stale.map { $0.id.uuidString.lowercased() })
        if !marks.isEmpty {
            _ = await services.leftBehind.stop(
                services.allPIDs(),
                carrying: DrakkarEnvironment.automationRun,
                oneOf: marks
            )
        }
        let entries = await services.catalog.list()
        for var run in stale {
            let now = services.now()
            let reason = "Drakkar's background program stopped during this run."
            run.status = .failed
            run.finishedAt = now
            run.reason = reason
            run.summary = "failed"
            write(run)
            let automation = entries.first { $0.automation?.id == run.automationID }?.automation
            let item = failureItem(
                run: run,
                name: automation?.name ?? "Automation",
                projectPath: automation?.projectPath,
                reason: reason,
                lastOutput: nil
            )
            await publish([item])
        }
        cleaner.removeLeftovers(in: places.runFiles, olderThan: nil)
        cleaner.removeLeftovers(
            in: SSHConnectionRunner.keysFolder(in: places),
            olderThan: services.now().addingTimeInterval(-Self.leftoverKeyAge)
        )
    }

    // MARK: - The tick

    /// One pass: requests first, then limits, then the schedule.
    package func tick() async {
        await handleRequests()
        stopOverdueRuns()
        guard !isDraining else { return }
        guard await scheduleApplies() else { return }
        for entry in await services.catalog.list() where entry.isEnabled {
            await consider(entry)
        }
    }

    /// `Off` runs nothing by a schedule; `While Drakkar is open` only while it is.
    private func scheduleApplies() async -> Bool {
        switch modes.read() {
        case .always: true
        case .whileOpen: services.appIsRunning()
        case .off: false
        }
    }

    private func consider(_ entry: AutomationEntry) async {
        guard let automation = entry.automation else { return }
        if case .waitsForAllow(let request) = entry.status {
            await tellOfChange(automation, hash: request.hash)
        }
        guard automation.schedule != .manual else { return }
        let now = services.now()
        let firing: AutomationFiring
        do throws(AutomationStoreError) {
            let since = try await services.schedule.since(of: automation.id, now: now)
            firing = automation.firing(
                since: max(since, entry.enabledAt ?? since),
                now: now,
                calendar: services.calendar,
                timeZone: services.timeZone
            )
        } catch {
            runnerLog.error("The schedule's file failed: \(String(describing: error), privacy: .private)")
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
            guard !isActive(automation.id), await !standsWithoutConnection(automation) else { return }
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

    /// Returns whether an automation stands because its connection was deleted or bound to another project.
    ///
    /// Settings › Automations says why, so its firings skip without a record each. Undo or a change of its tools lets
    /// it go on.
    private func standsWithoutConnection(_ automation: Automation) async -> Bool {
        let snapshot = await services.connections.snapshot()
        if snapshot.missingConnection(ofTools: automation.tools) != nil { return true }
        let unreachable = snapshot.unreachable(
            tools: automation.tools,
            secretFrom: automation.secretFrom,
            projectPath: automation.projectPath
        )
        if unreachable != nil { return true }
        return automation.secretFrom.map { snapshot.entry(named: $0) == nil } ?? false
    }

    private func isActive(_ automation: UUID) -> Bool {
        active.values.contains { $0.context.run.automationID == automation }
    }

    private func saveMissed(of id: UUID, firing: Date) async {
        do throws(AutomationStoreError) {
            try await services.schedule.recordMissed(of: id, firing: firing)
        } catch {
            runnerLog.error("The schedule's file failed: \(String(describing: error), privacy: .private)")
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
        let now = services.now()
        var run = AutomationRun(id: UUID(), automationID: automation.id, status: status, startedAt: now)
        run.finishedAt = now
        run.reason = reason
        write(run)
        return run
    }

    /// Tells once of each changed version, unless the app is there to tell it.
    private func tellOfChange(_ automation: Automation, hash: String) async {
        guard places.changeNotices.read()[automation.id] != hash else { return }
        do throws(PersistenceError) {
            try places.changeNotices.update { $0[automation.id] = hash }
        } catch {
            runnerLog.error("The notices' file failed: \(ErrorKind.of(error), privacy: .public)")
            return
        }
        guard !services.appIsRunning() else { return }
        await post(
            BannerNotification(
                category: .needsYou,
                title: "\(automation.name) changed",
                body: "It waits for Allow.",
                notice: automation.id
            )
        )
    }

    // MARK: - Requests

    private func handleRequests() async {
        let waiting = requests.pending().filter { $0.action.isForBackgroundProgram }
        // Stopping goes first, whatever the order they came in.
        handleStops(among: waiting)
        // A copy on its way out starts nothing: what starts waits for the next copy.
        guard !isDraining else { return }
        for request in waiting {
            switch request.action {
            case .runNow(let automationID):
                requests.remove(request)
                let age = services.now().timeIntervalSince(request.createdAt)
                if age <= Self.requestLifetime { await runNow(automationID) }
            case .answer(let itemID, let label):
                // It stays on disk: this copy takes it when the run ends, or the next one does.
                guard !isSessionInUse(ofItem: itemID) else { continue }
                requests.remove(request)
                await answer(itemID, label: label)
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

    private func runNow(_ id: UUID) async {
        guard !isActive(id), let entry = await services.catalog.list().first(where: { $0.automation?.id == id }),
            let automation = entry.automation
        else { return }
        guard case .runnable = entry.status else {
            runnerLog.notice("A Run now of an automation that may not run was refused")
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
            let run = entry.context.run
            return run.id == item.runID || (run.sessionID != nil && run.sessionID == session)
        }
    }

    /// Resumes the session behind a question, after the same checks as any run.
    private func answer(_ itemID: UUID, label: String) async {
        guard let item = inbox.item(itemID), case .question(let options, nil) = item.kind,
            let option = options.first(where: { $0.label == label })
        else {
            runnerLog.notice("An answer that fits no open question was refused")
            return
        }
        let session = item.sessionID ?? item.runID.flatMap { runs.find($0)?.sessionID }
        let entry = await services.catalog.list().first { $0.automation?.id == item.automationID }
        guard let session, let entry, let automation = entry.automation else {
            runnerLog.notice("An answer whose session or automation is gone was refused")
            return
        }
        switch entry.status {
        case .runnable:
            break
        case .waitsForAllow:
            record(
                automation,
                status: .waitsForAllow,
                reason: "Your answer did not reach the agent: \(automation.name) changed and waits for Allow."
            )
            return
        case .broken(let reason):
            record(automation, status: .failed, reason: reason)
            return
        }
        do throws(PersistenceError) {
            try await inbox.update(itemID) { $0.kind = .question(options: options, answer: label) }
        } catch {
            runnerLog.error("An answer was not saved: \(ErrorKind.of(error), privacy: .public)")
            return
        }
        let prompt = "The user answered your question \"\(item.title)\": \(option.label). \(option.outcome)"
        await start(entry, automation, trigger: .resume(sessionID: session, prompt: prompt))
    }

    // MARK: - Starting and stopping

    private func start(_ entry: AutomationEntry, _ automation: Automation, trigger: AutomationRunTrigger) async {
        let now = services.now()
        var run = AutomationRun(id: UUID(), automationID: automation.id, status: .running, startedAt: now)
        if case .resume(let session, _) = trigger { run.sessionID = session }
        do throws(PersistenceError) {
            // Before the record: whoever sees the run follows this file at once, and it may print nothing for long.
            try runs.createOutput(of: run)
            try runs.write(run)
        } catch {
            runnerLog.error("A run's record was not written: \(ErrorKind.of(error), privacy: .public)")
            return
        }
        if case .resume = trigger {
            // An answer is not a start of the schedule's: the firing it counts from stays.
        } else {
            do throws(AutomationStoreError) {
                try await services.schedule.recordRun(of: automation.id, at: now)
            } catch {
                // Not started: without the record the same firing would start again at every tick.
                runnerLog.error("The schedule's file failed: \(String(describing: error), privacy: .private)")
                await finish(
                    AutomationRunContext(run: run, slug: entry.slug, name: automation.name, trigger: trigger),
                    outcome: failedToRecord(error, automation),
                    stopCause: nil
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
        active[run.id] = ActiveRun(context: context)
        let steps = steps
        let id = run.id
        active[run.id]?.task = Task {
            let outcome = await steps.perform(context) { session in
                await self.sessionStarted(session, of: id)
            }
            await self.runEnded(id, outcome: outcome)
        }
        await updateSleepGuard()
    }

    private func failedToRecord(_ error: AutomationStoreError, _ automation: Automation) -> AutomationRunOutcome {
        var outcome = AutomationRunOutcome()
        outcome.automation = automation
        outcome.end = .failed(reason: error.description)
        return outcome
    }

    private func sessionStarted(_ session: String, of id: UUID) {
        guard var run = active[id]?.context.run else { return }
        run.sessionID = session
        active[id]?.context.run = run
        write(run)
    }

    private func stop(_ id: UUID, _ cause: StopCause) {
        guard active[id]?.stopCause == nil else { return }
        active[id]?.stopCause = cause
        active[id]?.task?.cancel()
    }

    private func stopEverything(_ cause: StopCause) {
        for id in active.keys { stop(id, cause) }
    }

    private func stopOverdueRuns() {
        let now = services.now()
        let limit = TimeInterval(Self.runLimit.components.seconds)
        for (id, entry) in active where now.timeIntervalSince(entry.context.run.startedAt) >= limit {
            stop(id, .timeout)
        }
    }

    private func updateSleepGuard() async {
        let keepsAwake = await services.settings().keepAwakeWhileWorking
        if !active.isEmpty, keepsAwake {
            services.sleepGuard.hold()
        } else {
            services.sleepGuard.release()
        }
    }

    // MARK: - The end of a run

    private func runEnded(_ id: UUID, outcome: AutomationRunOutcome) async {
        guard let entry = active[id] else { return }
        await finish(entry.context, outcome: outcome, stopCause: entry.stopCause)
        active[id] = nil
        await updateSleepGuard()
        wake.yield()
    }

    private func finish(
        _ context: AutomationRunContext,
        outcome: AutomationRunOutcome,
        stopCause: StopCause?
    ) async {
        var run = active[context.run.id]?.context.run ?? context.run
        let now = services.now()
        run.finishedAt = now
        run.tokens = outcome.tokens
        run.isError = outcome.isError
        run.permissionDenials = outcome.deniedTools
        run.sessionID = outcome.sessionID ?? run.sessionID

        var end = outcome.end
        if case .cancelled = end {
            switch stopCause {
            case .user, nil: end = .cancelled
            case .timeout: end = .failed(reason: AutomationRunSteps.timeoutReason, code: RunFailureCode.timeout)
            case .shutdown: end = .failed(reason: "The Mac logged out or shut down during this run.")
            }
        }
        await stopWhatItLeft(run, end: end)

        let automation = outcome.automation
        let duration = now.timeIntervalSince(run.startedAt)
        let tail = outcome.outputTail.isEmpty ? nil : outcome.outputTail.lossyUTF8
        var published: [InboxItem] = []
        switch end {
        case .cancelled:
            run.status = .stopped
            run.reason = "You stopped it."
            run.summary = "stopped"
        case .waitsForAllow(let reason):
            run.status = .waitsForAllow
            run.reason = reason
            run.summary = "waits for Allow"
            published = inbox.all().filter { $0.runID == run.id }
        case .failed(let reason, let code):
            run.status = .failed
            run.reason = reason
            run.summary = "failed"
            published =
                [
                    failureItem(
                        run: run,
                        name: context.name,
                        projectPath: automation?.projectPath,
                        reason: reason,
                        lastOutput: tail,
                        errorCode: code
                    )
                ] + inbox.all().filter { $0.runID == run.id }
        case .nothingToDo, .done:
            let result = settleResult(context, run: run, end: end, outcome: outcome)
            run.status = end == .nothingToDo ? .nothingToDo : .done
            run.summary = result.summary
            published = result.items
        }
        // Numbers of the run go on items the agent wrote while it ran, as well as on Drakkar's own.
        published = completed(published, run: run, duration: duration, outcome: outcome)
        write(run)
        await publish(published)
        if run.status == .done || run.status == .nothingToDo {
            await archiveFailures(of: run.automationID, before: run.startedAt)
        }
        await prune(run, context: context, outcome: outcome)
    }

    /// Moves an automation's run failures from before a moment to Archive, quietly: a run that went well since has
    /// answered them.
    ///
    /// - Returns: False when an item was not written.
    @discardableResult
    private func archiveFailures(of automation: UUID, before moment: Date) async -> Bool {
        let stale = inbox.all().filter {
            $0.automationID == automation && $0.archivedAt == nil && $0.isRunFailure && $0.createdAt < moment
        }
        let now = services.now()
        var isWritten = true
        for item in stale {
            do throws(PersistenceError) {
                try await inbox.update(item.id) { stored in
                    if stored.archivedAt == nil { stored.archivedAt = now }
                }
            } catch {
                runnerLog.error("A stale failure was not archived: \(ErrorKind.of(error), privacy: .public)")
                isWritten = false
            }
        }
        return isWritten
    }

    /// Archives once what the rule of a good run would have archived before there was one, then leaves its mark.
    ///
    /// The mark stays unwritten while any item fails to be written, so the next copy tries again.
    func sweepStaleFailures() async {
        let marker = places.staleFailuresSwept
        guard !FileManager.default.fileExists(atPath: marker.path(percentEncoded: false)) else { return }
        var isClean = true
        for entry in await services.catalog.list() {
            guard let id = entry.automation?.id,
                let last = runs.runs(of: id).first(where: { $0.status == .done || $0.status == .nothingToDo })
            else { continue }
            if await !archiveFailures(of: id, before: last.startedAt) { isClean = false }
        }
        guard isClean else { return }
        do throws(PersistenceError) {
            try JSONFile.write(Data(), to: marker, permissions: 0o600)
        } catch {
            runnerLog.error("The sweep's mark was not written: \(ErrorKind.of(error), privacy: .public)")
        }
    }

    /// Decides what a run that went well leaves in the Inbox, by its automation's rule.
    private func settleResult(
        _ context: AutomationRunContext,
        run: AutomationRun,
        end: AutomationRunOutcome.End,
        outcome: AutomationRunOutcome
    ) -> (items: [InboxItem], summary: String) {
        let automation = outcome.automation
        let reported = runs.wasReported(run)
        let rule = automation?.showInInbox ?? .whenSomethingToDo
        let written = inbox.all().filter { $0.runID == run.id }
        if let last = written.last {
            if case .question = last.kind { return (written, "question in Inbox") }
            if case .digest = last.kind { return (written, "digest in Inbox") }
            return (written, "report in Inbox")
        }
        if reported { return ([], "report in Runs") }
        let emptySummary = end == .nothingToDo ? "nothing to do" : "text only"
        guard rule.showsResult(failed: false, agentReported: false) else { return ([], emptySummary) }
        let body =
            end == .nothingToDo
            ? "Run first printed nothing, so the agent did not start."
            : outcome.lastText ?? ""
        let item = InboxItem(
            id: UUID(),
            automationID: run.automationID,
            automationName: context.name,
            projectPath: automation?.projectPath,
            runID: run.id,
            createdAt: run.finishedAt ?? run.startedAt,
            title: context.name,
            body: body,
            kind: .digest
        )
        return ([item], end == .nothingToDo ? "nothing to do" : "digest in Inbox")
    }

    /// Fills in what only the end of the run knows, on items written earlier by the agent too.
    private func completed(
        _ items: [InboxItem],
        run: AutomationRun,
        duration: Double,
        outcome: AutomationRunOutcome
    ) -> [InboxItem] {
        let denied = outcome.deniedTools
        let tokens = outcome.tokens
        let session = run.sessionID
        return items.map { item in
            var item = item
            item.sessionID = item.sessionID ?? session
            item.deniedTools = denied
            item.durationSeconds = duration
            item.tokens = tokens
            return item
        }
    }

    /// Writes items and tells of them, unless the app is there to do that.
    private func publish(_ items: [InboxItem]) async {
        let isAppRunning = services.appIsRunning()
        for item in items {
            do throws(PersistenceError) {
                if inbox.item(item.id) != nil {
                    let filled = item
                    try await inbox.update(item.id) { stored in
                        stored.sessionID = filled.sessionID
                        stored.deniedTools = filled.deniedTools
                        stored.durationSeconds = filled.durationSeconds
                        stored.tokens = filled.tokens
                    }
                } else {
                    try inbox.write(item)
                }
            } catch {
                runnerLog.error("An Inbox item was not written: \(ErrorKind.of(error), privacy: .public)")
                continue
            }
            guard !isAppRunning else { continue }
            var category = NoticeCategory.finished
            var body = item.title
            switch item.kind {
            case .question: category = .needsYou
            case .failure(let reason, _, _): body = reason
            case .report, .digest, .started: break
            }
            await post(BannerNotification(category: category, title: item.automationName, body: body, notice: item.id))
        }
    }

    private func post(_ banner: BannerNotification) async {
        let choice = await services.settings().notifications[banner.category]
        guard choice.macOS else { return }
        var banner = banner
        banner.sound = choice.sound
        await services.banners.post(banner)
    }

    private func failureItem(
        run: AutomationRun,
        name: String,
        projectPath: String?,
        reason: String,
        lastOutput: String?,
        errorCode: String? = nil
    ) -> InboxItem {
        InboxItem(
            id: UUID(),
            automationID: run.automationID,
            automationName: name,
            projectPath: projectPath,
            runID: run.id,
            sessionID: run.sessionID,
            createdAt: run.finishedAt ?? run.startedAt,
            title: "Run failed",
            kind: .failure(reason: reason, lastOutput: lastOutput, errorCode: errorCode)
        )
    }

    private func stopWhatItLeft(_ run: AutomationRun, end: AutomationRunOutcome.End) async {
        switch end {
        case .cancelled, .failed:
            _ = await services.leftBehind.stop(
                services.allPIDs(),
                carrying: DrakkarEnvironment.automationRun,
                oneOf: [run.id.uuidString.lowercased()]
            )
        case .done, .nothingToDo, .waitsForAllow:
            break
        }
    }

    private func prune(_ run: AutomationRun, context: AutomationRunContext, outcome: AutomationRunOutcome) async {
        let gone = cleaner.prune(run.automationID)
        guard !gone.isEmpty else { return }
        let adapter = services.adapters[outcome.automation?.agent ?? .defaultAgent]
        let environment = outcome.environment ?? ProcessInfo.processInfo.environment
        for session in gone {
            await adapter?.removeHeadlessSession(
                session,
                ranIn: places.automation(context.slug),
                environment: environment
            )
        }
    }

    private func write(_ run: AutomationRun) {
        do throws(PersistenceError) {
            try runs.write(run)
        } catch {
            runnerLog.error("A run's record was not written: \(ErrorKind.of(error), privacy: .public)")
        }
    }
}

/// The background program as launchd or the app starts it: `schedule:run`.
package enum AutomationBackgroundProgram {
    /// Runs one copy to its end, or leaves at once when another copy lives.
    ///
    /// launchd sends SIGTERM for a `bootout`, and a process that does not take it dies with its group.
    ///
    /// - Parameters:
    ///   - services: What it works with.
    ///   - watcher: Watches the folder of requests.
    /// - Returns: The exit status.
    package static func run(services: AutomationRunnerServices, watcher: any FileWatcher) async -> Int32 {
        let lock: AutomationBackgroundLock?
        do throws(InstanceError) {
            lock = try AutomationBackgroundLock.claim(services.folder)
        } catch {
            runnerLog.error("The background lock failed: \(String(describing: error), privacy: .private)")
            return 1
        }
        guard let lock else { return 0 }
        let runner = AutomationRunner(services: services)
        // A handler rather than SIG_IGN: an ignored signal stays ignored in the programs started later, and Stop
        // would have to wait for SIGKILL.
        signal(SIGTERM) { _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler {
            Task { await runner.receivedTermination() }
        }
        source.resume()
        let status = await runner.serve(watcher: watcher)
        source.cancel()
        signal(SIGTERM, SIG_DFL)
        return withExtendedLifetime(lock) { status }
    }
}
