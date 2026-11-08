import DrakkarCore
import DrakkarModel
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// A clock the test moves by hand.
final class FakeBackgroundClock: Sendable {
    private let moment: Mutex<Date>

    init(_ start: Date) {
        moment = Mutex(start)
    }

    var now: Date { moment.withLock { $0 } }

    func move(by interval: TimeInterval) {
        moment.withLock { $0 += interval }
    }

    func set(_ date: Date) {
        moment.withLock { $0 = date }
    }
}

/// An agent whose every run does what the test says, and which starts no program.
final class FakeHeadlessAgent: AgentAdapter {
    /// What one run does, given its request and a way to emit events.
    typealias Run =
        @Sendable (AgentHeadlessRequest, AsyncThrowingStream<AgentHeadlessEvent, any Error>.Continuation)
        async throws -> Void

    private struct State {
        var requests: [AgentHeadlessRequest] = []
        var plan: [Run] = []
        var removedSessions: [String] = []
    }

    let kind = AgentKind.claude
    let locator: any AgentLocator = LoginShellClaudeLocator(runner: FakeProcessRunner())
    let flowDialect: any FlowDialect = ClaudeFlowDialect()
    let timings = AgentTimings.claude
    let hookDialect: any AgentHookDialect = ClaudeHookDialect()

    private let state = Mutex(State())

    /// The requests of the runs so far, in order.
    var requests: [AgentHeadlessRequest] { state.withLock { $0.requests } }
    var removedSessions: [String] { state.withLock { $0.removedSessions } }

    /// Sets what the next runs do; a run past the list finishes at once with a text.
    func plan(_ runs: Run...) {
        state.withLock { $0.plan.append(contentsOf: runs) }
    }

    /// A run that says `text` and ends well.
    static func finishing(text: String? = "All done", session: String = UUID().uuidString) -> Run {
        { _, events in
            events.yield(.started(sessionID: session))
            events.yield(.output(Data("output of the agent\n".utf8)))
            events.yield(
                .finished(AgentHeadlessResult(sessionID: session, isError: false, lastText: text, exitStatus: 0))
            )
        }
    }

    /// A run that prints `output` and fails with `reason`, its kind named `code`.
    static func failing(reason: String, code: String? = nil, output: String = "") -> Run {
        { _, events in
            if !output.isEmpty { events.yield(.output(Data(output.utf8))) }
            events.yield(
                .finished(AgentHeadlessResult(isError: true, failureReason: reason, failureCode: code, exitStatus: 0))
            )
        }
    }

    /// A run that prints `lines` as Claude Code does and ends as Claude's parser reads them.
    static func streaming(_ lines: [String], exitStatus: Int32 = 0) -> Run {
        { _, events in
            var parser = ClaudeStreamParser()
            let output = Data(lines.map { $0 + "\n" }.joined().utf8)
            for event in parser.consume(output) {
                if case .started = event { events.yield(event) }
            }
            events.yield(.output(output))
            events.yield(.finished(parser.finish(exitStatus: exitStatus)))
        }
    }

    /// A run that goes on until it is stopped.
    static let hanging: Run = { _, _ in
        try await Task.sleep(for: .seconds(3600))
    }

    func launcher(for endpoint: HookEndpoint, environment: [String: String]) throws -> any AgentLauncher {
        throw PersistenceError.writeFailed(path: "", reason: "not used")
    }

    func runHeadless(_ request: AgentHeadlessRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        let run = state.withLock { state -> Run in
            state.requests.append(request)
            return state.plan.isEmpty ? Self.finishing() : state.plan.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request, continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func removeHeadlessSession(_ sessionID: String, ranIn folder: URL, environment: [String: String]) async {
        state.withLock { $0.removedSessions.append(sessionID) }
    }
}

final class FakeBanners: AutomationBanners {
    private let posted = Mutex<[BannerNotification]>([])

    var banners: [BannerNotification] { posted.withLock { $0 } }

    func post(_ banner: BannerNotification) async {
        posted.withLock { $0.append(banner) }
    }
}

final class FakeSleepGuard: SleepGuard {
    private let held = Mutex(false)
    private let holds = Mutex(0)

    var isHeld: Bool { held.withLock { $0 } }
    var holdCount: Int { holds.withLock { $0 } }

    func hold() {
        held.withLock { $0 = true }
        holds.withLock { $0 += 1 }
    }

    func release() {
        held.withLock { $0 = false }
    }
}

/// Remembers what it was asked to stop; nothing is signalled.
final class FakeLeftBehind: LeftBehindProcesses {
    private let stops = Mutex<[Set<String>]>([])

    var stoppedMarks: [Set<String>] { stops.withLock { $0 } }

    func marked(among pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        []
    }

    func stop(_ pids: Set<Int32>, carrying variable: String, oneOf values: Set<String>) async -> Set<Int32> {
        stops.withLock { $0.append(values) }
        return []
    }
}

/// Launchd that answers what the test sets and remembers what it was asked.
final class FakeLaunchControl: LaunchControl {
    private struct State {
        var status = LaunchJobStatus.notLoaded
        var bootstrapStatus: Int32 = 0
        var kickstartStatus: Int32 = 113
        var isTurnedOff = false
        var calls: [String] = []
    }

    private let state = Mutex(State())

    var calls: [String] { state.withLock { $0.calls } }

    func set(status: LaunchJobStatus? = nil, bootstrapStatus: Int32? = nil, kickstartStatus: Int32? = nil) {
        state.withLock { state in
            if let status { state.status = status }
            if let bootstrapStatus { state.bootstrapStatus = bootstrapStatus }
            if let kickstartStatus { state.kickstartStatus = kickstartStatus }
        }
    }

    func turnOffInLoginItems() {
        state.withLock { $0.isTurnedOff = true }
    }

    func isTurnedOff(plist: URL) async -> Bool {
        state.withLock { $0.isTurnedOff }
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

/// A data folder with automations, a fake agent and a clock, on which the real runner and files work.
final class AutomationRunnerFixture: Sendable {
    let temp: TempFolder
    let support: AppSupportFolder
    let clock: FakeBackgroundClock
    let agent = FakeHeadlessAgent()
    let banners = FakeBanners()
    let sleepGuard = FakeSleepGuard()
    let leftBehind = FakeLeftBehind()
    let keychain = FakeKeychain()
    let watcher = FakeFileWatcher()
    private let appRunning = Mutex(false)
    private let settingsValue = Mutex(Settings())
    private let environment = Mutex<[String: String]?>(["PATH": "/usr/bin:/bin", "HOME": "/tmp"])

    init() throws {
        temp = try TempFolder()
        support = AppSupportFolder(url: try temp.folder("support"))
        // In the future of the moments ticks are written at, on a whole hour.
        let hour = 3600.0
        clock = FakeBackgroundClock(
            Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / hour).rounded(.up) * hour + 86400)
        )
    }

    var store: FileAutomationStore {
        FileAutomationStore(folder: support, watcher: watcher, trash: FileFlowStore.trash(into: temp.url))
    }

    var catalog: FileAutomationCatalog {
        FileAutomationCatalog(folder: support, watcher: watcher)
    }

    var connections: ConnectionsConfig {
        ConnectionsConfig(folder: support, keychain: keychain)
    }

    var runs: AutomationRunStore { AutomationRunStore(folder: support) }
    var inbox: InboxFolder { InboxFolder(folder: support) }
    var requests: AutomationRequestFolder { AutomationRequestFolder(folder: support) }
    var modes: AutomationModeStore { AutomationModeStore(folder: support) }

    var isAppRunning: Bool {
        get { appRunning.withLock { $0 } }
        set { appRunning.withLock { $0 = newValue } }
    }

    func setEnvironment(_ value: [String: String]?) {
        environment.withLock { $0 = value }
    }

    func changeSettings(_ change: (inout Settings) -> Void) {
        settingsValue.withLock { change(&$0) }
    }

    func services(
        leftBehind: (any LeftBehindProcesses)? = nil,
        allPIDs: Set<Int32> = [],
        adapter: (any AgentAdapter)? = nil
    ) -> AutomationRunnerServices {
        AutomationRunnerServices(
            folder: support,
            catalog: catalog,
            schedule: FileAutomationScheduleStore(folder: support),
            adapters: AgentAdapterSet([adapter ?? agent]),
            connections: connections,
            processes: SystemProcessRunner(),
            banners: banners,
            sleepGuard: sleepGuard,
            leftBehind: leftBehind ?? self.leftBehind,
            allPIDs: { allPIDs },
            resolveEnvironment: { [self] in environment.withLock { $0 } },
            appIsRunning: { [self] in appRunning.withLock { $0 } },
            settings: { [self] in settingsValue.withLock { $0 } },
            now: { [self] in clock.now },
            program: "/Applications/Drakkar.app/Contents/MacOS/Drakkar",
            timeZone: TimeZone(identifier: "UTC") ?? .current
        )
    }

    func runner(leftBehind: (any LeftBehindProcesses)? = nil, allPIDs: Set<Int32> = []) -> AutomationRunner {
        AutomationRunner(services: services(leftBehind: leftBehind, allPIDs: allPIDs))
    }

    /// Creates an automation through the form, so it is allowed, and ticks it.
    @discardableResult
    func make(
        _ name: String = "Morning logs",
        schedule: AutomationSchedule = .everyHour,
        ticked: Bool = true,
        prompt: String = "Look at the logs.",
        change: (inout Automation) -> Void = { _ in }
    ) async throws -> AutomationEntry {
        var automation = Automation(id: UUID(), name: name, schedule: schedule)
        change(&automation)
        let entry = try await store.create(automation, prompt: prompt)
        if ticked { try await store.setEnabled(true, for: automation.id) }
        return try #require(await catalog.list().first { $0.slug == entry.slug })
    }

    /// Adds a script to an automation through the form, so what is allowed stays allowed.
    func addScript(_ text: String, as path: String, to entry: AutomationEntry) async throws {
        let current = try #require(await catalog.list().first { $0.slug == entry.slug })
        try await store.edit(
            entry.slug,
            shown: current.hash,
            edits: [.write(path: path, data: Data(text.utf8), executable: true)]
        )
    }

    func folder(of entry: AutomationEntry) -> URL {
        support.url.appending(path: "automations/\(entry.slug)", directoryHint: .isDirectory)
    }

    /// Changes a file of an automation behind Drakkar's back, as an agent's shell or an editor does.
    func changeOutside(_ entry: AutomationEntry, path: String = "PROMPT.md", text: String = "Changed.") throws {
        try Data(text.utf8).write(to: folder(of: entry).appending(path: path, directoryHint: .notDirectory))
    }

    func id(of entry: AutomationEntry) throws -> UUID {
        try #require(entry.automation?.id)
    }

    /// The automation's records, newest first.
    func records(of entry: AutomationEntry) throws -> [AutomationRun] {
        runs.runs(of: try id(of: entry))
    }

    func items(of entry: AutomationEntry) throws -> [InboxItem] {
        let id = try id(of: entry)
        return inbox.all().filter { $0.automationID == id }
    }

    /// Ticks at a whole hour after the start, past its first firing: the first tick only remembers the moment.
    func tickUntilFiring(_ runner: AutomationRunner) async {
        await runner.tick()
        clock.move(by: 3660)
        await runner.tick()
    }
}
