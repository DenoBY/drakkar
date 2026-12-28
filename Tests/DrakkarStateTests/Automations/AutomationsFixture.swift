import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization

@testable import DrakkarHost
@testable import DrakkarState

/// Launchd that answers what the test sets and remembers what it was asked; no real job is ever touched.
final class FakeJobControl: LaunchControl {
    private struct State {
        var status = LaunchJobStatus.notLoaded
        var bootstrapStatus: Int32 = 0
        var kickstartStatus: Int32 = 113
        var calls: [String] = []
    }

    private let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func set(status: LaunchJobStatus? = nil, bootstrapStatus: Int32? = nil) {
        state.withLock { state in
            if let status { state.status = status }
            if let bootstrapStatus { state.bootstrapStatus = bootstrapStatus }
        }
    }

    func bootstrap(plist: URL) async -> Int32 {
        state.withLock { state in
            state.calls.append("bootstrap")
            if state.bootstrapStatus == 0 { state.status = .loaded }
            return state.bootstrapStatus
        }
    }

    func bootout(label: String) async -> Int32 {
        state.withLock { state in
            state.calls.append("bootout")
            state.status = .notLoaded
            return 0
        }
    }

    func kickstart(label: String) async -> Int32 {
        state.withLock { state in
            state.calls.append("kickstart")
            return state.kickstartStatus
        }
    }

    func status(label: String) async -> LaunchJobStatus {
        state.withLock { $0.status }
    }
}

/// Runs nothing and remembers what it was asked to run: an agent started shows up here.
final class RecordingProcesses: ProcessRunner {
    private let log = Mutex<[ProcessRequest]>([])
    private let answers = Mutex<(@Sendable (ProcessRequest) async -> ProcessResult)?>(nil)

    var requests: [ProcessRequest] { log.withLock { $0 } }

    /// Answers every later `run` with `answer` instead of a plain success.
    func answer(with answer: @escaping @Sendable (ProcessRequest) async -> ProcessResult) {
        answers.withLock { $0 = answer }
    }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        log.withLock { $0.append(request) }
        guard let answer = answers.withLock({ $0 }) else { return ProcessResult(status: 0) }
        return await answer(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        log.withLock { $0.append(request) }
        return AsyncThrowingStream { $0.finish() }
    }
}

/// Keychain in memory; an item marked as needing a dialog reads only where dialogs are allowed, as one saved by
/// another build does.
final class MemoryKeychain: KeychainStore {
    private final class State: Sendable {
        let items = Mutex<[String: String]>([:])
        let needsDialog = Mutex<Set<String>>([])
        let dialogs = Mutex<[String]>([])
        let quietListing = Mutex<Latch?>(nil)
        /// The gate the next listing with dialogs waits at, then the one it waits at.
        let nextListing = Mutex<Latch?>(nil)
        let heldListing = Mutex<Latch?>(nil)
    }

    private let state: State
    private let refusesDialogs: Bool

    convenience init() {
        self.init(state: State(), refusesDialogs: false)
    }

    private init(state: State, refusesDialogs: Bool) {
        self.state = state
        self.refusesDialogs = refusesDialogs
    }

    /// Makes `account` read only with a dialog.
    func needDialog(for account: String) {
        state.needsDialog.withLock { _ = $0.insert(account) }
    }

    /// The accounts read with a dialog, in order.
    var dialogs: [String] { state.dialogs.withLock { $0 } }

    /// Makes the listings of the copy that refuses dialogs, as the start's removal of left values makes, wait at
    /// `gate`.
    func holdQuietListings(at gate: Latch) {
        state.quietListing.withLock { $0 = gate }
    }

    /// Holds the next listing of the copy that may show dialogs, as erasing a deleted connection's values makes,
    /// until ``releaseListing()``.
    func holdNextListing() {
        state.nextListing.withLock { $0 = Latch() }
    }

    /// True while a listing waits.
    var isHoldingListing: Bool { state.heldListing.withLock { $0 != nil } }

    /// Lets the waiting listing go on.
    func releaseListing() {
        state.heldListing.withLock { held in
            held?.open()
            held = nil
        }
    }

    func value(of account: String) async throws(KeychainError) -> String? {
        if state.needsDialog.withLock({ $0.contains(account) }) {
            if refusesDialogs { throw .needsPermission }
            state.dialogs.withLock { $0.append(account) }
        }
        return state.items.withLock { $0[account] }
    }

    func contains(_ account: String) async throws(KeychainError) -> Bool {
        state.items.withLock { $0[account] != nil }
    }

    func store(_ value: String, for account: String) async throws(KeychainError) {
        state.items.withLock { $0[account] = value }
    }

    func remove(_ account: String) async throws(KeychainError) {
        state.items.withLock { _ = $0.removeValue(forKey: account) }
    }

    func accounts() async throws(KeychainError) -> [String] {
        if refusesDialogs, let gate = state.quietListing.withLock({ $0 }) { await gate.wait() }
        if !refusesDialogs, let gate = state.nextListing.withLock({ $0.take() }) {
            state.heldListing.withLock { $0 = gate }
            await gate.wait()
        }
        return state.items.withLock { Array($0.keys) }
    }

    func refusingDialogs() -> any KeychainStore {
        MemoryKeychain(state: state, refusesDialogs: true)
    }
}

/// Holds a check of an automation's folder, once read, until the test releases it.
final class HeldCheck: Sendable {
    private let hold = FakeHold()
    private let skips = Mutex<Int?>(nil)

    /// Holds the check after the next `skipping` ones: a task's request is checked as it comes, before its start.
    func holdNext(after skipping: Int = 0) {
        skips.withLock { $0 = skipping }
    }

    /// True while a check waits.
    var isHolding: Bool { hold.isHolding }

    /// Lets the waiting check go on.
    func release() {
        hold.release()
    }

    /// Waits until ``release()`` when this is the check ``holdNext(after:)`` armed; returns at once otherwise.
    func pass() async {
        let holds = skips.withLock { skips -> Bool in
            guard let left = skips else { return false }
            skips = left == 0 ? nil : left - 1
            return left == 0
        }
        if holds { hold.holdNext() }
        await hold.pass()
    }
}

/// Whether the host leaves a read of the automations' folders unanswered, as one stopping while the app quits.
nonisolated final class SilentHost: Sendable {
    private let silent = Mutex(false)

    var isSilent: Bool { silent.withLock { $0 } }

    /// Leaves every later read unanswered.
    func goSilent() {
        silent.withLock { $0 = true }
    }
}

/// The automations' folders as the app has them, with a check of one that a test can hold back once it was read.
struct HoldingAutomationStore: AutomationStore {
    let store: any AutomationStore
    let heldCheck: HeldCheck
    let host: SilentHost

    func list() async -> [AutomationEntry] {
        await listIfRead() ?? []
    }

    func listIfRead() async -> [AutomationEntry]? {
        host.isSilent ? nil : await store.listIfRead()
    }

    func check(_ id: UUID, inFolder slug: String) async -> AutomationCheck {
        let check = await store.check(id, inFolder: slug)
        await heldCheck.pass()
        return check
    }

    func dataFolder(of slug: String) async throws(AutomationStoreError) -> URL {
        try await store.dataFolder(of: slug)
    }

    func changes() -> AsyncStream<Void> {
        store.changes()
    }

    func create(_ automation: Automation, prompt: String) async throws(AutomationStoreError) -> AutomationEntry {
        try await store.create(automation, prompt: prompt)
    }

    func allowRequest(_ id: UUID, in slug: String, shown: String) async throws(AutomationStoreError) -> AutomationEntry
    {
        try await store.allowRequest(id, in: slug, shown: shown)
    }

    func declineRequest(_ id: UUID, in slug: String) async throws(AutomationStoreError) -> AutomationDeletion? {
        try await store.declineRequest(id, in: slug)
    }

    func followRenames(_ renames: [ConnectionRename], in slug: String) async throws(AutomationStoreError) {
        try await store.followRenames(renames, in: slug)
    }

    func edit(
        _ slug: String,
        shown: String?,
        edits: [AutomationFolderEdit]
    ) async throws(AutomationStoreError) -> AutomationEntry {
        try await store.edit(slug, shown: shown, edits: edits)
    }

    func allow(_ slug: String, shown: String) async throws(AutomationStoreError) -> AutomationEntry {
        try await store.allow(slug, shown: shown)
    }

    func setEnabled(_ isEnabled: Bool, for id: UUID) async throws(AutomationStoreError) {
        try await store.setEnabled(isEnabled, for: id)
    }

    func files(of slug: String) async throws(AutomationStoreError) -> [AutomationFileRow] {
        try await store.files(of: slug)
    }

    func read(_ path: String, in slug: String) async throws(AutomationStoreError) -> Data {
        try await store.read(path, in: slug)
    }

    func writeData(_ data: Data?, path: String, in slug: String) async throws(AutomationStoreError) {
        try await store.writeData(data, path: path, in: slug)
    }

    func delete(_ slug: String) async throws(AutomationStoreError) -> AutomationDeletion {
        try await store.delete(slug)
    }

    func restore(_ deletion: AutomationDeletion) async throws(AutomationStoreError) {
        try await store.restore(deletion)
    }
}

/// Folders nothing ever changes in.
private struct UnchangingFolders: FolderWatcher {
    func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        AsyncStream { $0.finish() }
    }

    func changes(under root: URL, latency: Duration, depth: WatchDepth) -> AsyncStream<[FileEvent]> {
        AsyncStream { $0.finish() }
    }
}

/// The hosts of the automations' services, kept for the test process: the services keep only their clients.
enum KeptHosts {
    private static let hosts = Mutex<[LocalHost]>([])

    static func keep(_ host: LocalHost) {
        hosts.withLock { $0.append(host) }
    }
}

/// An app on fakes over a real temporary data folder and project, with a job that is only pretended.
@MainActor
struct AutomationsFixture {
    let base: URL
    let support: AppSupportFolder
    let harness: Harness
    private let engineStopper: EngineStopper?
    let processes = RecordingProcesses()
    let control = FakeJobControl()
    let keychain = MemoryKeychain()
    /// Holds the next check of an automation's folder, as a start of a task makes before its project opens.
    let heldCheck = HeldCheck()
    /// Leaves the reads of the automations' folders unanswered once the test says so.
    let host = SilentHost()

    /// - Parameters:
    ///   - root: The project folder; a new empty one by default.
    ///   - ownsJob: Whether this counts as the user's real launch: the job, all pretended, gets synced.
    ///   - repository: What the fake git describes.
    ///   - turns: How long this Mac's host waits, and how often it checks, for the agents' turns.
    ///   - syncsConnections: Whether the servers that sync connections get this data folder's, with their values.
    ///   - signIns: What signs in to MCP servers in place of the browser; the real one by default.
    ///   - openInBrowser: Opens a sign-in's page; by default none opens.
    ///   - watchesConnections: Whether this Mac's host follows its connections' files, as the app's does, and so tells
    ///     the calls and sign-ins of runs; off by default: each watch outlives its test and holds folders open.
    ///   - testLimit: How long the test of a connection may take; a suite that holds one open on purpose gives more.
    /// - Throws: What making the folders throws.
    init(
        root: URL? = nil,
        ownsJob: Bool = false,
        repository: FakeRepository = FakeRepository(),
        turns: AgentTurnTimings = .harness(),
        syncsConnections: Bool = false,
        signIns: (any MCPSignInService)? = nil,
        openInBrowser: @escaping @Sendable (URL) async -> Bool = { _ in false },
        watchesConnections: Bool = false,
        testLimit: Duration = .seconds(5)
    ) throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-automations-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let project = root ?? base.appending(path: "project", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let support = AppSupportFolder(url: base.appending(path: "support", directoryHint: .isDirectory))
        let connections = Self.connections(
            of: support,
            processes: processes,
            keychain: keychain,
            testLimit: testLimit
        )
        var services = try Self.services(
            base: base,
            support: support,
            ownsJob: ownsJob,
            processes: processes,
            control: control,
            keychain: keychain,
            connections: connections
        )
        if let signIns { services.signIns = signIns }
        services.openInBrowser = openInBrowser
        services.store = HoldingAutomationStore(store: services.store, heldCheck: heldCheck, host: host)
        self.base = base
        self.support = support
        // This Mac's host answers the agents' automation tools on the same folder, as the app's one host does; it watches
        // nothing there, as the host of the services: a test reads again by hand.
        var hostAutomations = AutomationRunnerParts.serving(support) { _ in throw CocoaError(.featureUnsupported) }
        hostAutomations.watcher = UnchangingFolders()
        hostAutomations.connections = MacAutomationConnections(
            folder: support,
            connections: connections.config,
            program: "/Applications/Drakkar.app/Contents/MacOS/Drakkar"
        )
        harness = Harness(
            repository: repository,
            root: project,
            writeHookSettings: { _ in
                ClaudeLaunchFiles(
                    settings: URL(filePath: "/hooks.json"),
                    cleanSettings: URL(filePath: "/hooks-clean.json")
                )
            },
            automations: services,
            turns: turns,
            connectionsSource: syncsConnections ? KeychainConnectionsSource(config: connections.config) : nil,
            hostAutomations: hostAutomations,
            connectionBook: MacConnectionsBook(services: connections, folder: support, removesLeftValues: ownsJob),
            hostWatchesFolders: watchesConnections
        )
        engineStopper = watchesConnections ? EngineStopper(harness.hooks) : nil
    }

    /// Automation services over the data folder `support`, with a job that is only pretended.
    ///
    /// - Throws: What making the trash's folder throws.
    static func services(
        base: URL,
        support: AppSupportFolder,
        ownsJob: Bool = false,
        processes: RecordingProcesses = RecordingProcesses(),
        control: FakeJobControl = FakeJobControl(),
        keychain: MemoryKeychain = MemoryKeychain(),
        connections: ConnectionServices? = nil
    ) throws -> AutomationServices {
        let trash = base.appending(path: "Trash", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let agent = AutomationLaunchAgent(
            bundleID: "dev.drakkar.tests",
            launchAgents: base.appending(path: "LaunchAgents", directoryHint: .isDirectory),
            program: "/Applications/Drakkar.app/Contents/MacOS/Drakkar",
            control: control
        )
        let trashing: FlowTrash = { url in
            let target = trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
        // This Mac's host serves the folder, watching nothing: a test reads again by hand.
        let host = LocalHost.inProcess(
            watchesFolders: false,
            automations: .serving(support, trash: trashing)
        )
        // The engine lives as long as its host: the services keep only its client.
        KeptHosts.keep(host)
        Task { try? await host.client.connect(over: await host.connect()) }
        return AutomationServices(
            folder: support,
            host: HostAutomations(client: host.client),
            inbox: HostInbox(client: host.client),
            connections: connections ?? Self.connections(of: support, processes: processes, keychain: keychain),
            background: AutomationBackgroundControl(
                agent: agent,
                ownsJob: ownsJob,
                processes: processes,
                program: "/Applications/Drakkar.app/Contents/MacOS/Drakkar"
            ),
            launchAgent: agent,
            isFromApp: ownsJob,
            usesStandardFolder: ownsJob,
            toldChanges: support.automationToldLog,
            sessionFolder: AutomationSessionFolder(folder: support),
            home: base
        )
    }

    /// The connections of `support`, which the window and this Mac's host share.
    private static func connections(
        of support: AppSupportFolder,
        processes: RecordingProcesses,
        keychain: MemoryKeychain,
        testLimit: Duration = .seconds(5)
    ) -> ConnectionServices {
        ConnectionServices(
            folder: support,
            keychain: keychain,
            client: MCPClient(timeout: testLimit),
            processes: processes
        )
    }

    var app: AppStore { harness.store }
    var automations: AutomationsStore { app.automations }
    var inbox: InboxStore { app.inbox }
    var connections: ConnectionsStore { app.connections }
    // The host's files, by its module's names while Services keeps copies of them for the run's MCP server.
    var places: DrakkarHost.AutomationPlaces { DrakkarHost.AutomationPlaces(folder: support.url) }
    var requests: DrakkarHost.AutomationRequestFolder {
        DrakkarHost.AutomationRequestFolder(places: places, log: DrakkarLog.silent)
    }
    var folder: DrakkarHost.InboxFolder { DrakkarHost.InboxFolder(places: places) }
    var runs: DrakkarHost.AutomationRunStore { DrakkarHost.AutomationRunStore(places: places, log: DrakkarLog.silent) }

    /// The form's new automation.
    @discardableResult
    func create(
        _ name: String = "Morning logs",
        projectPath: String? = nil,
        tools: [String] = [],
        tasksAtOnce: Int = Automation.defaultTasksAtOnce
    ) async throws -> AutomationEntry {
        try await automations.create(
            Automation(id: UUID(), name: name, projectPath: projectPath, tools: tools, tasksAtOnce: tasksAtOnce),
            prompt: "Read the logs."
        )
    }

    /// An automation of the project with `drakkar.start_task` on, `limit` tasks at once, and a run of it under way.
    func taskAutomation(
        _ name: String = "Morning logs",
        limit: Int = Automation.defaultTasksAtOnce
    ) async throws -> (entry: AutomationEntry, run: AutomationRun) {
        let entry = try await create(
            name,
            projectPath: harness.root.path(percentEncoded: false),
            tools: [AutomationInboxTools.startTaskName],
            tasksAtOnce: limit
        )
        let id = try requireValue(entry.automation?.id)
        let run = AutomationRun(id: UUID(), automationID: id, status: .running, startedAt: Date())
        try runs.write(run)
        return (entry, run)
    }

    /// Changes a file of the folder from outside the form, as an agent or an editor does.
    func changeFromOutside(_ entry: AutomationEntry, text: String = "Delete the logs.") throws {
        try Data(text.utf8).write(to: entry.folder.appending(path: "PROMPT.md"))
    }

    /// Asks for a task the way the tool does.
    func askForTask(_ title: String, run: UUID) throws {
        try requests.submit(
            .startTask(AutomationTaskRequest(runID: run, title: title, prompt: "Do: \(title)")),
            now: Date()
        )
    }

    /// Asks for each task and has it taken before the next: the queue keeps their order.
    func askInTurn(_ titles: [String], run: UUID) async throws {
        for title in titles {
            try askForTask(title, run: run)
            await inbox.takeRequests()
        }
    }

    /// The card of the task `title`.
    func taskCard(_ title: String) -> InboxItem? {
        inbox.items.first { item in
            guard case .started(let task) = item.kind else { return false }
            return task.title == title
        }
    }

    /// The task `title` as its card has it.
    func task(_ title: String) -> InboxStartedTask? {
        guard case .started(let task)? = taskCard(title)?.kind else { return nil }
        return task
    }

    /// The Delete of the item `id` told so far.
    func deletion(of id: UUID) -> InboxDeletion? {
        told.lazy.compactMap { notice -> InboxDeletion? in
            if case .inboxDeleted(let deletion) = notice, deletion.item == id { return deletion }
            return nil
        }.first
    }

    /// The notices told so far, in the windows' stacks or the history.
    var told: [AutomationNotice] {
        let stacks = app.appWindows.windows.flatMap { app.noticeCenter.stack(in: .project($0.id)) }
        let settings = app.noticeCenter.stack(in: .settings)
        return (stacks + settings + app.noticeCenter.history).compactMap { notice in
            if case .automation(let told) = notice.content { return told }
            return nil
        }
    }

    /// Writes a question of the automation of a row to the Inbox.
    @discardableResult
    func question(of entry: AutomationEntry, session: String? = "session-1", run: UUID? = nil) throws -> InboxItem {
        let item = InboxItem(
            id: UUID(),
            automationID: try requireValue(entry.automation?.id),
            automationName: entry.displayName,
            runID: run,
            sessionID: session,
            createdAt: Date(),
            title: "Which project?",
            kind: .question(options: [InboxOption(label: "billing", outcome: "Creates a task")], answer: nil)
        )
        try folder.write(item)
        return item
    }

    /// An item of a kind that needs nothing else.
    @discardableResult
    func item(
        _ kind: InboxItem.Kind,
        title: String = "Result",
        automation: UUID = UUID(),
        projectPath: String? = nil,
        run: UUID? = nil,
        createdAt: Date = Date()
    ) throws -> InboxItem {
        let item = InboxItem(
            id: UUID(),
            automationID: automation,
            automationName: "Morning logs",
            projectPath: projectPath,
            runID: run,
            createdAt: createdAt,
            title: title,
            kind: kind
        )
        try folder.write(item)
        return item
    }
}

/// A value a fixture cannot go on without.
struct MissingValue: Error {}

/// Returns `value`, throwing when it is missing, where `#require` can't be used outside a test's body.
func requireValue<Value>(_ value: Value?) throws -> Value {
    guard let value else { throw MissingValue() }
    return value
}
