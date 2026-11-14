import DrakkarCore
import DrakkarHostDarwin
import DrakkarModel
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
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
final class FakeHeadlessAgent: AgentHeadlessRunning {
    /// What one run does, given its request and a way to emit events.
    typealias Run =
        @Sendable (AgentHeadlessRequest, AsyncThrowingStream<AgentHeadlessEvent, any Error>.Continuation)
        async throws -> Void

    private struct State {
        var requests: [AgentHeadlessRequest] = []
        var plan: [Run] = []
        var removedSessions: [String] = []
    }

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

/// A hold that keeps what the engine asked of it.
final class RecordingSleepHold: SleepHold {
    private let state = Mutex<(isHeld: Bool, holds: Int)>((false, 0))

    func hold(reason: String) -> Bool {
        state.withLock { state in
            if !state.isHeld { state.holds += 1 }
            state.isHeld = true
            return true
        }
    }

    func release() {
        state.withLock { $0.isHeld = false }
    }

    var isHeld: Bool { state.withLock { $0.isHeld } }
    /// How many times the hold was taken from released.
    var holdCount: Int { state.withLock { $0.holds } }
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
        var bootoutUnloads = true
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

    /// Makes every later `bootout` leave the job loaded, as one launchd refused.
    func refuseBootout() {
        state.withLock { $0.bootoutUnloads = false }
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
            guard state.bootoutUnloads else { return 5 }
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
    let hold = RecordingSleepHold()
    /// The engines of the runners, which live as long as the fixture.
    private let engines = Mutex<[HostEngine]>([])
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

    /// The automations' folders, as the host reads and writes them.
    ///
    /// The user ticks at the wall clock's moment, before the fixture's clock: a tick stamped with the runner's moment
    /// would come after the firings a test moves the clock around.
    var store: FileAutomationStore {
        var parts = parts()
        parts.now = { Date() }
        return parts.store()
    }

    var catalog: FileAutomationStore { store }

    var connections: ConnectionsConfig {
        ConnectionsConfig(folder: support, keychain: keychain)
    }

    var runs: AutomationRunStore { AutomationRunStore(folder: support.url) }
    var inbox: InboxFolder { InboxFolder(folder: support.url) }
    var requests: AutomationRequestFolder { AutomationRequestFolder(folder: support.url) }
    var modes: AutomationModeStore { AutomationModeStore(folder: support.url) }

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

    /// What the host's scheduler works with on this Mac, as the background program fills it in.
    func parts(
        leftBehind: (any LeftBehindProcesses)? = nil,
        allPIDs: Set<Int32> = [],
        agent: (any AgentHeadlessRunning)? = nil
    ) -> AutomationRunnerParts {
        let program = "/Applications/Drakkar.app/Contents/MacOS/Drakkar"
        return AutomationRunnerParts(
            folder: support.url,
            agents: [.claude: agent ?? self.agent],
            sessions: AgentAdapters.sessionVariables,
            connections: MacAutomationConnections(folder: support, connections: connections, program: program),
            processes: SystemProcessRunner(),
            loading: AgentAdapters.flowLoadCommands,
            hashing: { SHA256Digest.Hasher() },
            watcher: watcher,
            trash: FileFlowStore.trash(into: temp.url),
            fold: { FlowSlug.folded($0) },
            banners: AutomationBackgroundProgram.banners(banners) { [self] in settingsValue.withLock { $0 } },
            leftBehind: leftBehind ?? self.leftBehind,
            allPIDs: { allPIDs },
            resolveEnvironment: { [self] in environment.withLock { $0 } },
            appIsRunning: { [self] in appRunning.withLock { $0 } },
            agentPrograms: { [self] in settingsValue.withLock { $0.agentPaths } },
            program: program,
            now: { [self] in clock.now },
            timeZone: TimeZone(identifier: "UTC") ?? .current,
            log: SilentLog()
        )
    }

    /// The real runner on an engine of this Mac, which holds `hold` while a run goes on when the settings say so.
    func runner(
        leftBehind: (any LeftBehindProcesses)? = nil,
        allPIDs: Set<Int32> = [],
        agent: (any AgentHeadlessRunning)? = nil
    ) -> AutomationRunner {
        let engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: UUID().uuidString), build: "test-build"),
            platform: DarwinPlatform(processes: SystemProcessRunner(), sleepHold: hold),
            storage: .inMemory,
            claude: ClaudeFolders(root: temp.url.appending(path: "claude", directoryHint: .isDirectory)),
            agents: AgentRegistry([]),
            keepsNotices: false,
            keepsFlows: false,
            keepAwake: settingsValue.withLock { $0.keepAwakeWhileWorking },
            awakeReleaseDelay: .zero
        )
        engines.withLock { $0.append(engine) }
        return AutomationRunner(
            parts: parts(leftBehind: leftBehind, allPIDs: allPIDs, agent: agent),
            news: engine.automationNews
        )
    }

    /// Runs the background program as `schedule:run` does, with its lock on the data folder.
    func backgroundProgram() async -> Int32 {
        let runner = runner()
        return await AutomationBackgroundProgram.run(
            folder: support,
            serve: { await runner.serve() },
            terminate: { await runner.receivedTermination() }
        )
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
