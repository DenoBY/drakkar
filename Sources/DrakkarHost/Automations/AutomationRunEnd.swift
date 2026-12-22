import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Why a run's steps were cancelled.
package enum AutomationRunStopCause: Sendable {
    /// The user's Stop.
    case user
    /// The run's limit.
    case timeout
    /// The Mac logged out or shut down.
    case shutdown
    /// The system stopped the run's own process, as at a server's shutdown.
    case processStopped
}

/// The end of a run: its record, what it leaves in the Inbox, and what of it goes.
///
/// The scheduler settles the runs of its own process; a run in a process of its own settles itself, and a
/// scheduler only tells of what it left.
struct AutomationRunEnd: Sendable {
    let parts: AutomationRunnerParts
    let places: AutomationPlaces
    let runs: AutomationRunStore
    let inbox: InboxFolder
    let cleaner: AutomationStorageCleaner

    init(parts: AutomationRunnerParts, places: AutomationPlaces, runs: AutomationRunStore, inbox: InboxFolder) {
        self.parts = parts
        self.places = places
        self.runs = runs
        self.inbox = inbox
        cleaner = AutomationStorageCleaner(runs: runs, inbox: inbox)
    }

    /// Writes the record of a run whose steps ended, and its Inbox items.
    ///
    /// - Parameters:
    ///   - context: What the run started from.
    ///   - run: Its record as the run went, with its session.
    ///   - outcome: How its steps ended.
    ///   - stopCause: Why its steps were cancelled, `nil` when nobody did.
    /// - Returns: The items written, for a scheduler to tell of.
    func settle(
        _ context: AutomationRunContext,
        run: AutomationRun,
        outcome: AutomationRunOutcome,
        stopCause: AutomationRunStopCause?
    ) async -> [InboxItem] {
        var run = run
        let now = parts.now()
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
            case .processStopped: end = .failed(reason: "The system stopped this run's process.")
            }
        }
        await stopWhatItLeft(run, end: end)
        runs.keepLastOutput(of: run, last: outcome.lastOutput, total: outcome.outputBytes)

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
        let written = await write(published)
        if run.status == .done || run.status == .nothingToDo {
            await archiveFailures(of: run.automationID, before: run.startedAt)
        }
        await prune(run, context: context, outcome: outcome)
        return written
    }

    /// Removes the files a run needed only while it lived, once its record is written.
    func removeFiles(of run: UUID) {
        try? FileManager.default.removeItem(at: places.runFiles(of: run))
    }

    /// Writes items: new ones whole, and on items the agent wrote what only the end of the run knows.
    ///
    /// - Returns: The items written; one that was not is logged and left out.
    func write(_ items: [InboxItem]) async -> [InboxItem] {
        var written: [InboxItem] = []
        for item in items {
            do throws(AutomationStoreError) {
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
                written.append(item)
            } catch {
                parts.log.error("An Inbox item was not written", error: error)
            }
        }
        return written
    }

    /// Moves an automation's run failures from before a moment to Archive, quietly: a run that went well since has
    /// answered them.
    ///
    /// - Returns: False when an item was not written.
    @discardableResult
    func archiveFailures(of automation: UUID, before moment: Date) async -> Bool {
        let stale = inbox.all().filter {
            $0.automationID == automation && $0.archivedAt == nil && $0.isRunFailure && $0.createdAt < moment
        }
        let now = parts.now()
        var isWritten = true
        for item in stale {
            do throws(AutomationStoreError) {
                try await inbox.update(item.id) { stored in
                    if stored.archivedAt == nil { stored.archivedAt = now }
                }
            } catch {
                parts.log.error("A stale failure was not archived", error: error)
                isWritten = false
            }
        }
        return isWritten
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

    /// The Inbox item of a run that failed.
    func failureItem(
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
            _ = await parts.leftBehind.stop(
                parts.allPIDs(),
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
        // swiftlint:disable:next default_agent_fallback - an automation deleted during its run names no agent
        let agent = parts.agents[outcome.automation?.agent ?? .defaultAgent]
        let environment = outcome.environment ?? ProcessInfo.processInfo.environment
        for session in gone {
            await agent?.removeHeadlessSession(
                session,
                ranIn: places.automation(context.slug),
                environment: environment
            )
        }
    }

    /// Writes a run's record; a failure is logged.
    func write(_ run: AutomationRun) {
        do throws(AutomationStoreError) {
            try runs.write(run)
        } catch {
            parts.log.error("A run's record was not written", error: error)
        }
    }
}
