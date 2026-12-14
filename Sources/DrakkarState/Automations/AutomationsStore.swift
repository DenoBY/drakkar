import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Observation

/// Why something asked of an automation was not done, in words for the person.
package enum AutomationActionError: Error, Sendable, Hashable, UserFacingError, CustomStringConvertible {
    case noSuchAutomation
    /// It changed and neither version runs until Allow.
    case waitsForAllow(name: String)
    /// A run of it is under way, which a rename or a delete would break.
    case running(name: String)
    case refused(reason: String)

    package var description: String {
        switch self {
        case .noSuchAutomation: "There's no such automation any more."
        case .waitsForAllow(let name): "\(name) changed and waits for Allow."
        case .running(let name): "\(name) is running. Stop it first."
        case .refused(let reason): reason
        }
    }
}

/// What the tick of a row shows and does.
package enum AutomationTick: Sendable, Hashable {
    case on
    case off
    /// Inactive: nothing runs until Allow, and the mark says what the tick was.
    case waiting(wasOn: Bool)
    /// Inactive: `automation.json` can't be read, so there is nothing to tick.
    case unavailable
}

extension AutomationEntry {
    /// The tick of the row.
    package var tick: AutomationTick {
        guard automation != nil else { return .unavailable }
        if case .waitsForAllow = status { return .waiting(wasOn: isEnabled) }
        return isEnabled ? .on : .off
    }
}

/// The automations as the app sees them, and the one place that changes them.
///
/// Reads the folders and the background program's files, and asks the program for what only it does through
/// ``AutomationBackgroundControl``. Without ``AutomationServices`` it stays empty and refuses every change.
@Observable
package final class AutomationsStore {
    /// How often the app wakes for what no file event tells: `While Drakkar is open`, a retry of the job.
    package static let tickInterval = Duration.seconds(60)
    /// The name of `drakkar.start_task` among an automation's tools.
    package static let startTaskTool = AutomationInboxTools.startTaskName

    /// Every automation of every machine: this Mac's folders under `automations/` in byte order of their names, then
    /// each server's, whose rows go by ``rowKey(_:on:)``.
    package internal(set) var entries: [AutomationEntry] = []
    /// The server of each row from one, by its key; this Mac's rows have none.
    package internal(set) var rowMachines: [String: HostID] = [:]
    /// This Mac's rows as last read.
    @ObservationIgnored var ownEntries: [AutomationEntry] = []
    /// This Mac's runs under way as last read.
    @ObservationIgnored var ownRunning: [AutomationRun] = []
    /// The servers' automations, by host id.
    @ObservationIgnored var serverAutomations: [HostID: ServerAutomations] = [:]
    /// True once the folders are read.
    package private(set) var isLoaded = false
    /// The runs under way on every machine, newest first: the schedulers' records say so.
    package internal(set) var running: [AutomationRun] = []
    /// When automations run by their schedule.
    package private(set) var mode = AutomationRunMode.always
    /// True when macOS refused the job with no copy in the way: `Turned off in Login Items`.
    package private(set) var isTurnedOffInLoginItems = false
    /// Why the job could not be put in order, `nil` while nothing is wrong.
    package private(set) var jobProblem: String?
    /// What another part of the app wants the Settings page to show; the UI opens it and calls ``showHandled()``.
    package private(set) var automationToShow: AutomationShowRequest?
    /// Moves whenever a run's record may have changed: a run can start and end between two reads of ``running``.
    package internal(set) var runsRevision = 0
    /// The agent that saved what is on disk, by automation, for those that saved it through Drakkar's tools.
    private(set) var authors: [UUID: AgentChangeAuthor] = [:]
    /// The same of each server's automations, as its host keeps it, by the server.
    var serverAuthors: [HostID: [UUID: AgentChangeAuthor]] = [:]

    @ObservationIgnored weak var app: AppStore?
    /// How often the store ticks by itself once started; `nil` for never, as in tests that call ``tick()``
    /// themselves and count what it does.
    @ObservationIgnored package var tickEvery: Duration? = AutomationsStore.tickInterval
    @ObservationIgnored let services: AutomationServices?
    @ObservationIgnored private let watcher: any FileWatcher
    @ObservationIgnored private let createFolder: @Sendable (URL) throws -> Void
    @ObservationIgnored private var watching: [Task<Void, Never>] = []
    @ObservationIgnored private var refreshes = 0
    @ObservationIgnored private var appliedRefresh = 0
    @ObservationIgnored private var runReads = 0
    @ObservationIgnored private var appliedRunRead = 0
    /// Whether the job was last put in order for automations with ticks; `nil` before the first time.
    @ObservationIgnored private var jobHadTicks: Bool?
    /// True when the job's last outcome asks to try again at the next tick.
    @ObservationIgnored private var jobWantsRetry = false
    @ObservationIgnored private var isSyncingJob = false
    @ObservationIgnored private var needsJobSync = false
    /// The version of each automation already told of in this launch.
    @ObservationIgnored var toldChanges: [UUID: String] = [:]

    private static let log = DrakkarLog(.automations)

    /// Creates the store; nothing is read until ``start()``.
    init(
        services: AutomationServices?,
        watcher: any FileWatcher,
        createFolder: @escaping @Sendable (URL) throws -> Void
    ) {
        self.services = services
        self.watcher = watcher
        self.createFolder = createFolder
    }

    // MARK: - Reading

    /// Why the automation stands though it can run, `nil` when nothing holds it; a server's is its server's to tell,
    /// and its SSH key the strip over its fields.
    package func stopReason(of entry: AutomationEntry) -> String? {
        guard rowMachines[entry.slug] == nil else { return nil }
        return entry.automation.flatMap { app?.connections.stopReason(of: $0) }
    }

    /// The connections the automation uses that are not in Connections; a server's are its server's to tell.
    package func missingConnections(of entry: AutomationEntry) -> [String] {
        guard rowMachines[entry.slug] == nil, let automation = entry.automation else { return [] }
        return app?.connections.missingConnections(of: automation) ?? []
    }

    /// The row of `slug`.
    package func entry(slug: String) -> AutomationEntry? {
        entries.first { $0.slug == slug }
    }

    /// The row of the automation `id`.
    package func entry(id: UUID) -> AutomationEntry? {
        entries.first { $0.automation?.id == id }
    }

    /// The agent whose save makes `entry` wait for Allow; `nil` when anything else changed it.
    package func author(of entry: AutomationEntry) -> AgentChangeAuthor? {
        guard entry.allowRequest != nil, let id = entry.automation?.id else { return nil }
        if let server = rowMachines[entry.slug] { return serverAuthors[server]?[id] }
        return authors[id]
    }

    /// The current moment.
    var currentMoment: Date {
        services?.now() ?? Date()
    }

    /// True when any automation of this Mac has its tick: only they need this Mac's background program.
    package var hasTicks: Bool {
        ownEntries.contains(where: \.isEnabled)
    }

    /// The run of the automation under way, newest first; the first one is what `Stop` stops.
    package func runningRuns(of id: UUID) -> [AutomationRun] {
        running.filter { $0.automationID == id }
    }

    /// True while `Run now` does something: the version on disk is allowed and no run of it is under way.
    package func canRunNow(_ entry: AutomationEntry) -> Bool {
        guard entry.isRunnable, let id = entry.automation?.id else { return false }
        return runningRuns(of: id).isEmpty
    }

    /// Returns an automation's records on its machine, newest first; none while its server does not answer.
    package func runs(of id: UUID) async -> [AutomationRun] {
        await runHost(ofAutomation: id)?.runs(of: id) ?? []
    }

    /// Returns what a run printed so far.
    package func output(of run: AutomationRun) async -> Data {
        await runHost(ofAutomation: run.automationID)?.output(of: run) ?? Data()
    }

    /// Streams what a run under way prints, from its first byte; the stream ends when the record goes.
    package func outputChunks(of run: AutomationRun) -> AsyncThrowingStream<Data, any Error> {
        runHost(ofAutomation: run.automationID)?.followOutput(of: run) ?? AsyncThrowingStream { $0.finish() }
    }

    /// Returns a run's result, `nil` when it has none.
    package func result(of run: AutomationRun) async -> String? {
        await runHost(ofAutomation: run.automationID)?.result(of: run)
    }

    /// Returns what a whole line of a run's output says for a person.
    ///
    /// - Parameters:
    ///   - line: The line, without its line break.
    ///   - agent: The agent of the run.
    /// - Returns: The lines to show, none for what only the program reads, with the part that tells an error as the
    ///   agent's adapter marked it.
    package func readableLines(of line: Data, agent: AgentKind) -> [RunOutputLine] {
        let servers = Set(app?.connections.snapshot.entries.map(\.name) ?? [])
        return app?.services.adapters[agent]?.readableHeadlessLines(of: line, servers: servers)
            ?? [RunOutputLine(String(bytes: line, encoding: .utf8) ?? "")]
    }

    /// Returns the agent that wrote an Inbox item: its automation's, or the default one when the automation is
    /// gone.
    package func agent(of item: InboxItem) -> AgentKind {
        entry(id: item.automationID)?.automation?.agent ?? .defaultAgent
    }

    /// Returns what the end of a failed run's output says for a person, line by line.
    ///
    /// The session's start names the project the run worked in, as the item recorded it; the output itself does not
    /// tell it.
    ///
    /// - Parameter item: The failure.
    /// - Returns: The lines to show, none for another kind of item or one without output.
    package func readableOutput(of item: InboxItem) -> [RunOutputLine] {
        guard case .failure(_, let output?, _) = item.kind else { return [] }
        let agent = agent(of: item)
        let project = item.projectPath.flatMap { app?.inbox.projectName(atPath: $0) }
        return output.split(separator: "\n", omittingEmptySubsequences: true).flatMap { line in
            readableLines(of: Data(line.utf8), agent: agent).map { read in
                guard read.kind == .sessionStart, let project else { return read }
                return RunOutputLine(read.text + " · project \(project)", kind: .sessionStart)
            }
        }
    }

    /// Returns what a failed run's code means for the person.
    ///
    /// - Parameter item: The failure.
    /// - Returns: The explanation, `nil` for another kind of item or a code neither Drakkar nor the agent knows:
    ///   the failure's reason is then all there is to show.
    package func failureExplanation(of item: InboxItem) -> RunFailureExplanation? {
        guard case .failure(_, _, let code?) = item.kind else { return nil }
        return RunFailureExplanation.ofDrakkar(code)
            ?? app?.services.adapters[agent(of: item)]?.headlessFailureExplanation(of: code)
    }

    /// Lists the files of an automation's folder for the tree, `automation.json` left out.
    ///
    /// - Throws: `AutomationActionError`.
    package func files(of slug: String) async throws(AutomationActionError) -> [AutomationFileRow] {
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            return try await home.store.files(of: home.slug)
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Reads a file of an automation's folder.
    ///
    /// - Throws: `AutomationActionError`.
    package func read(_ path: String, in slug: String) async throws(AutomationActionError) -> Data {
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            return try await home.store.read(path, in: home.slug)
        } catch {
            throw .refused(reason: error.description)
        }
    }

    // MARK: - Start and stop

    /// Reads the folders and the program's files, puts the job in order, and starts following them.
    ///
    /// - Parameter startsProgram: False when the caller starts the background program itself, with
    ///   ``startProgram()``, after it has made the connections ready for runs.
    func start(startsProgram: Bool = true) async {
        guard let services, watching.isEmpty else { return }
        // A host that did not answer leaves the mode as it was.
        if let read = await services.host.mode() { mode = read }
        await refresh()
        await refreshRuns()
        startWatching(services)
        // What was missed while Drakkar was closed runs now.
        if startsProgram { await startProgramIfOpen() }
    }

    /// Starts the background program when automations run while the app is open, as ``start(startsProgram:)`` does.
    func startProgram() async {
        await startProgramIfOpen()
    }

    /// Stops following the files and the servers; runs under way go on in the background program and on the servers.
    func stop() {
        watching.forEach { $0.cancel() }
        watching = []
        stopServers()
    }

    private func startWatching(_ services: AutomationServices) {
        let changes = services.store.changes()
        watching.append(
            Task { [weak self] in
                for await _ in changes { await self?.refresh() }
            }
        )
        let runChanges = services.host.runChanges()
        watching.append(
            Task { [weak self] in
                for await _ in runChanges { await self?.refreshRuns() }
            }
        )
        guard let interval = tickEvery else { return }
        watching.append(
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: interval)
                    await self?.tick()
                }
            }
        )
    }

    /// Reads the folders again, tells of what changed and puts the job in order if the ticks say so.
    package func refresh() async {
        guard let services else { return }
        refreshes += 1
        let current = refreshes
        // A host that did not answer, as one stopping while the app quits, is no list without automations: that
        // would take the launchd job away.
        guard let read = await services.store.listIfRead() else { return }
        let found = await authors(of: read, services: services)
        // Re-check after await. Only an older read gives way: whoever awaits this one, such as an agent's tool, acts
        // on the entries right after, so they must hold what it read even while a newer read is still under way.
        guard current > appliedRefresh else { return }
        appliedRefresh = current
        ownEntries = read
        mergeMachines()
        if found != authors { authors = found }
        let isFirst = !isLoaded
        isLoaded = true
        await tellOfChanges(in: read, isFirstRead: isFirst, services: services)
        app?.inbox.noteAutomationsChanged()
        if jobHadTicks != hasTicks { await syncJob() }
    }

    /// Reads who saved the versions that wait for Allow.
    private func authors(of read: [AutomationEntry], services: AutomationServices) async -> [UUID: AgentChangeAuthor] {
        let waiting = Self.waitingVersions(read)
        guard !waiting.isEmpty else { return [:] }
        let log = AgentChangeLog(folder: services.folder)
        let versions = waiting
        return await readingFiles { log.authors(ofAutomations: versions) }
    }

    /// The version that waits for Allow of each automation of `read` that waits.
    static func waitingVersions(_ read: [AutomationEntry]) -> [UUID: String] {
        var waiting: [UUID: String] = [:]
        for entry in read {
            if let id = entry.automation?.id, let request = entry.allowRequest { waiting[id] = request.hash }
        }
        return waiting
    }

    /// Reads the runs under way again.
    package func refreshRuns() async {
        guard let services else { return }
        runReads += 1
        let current = runReads
        // A host that did not answer leaves the runs as they were.
        guard let underWay = await services.host.running() else { return }
        let read = underWay.sorted { $0.startedAt > $1.startedAt }
        guard current > appliedRunRead else { return }
        appliedRunRead = current
        ownRunning = read
        mergeRuns()
        runsRevision += 1
        app?.inbox.noteRunsChanged()
    }

    /// The app's minute: reads what no file event tells, retries the job, starts the program while `whileOpen`.
    package func tick() async {
        await refresh()
        await refreshRuns()
        if jobWantsRetry { await syncJob() }
        await startProgramIfOpen()
        await app?.inbox.tick()
    }

    private func startProgramIfOpen() async {
        guard mode == .whileOpen, hasTicks, let services else { return }
        await services.background.startProgram()
    }

    // MARK: - The job and the mode

    private func launchState(_ services: AutomationServices) -> AutomationLaunchState {
        AutomationLaunchState(
            mode: mode,
            hasTicks: hasTicks,
            isFromApp: services.isFromApp,
            usesStandardFolder: services.usesStandardFolder
        )
    }

    /// Brings launchd to what the mode and the ticks ask, one call at a time.
    private func syncJob() async {
        guard let services else { return }
        needsJobSync = true
        guard !isSyncingJob else { return }
        isSyncingJob = true
        defer { isSyncingJob = false }
        while needsJobSync {
            needsJobSync = false
            let state = launchState(services)
            jobHadTicks = state.hasTicks
            note(await services.launchAgent.sync(state))
        }
    }

    private func note(_ outcome: AutomationLaunchOutcome) {
        switch outcome {
        case .installed, .removed, .leftAlone:
            jobWantsRetry = false
            isTurnedOffInLoginItems = false
            jobProblem = nil
        case .retryLater:
            jobWantsRetry = true
            isTurnedOffInLoginItems = false
            jobProblem = nil
        case .turnedOff:
            // Tried again at each tick: the row goes as soon as the user turns the item back on.
            jobWantsRetry = true
            isTurnedOffInLoginItems = true
            jobProblem = nil
        case .failed(let reason):
            jobWantsRetry = false
            isTurnedOffInLoginItems = false
            jobProblem = reason
        }
    }

    /// Changes when automations run: `Off` stops what runs, then the job.
    ///
    /// - Throws: `AutomationActionError.refused` when the choice could not be saved.
    package func setMode(_ newMode: AutomationRunMode) async throws(AutomationActionError) {
        guard let services else { throw .noSuchAutomation }
        var state = launchState(services)
        state.mode = newMode
        do throws(AutomationStoreError) {
            try await services.host.setMode(newMode)
            if newMode == .off { _ = try await services.host.request(.stopAll) }
        } catch {
            throw .refused(reason: "Couldn't save: \(ErrorText.of(error))")
        }
        let outcome = await services.background.sync(state)
        mode = newMode
        jobHadTicks = state.hasTicks
        note(outcome)
        await startProgramIfOpen()
    }

    // MARK: - Runs

    /// `Run now` of an automation; a schedule, a tick or a mode doesn't matter.
    ///
    /// - Throws: `AutomationActionError.waitsForAllow` while it waits: nothing runs.
    package func runNow(_ id: UUID) async throws(AutomationActionError) {
        guard let services else { throw .noSuchAutomation }
        let entry = await currentEntry(id: id, services)
        guard let entry else { throw .noSuchAutomation }
        let home = try home(ofRow: entry.slug)
        // The folder is read again: Allow is about what is on disk now.
        switch await home.store.check(id, inFolder: home.slug) {
        case .ready:
            break
        case .waitsForAllow:
            await refresh()
            throw .waitsForAllow(name: entry.displayName)
        case .refused(let reason):
            throw .refused(reason: reason)
        }
        do throws(AutomationStoreError) {
            _ = try await home.host.request(.runNow(automationID: id))
        } catch {
            throw .refused(reason: "Couldn't ask for the run: \(ErrorText.of(error))")
        }
        // A server's daemon takes the request itself.
        if home.server == nil { await services.background.wakeProgram() }
    }

    /// Stops one run; its schedule and tick stay.
    ///
    /// - Throws: `AutomationActionError.refused` when the request could not be written.
    package func stop(_ run: UUID) async throws(AutomationActionError) {
        guard let services else { throw .noSuchAutomation }
        // A run not listed is this Mac's.
        var host = services.host
        if let listed = running.first(where: { $0.id == run }) {
            host = try home(ofAutomation: listed.automationID).host
        }
        do throws(AutomationStoreError) {
            _ = try await host.request(.stop(runID: run))
        } catch {
            throw .refused(reason: "Couldn't stop it: \(ErrorText.of(error))")
        }
    }

    /// `Stop all`: every run under way; the schedules go on, which `Off` stops.
    ///
    /// - Throws: `AutomationActionError.refused` when the request could not be written.
    package func stopAll() async throws(AutomationActionError) {
        guard let services else { throw .noSuchAutomation }
        let count = running.count
        do throws(AutomationStoreError) {
            _ = try await services.host.request(.stopAll)
            // The servers' runs too: each server that answers stops its own.
            for source in serverAutomations.values where !source.running.isEmpty {
                guard let client = source.client else { continue }
                _ = try await HostAutomations(client: client).request(.stopAll)
            }
        } catch {
            throw .refused(reason: "Couldn't stop them: \(ErrorText.of(error))")
        }
        app?.noticeCenter.post(
            .message(
                NoticeMessage(
                    .error,
                    title: count == 1 ? "Stopped 1 run" : "Stopped \(count) runs",
                    detail: "To stop runs on schedule, set Run automations to Off in Settings."
                )
            ),
            category: nil,
            in: app?.isSettingsInFront == true ? .settings : app?.appNoticeWindow
        )
    }

    private func currentEntry(id: UUID, _ services: AutomationServices) async -> AutomationEntry? {
        if let entry = entry(id: id) { return entry }
        return await services.store.list().first { $0.automation?.id == id }
    }

    // MARK: - Changing

    /// The next free `Untitled`, for `+ Add`.
    package var newAutomationName: String {
        let taken = Set(entries.map { $0.displayName.lowercased() })
        guard taken.contains("untitled") else { return "Untitled" }
        var number = 2
        while taken.contains("untitled \(number)") { number += 1 }
        return "Untitled \(number)"
    }

    /// Why `name` can't be an automation's, `nil` when it can.
    ///
    /// - Parameters:
    ///   - name: The name asked for.
    ///   - slug: The row being renamed, whose own name doesn't count as taken.
    /// - Returns: The reason, in the words of the place that shows it.
    package func nameProblem(_ name: String, renaming slug: String? = nil) -> String? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return "Couldn’t save: the name is empty" }
        let isTaken = entries.contains {
            $0.slug != slug && $0.displayName.caseInsensitiveCompare(wanted) == .orderedSame
        }
        return isTaken ? "Couldn’t save: there is already an automation named \(wanted)" : nil
    }

    /// Creates an automation from the form: allowed at once, without its tick.
    ///
    /// - Parameters:
    ///   - automation: Its settings.
    ///   - prompt: The text of `PROMPT.md`.
    ///   - machine: The server it is made on, `nil` for this Mac; one that does not answer refuses it.
    /// - Returns: The new row.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func create(
        _ automation: Automation,
        prompt: String = "",
        on machine: HostID? = nil
    ) async throws(AutomationActionError) -> AutomationEntry {
        guard let services else { throw .noSuchAutomation }
        if let problem = nameProblem(automation.name) { throw .refused(reason: problem) }
        var store: any AutomationStore = services.store
        if let machine {
            guard let source = serverAutomations[machine] else { throw .noSuchAutomation }
            guard let client = source.client else { throw Self.offlineRefusal(source.name) }
            store = HostAutomations(client: client)
        }
        do throws(AutomationStoreError) {
            var entry = try await store.create(automation, prompt: prompt)
            guard let machine else {
                await refresh()
                return entry
            }
            await reloadServer(machine)
            entry.slug = Self.rowKey(entry.slug, on: machine)
            return self.entry(slug: entry.slug) ?? entry
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Saves a form's change; the permission stays only if the folder on disk was what the form showed.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationEntry/hash`` of the row the form showed.
    ///   - edits: The changes, in order.
    /// - Returns: The row after the change.
    /// - Throws: `AutomationActionError`.
    @discardableResult
    package func edit(
        _ slug: String,
        shown: String?,
        edits: [AutomationFolderEdit]
    ) async throws(AutomationActionError) -> AutomationEntry {
        guard let services else { throw .noSuchAutomation }
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            var entry = try await home.store.edit(home.slug, shown: shown, edits: edits)
            if let server = home.server {
                // The user's own save: no news to them on that server either.
                if let id = entry.automation?.id, let request = entry.allowRequest {
                    await noteTold(id, hash: request.hash, on: home.host)
                }
                await reloadServer(server)
                entry.slug = slug
                return self.entry(slug: slug) ?? entry
            }
            // The user's own save: its version is no news to them, even if it keeps waiting.
            if let id = entry.automation?.id, let request = entry.allowRequest {
                await noteTold(id, hash: request.hash, services: services)
            }
            await refresh()
            return entry
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Creates an automation an agent asked for, without its tick: it waits for the user's Allow.
    ///
    /// - Parameters:
    ///   - automation: Its settings.
    ///   - prompt: The text of `PROMPT.md`.
    ///   - edits: Its other files, checked already: a folder must not be left half made.
    ///   - author: The agent, which the yellow block names.
    /// - Returns: The new row.
    /// - Throws: `AutomationActionError`.
    func propose(
        _ automation: Automation,
        prompt: String,
        edits: [AutomationFolderEdit],
        by author: AgentChangeAuthor
    ) async throws(AutomationActionError) -> AutomationEntry {
        guard let services else { throw .noSuchAutomation }
        do throws(AutomationStoreError) {
            var entry = try await services.store.propose(automation, prompt: prompt)
            if !edits.isEmpty { entry = try await services.store.edit(entry.slug, shown: nil, edits: edits) }
            return await told(entry, savedBy: author, services: services)
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Saves an agent's change to an automation of this Mac: as nothing shown to the user covers it, it waits for Allow.
    ///
    /// - Parameters:
    ///   - edits: The changes, in order.
    ///   - slug: The automation's folder.
    ///   - author: The agent, which the yellow block names.
    /// - Returns: The row after the change.
    /// - Throws: `AutomationActionError`; `.refused` for a server's row, whose machine would not know the agent.
    func propose(
        _ edits: [AutomationFolderEdit],
        in slug: String,
        by author: AgentChangeAuthor
    ) async throws(AutomationActionError) -> AutomationEntry {
        guard let services else { throw .noSuchAutomation }
        if let server = rowMachines[slug] {
            let name = entry(slug: slug)?.automation?.name ?? folderName(ofRow: slug)
            let machine = serverAutomations[server]?.name ?? "a server"
            throw .refused(
                reason: "\(name) runs on \(machine): you, the agent, can change only this Mac's automations. "
                    + "Ask the user to change it in Automations, or ask an agent on \(machine)."
            )
        }
        let before = entry(slug: slug)?.hash
        do throws(AutomationStoreError) {
            let entry = try await services.store.edit(slug, shown: nil, edits: edits)
            // The same bytes again: whatever waits was not this agent's doing.
            return entry.hash == before ? entry : await told(entry, savedBy: author, services: services)
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Notes who saved what `entry` waits with, then reads the folders, which tells the user of it.
    private func told(
        _ entry: AutomationEntry,
        savedBy author: AgentChangeAuthor,
        services: AutomationServices
    ) async -> AutomationEntry {
        if let id = entry.automation?.id, let hash = entry.allowRequest?.hash {
            let known = Set(entries.compactMap(\.automation?.id)).union([id])
            let log = AgentChangeLog(folder: services.folder)
            do throws(PersistenceError) {
                try await log.noteSave(ofAutomation: id, hash: hash, by: author, known: known)
            } catch {
                Self.log.error("Who saved a change was not noted", error: error)
            }
        }
        await refresh()
        return self.entry(slug: entry.slug) ?? entry
    }

    /// Renames an automation; its folder stays where it is, so nothing under way loses it.
    ///
    /// - Throws: `AutomationActionError`, with why the name can't be taken.
    package func rename(_ slug: String, to name: String) async throws(AutomationActionError) {
        guard let entry = entry(slug: slug), var automation = entry.automation else { throw .noSuchAutomation }
        if let problem = nameProblem(name, renaming: slug) { throw .refused(reason: problem) }
        automation.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try await edit(slug, shown: entry.hash, edits: [.settings(automation)])
    }

    /// Allows the version the user was shown, if it is still the one on disk.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationAllowRequest/hash`` of what the user saw.
    /// - Throws: `AutomationActionError`; a folder changed since says to look again.
    package func allow(_ slug: String, shown: String) async throws(AutomationActionError) {
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            try await home.store.allow(home.slug, shown: shown)
        } catch {
            await reread(home)
            throw .refused(reason: error.description)
        }
        await reread(home)
    }

    /// Reads the rows of the machine of `home` again.
    private func reread(_ home: AutomationHome) async {
        if let server = home.server { await reloadServer(server) } else { await refresh() }
    }

    /// Sets the tick of a row; a row that waits for Allow keeps it.
    ///
    /// - Parameters:
    ///   - isEnabled: Whether the schedule runs it.
    ///   - slug: The automation's folder.
    /// - Throws: `AutomationActionError.waitsForAllow` while it waits.
    package func setEnabled(_ isEnabled: Bool, slug: String) async throws(AutomationActionError) {
        guard let entry = entry(slug: slug), let id = entry.automation?.id else { throw .noSuchAutomation }
        if entry.allowRequest != nil { throw .waitsForAllow(name: entry.displayName) }
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            try await home.store.setEnabled(isEnabled, for: id)
        } catch {
            throw .refused(reason: error.description)
        }
        await reread(home)
    }

    /// Changes a file of `data/`, which needs no Allow.
    ///
    /// - Parameters:
    ///   - data: The new bytes; `nil` moves the file to the Trash.
    ///   - path: Its path in the folder, starting with `data/`.
    ///   - slug: The automation's folder.
    /// - Throws: `AutomationActionError`.
    package func writeData(_ data: Data?, path: String, in slug: String) async throws(AutomationActionError) {
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            try await home.store.writeData(data, path: path, in: home.slug)
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Moves an automation to the Trash, offering Undo.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Throws: `AutomationActionError.running` while a run of it is under way.
    package func delete(_ slug: String) async throws(AutomationActionError) {
        guard let entry = entry(slug: slug) else { throw .noSuchAutomation }
        if let id = entry.automation?.id, !runningRuns(of: id).isEmpty {
            throw .running(name: entry.displayName)
        }
        let home = try home(ofRow: slug)
        do throws(AutomationStoreError) {
            var deletion = try await home.store.delete(home.slug)
            // Its Undo goes to its machine by the row's key.
            if home.server != nil { deletion.slug = slug }
            await reread(home)
            let until = (app?.noticeCenter.now ?? .now) + Notice.actionWindow
            app?.noticeCenter.post(
                .automation(.deleted(deletion)),
                category: nil,
                in: .settings,
                actionsLastUntil: until
            )
        } catch {
            throw .refused(reason: error.description)
        }
    }

    /// Undo of ``delete(_:)``.
    ///
    /// - Throws: `AutomationActionError.refused` when its folder name is taken or the Trash no longer holds it.
    package func undoDelete(_ deletion: AutomationDeletion) async throws(AutomationActionError) {
        let home = try home(ofDeleted: deletion.slug)
        var restored = deletion
        restored.slug = home.slug
        do throws(AutomationStoreError) {
            try await home.store.restore(restored)
        } catch {
            throw .refused(reason: error.description)
        }
        await reread(home)
    }

    /// Moves files of an automation to the Trash, offering Undo.
    ///
    /// - Parameters:
    ///   - deletion: What goes and what brings it back.
    ///   - edits: The changes that delete it.
    /// - Throws: `AutomationActionError`.
    package func delete(
        _ deletion: AutomationFilesDeletion,
        edits: [AutomationFolderEdit]
    ) async throws(AutomationActionError) {
        try await apply(edits, in: deletion.slug)
        let until = (app?.noticeCenter.now ?? .now) + Notice.actionWindow
        app?.noticeCenter.post(
            .automation(.filesDeleted(deletion)),
            category: nil,
            in: .settings,
            actionsLastUntil: until
        )
    }

    /// Undo of ``delete(_:edits:)``.
    ///
    /// - Throws: `AutomationActionError`.
    package func undoDelete(_ deletion: AutomationFilesDeletion) async throws(AutomationActionError) {
        try await apply(deletion.restoring, in: deletion.slug)
    }

    /// Applies a form's edits of files; those of `data/`, which Allow does not cover, go their own way.
    ///
    /// - Throws: `AutomationActionError`.
    package func apply(_ edits: [AutomationFolderEdit], in slug: String) async throws(AutomationActionError) {
        var checked: [AutomationFolderEdit] = []
        for edit in edits {
            switch edit {
            case .write(let path, let data, _) where PathKey.isStrictlyInside(path, AutomationHashParts.dataFolder):
                try await writeData(data, path: path, in: slug)
            case .delete(let path) where PathKey.isStrictlyInside(path, AutomationHashParts.dataFolder):
                try await writeData(nil, path: path, in: slug)
            default:
                checked.append(edit)
            }
        }
        guard !checked.isEmpty else { return }
        try await self.edit(slug, shown: entry(slug: slug)?.hash, edits: checked)
    }

    // MARK: - Showing

    /// `1 running`: opens the newest run under way in its automation's Runs.
    package func showRunning() {
        guard let run = running.first else { return }
        show(run.automationID, page: .runs(run.id))
    }

    /// Asks the UI to open the automation on the Settings page.
    package func show(_ id: UUID, page: AutomationShowRequest.Page = .general) {
        automationToShow = AutomationShowRequest(automation: id, page: page)
    }

    /// The UI opened what ``automationToShow`` asked for.
    package func showHandled() {
        automationToShow = nil
    }

    // MARK: - Telling of changes

    /// Tells once of each version that waits for Allow; the program tells while the app is closed.
    private func tellOfChanges(
        in read: [AutomationEntry],
        isFirstRead: Bool,
        services: AutomationServices
    ) async {
        let log = AutomationChangeLog(folder: services.folder)
        for entry in read {
            guard let id = entry.automation?.id, let request = entry.allowRequest, toldChanges[id] != request.hash
            else { continue }
            let hash = request.hash
            toldChanges[id] = hash
            let wasTold = await readingFiles {
                log.toldByApp(id, hash: hash) || (isFirstRead && log.toldByProgram(id, hash: hash))
            }
            if wasTold { continue }
            await noteTold(id, hash: hash, services: services)
            app?.noticeCenter.post(
                .automation(.changed(automation: id, name: entry.displayName)),
                category: .needsYou,
                in: app?.isSettingsInFront == true ? .settings : app?.appNoticeWindow
            )
        }
    }

    private func noteTold(_ id: UUID, hash: String, services: AutomationServices) async {
        toldChanges[id] = hash
        let log = AutomationChangeLog(folder: services.folder)
        let failure: PersistenceError? = await readingFiles {
            do throws(PersistenceError) {
                try log.noteToldByApp(id, hash: hash)
                return nil
            } catch {
                return error
            }
        }
        if let failure {
            Self.log.error("A change's note was not saved", error: failure)
        }
    }
}
