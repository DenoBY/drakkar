import AppKit
import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import QuartzCore
import Synchronization
import Testing

@testable import DrakkarState

/// Timing helpers of the UI benchmarks: a window to lay out and draw in, and the mean, p95 and worst of
/// a step, printed as `BENCH …`.
@MainActor
enum Bench {
    nonisolated static var isOn: Bool { ProcessInfo.processInfo.environment["DRAKKAR_BENCH"] != nil }

    /// A window holding `view` at `size`, ordered in past the displays so it draws without taking focus or
    /// showing.
    ///
    /// The window draws in sRGB rather than the main display's profile, so translucent colours blend the same and
    /// the pixels a test samples do not depend on which display is main.
    static func window(with view: NSView, size: NSSize) -> NSWindow {
        _ = NSApplication.shared
        let window = OffscreenWindow(size: size, styleMask: [.titled, .resizable])
        window.colorSpace = .sRGB
        window.contentView = view
        view.wantsLayer = true
        view.frame = NSRect(origin: .zero, size: size)
        window.orderBack(nil)
        return window
    }

    /// Lays out and draws what changed; layer-backed views draw when the transaction commits.
    static func settle(_ window: NSWindow) {
        window.layoutIfNeeded()
        window.displayIfNeeded()
        CATransaction.flush()
    }

    /// Lets the renders that observation queued on the main actor run.
    static func drain() async {
        for _ in 0..<4 { await Task.yield() }
    }

    static func measure(_ label: String, steps: Int, _ step: (Int) -> Void) {
        let clock = ContinuousClock()
        report(label, (0..<steps).map { index in clock.measure { step(index) } })
    }

    static func measure(_ label: String, steps: Int, _ step: (Int) async -> Void) async {
        let clock = ContinuousClock()
        var times: [Duration] = []
        for index in 0..<steps {
            let start = clock.now
            await step(index)
            times.append(clock.now - start)
        }
        report(label, times)
    }

    /// Times one run of `step`, such as a first show.
    static func once(_ label: String, _ step: () async -> Void) async {
        let clock = ContinuousClock()
        let start = clock.now
        await step()
        print("BENCH \(label): \(clock.now - start)")
    }

    private static func report(_ label: String, _ unsorted: [Duration]) {
        let times = unsorted.sorted()
        let total = times.reduce(Duration.zero, +)
        let count = times.count
        print(
            "BENCH \(label): mean \(total / count), p95 \(times[count * 95 / 100]), worst \(times[count - 1])"
        )
    }

    /// A key-down event of `keyCode` typing `characters`, such as an arrow.
    static func key(_ keyCode: UInt16, _ characters: String) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }
}

/// A project on a real git repository in a temporary folder, with the real services and every home
/// folder inside that folder.
@MainActor
struct BenchProject {
    let base: URL
    let root: URL
    let homes: SandboxHomes
    let git: any GitClient & GitDetails
    /// The in-process host git goes through, held so its engine stays; `nil` when git runs directly.
    let thisMac: LocalHost?
    let store: ProjectStore

    /// Makes the project in a new temporary folder, or on the repository at `existing`, which stays where it is.
    ///
    /// - Parameters:
    ///   - name: The folder of a new repository.
    ///   - existing: A repository to use instead of a new one.
    ///   - runner: Runs the project's processes.
    ///   - sessions: The agent's sessions; `nil` reads the transcripts in the sandbox's Claude folder.
    ///   - throughHost: Reaches git through this Mac's in-process host, as the app does, rather than directly.
    /// - Throws: An error of the file system when the folders cannot be made.
    init(
        name: String,
        existing: URL? = nil,
        runner: any ProcessRunner = SystemProcessRunner(),
        sessions: (any SessionStore)? = nil,
        throughHost: Bool = false
    ) throws {
        base = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-bench-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            .resolvingSymlinksInPath()
        root = existing?.resolvingSymlinksInPath() ?? base.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: existing == nil ? root : base, withIntermediateDirectories: true)
        homes = SandboxHomes(root: base)
        if throughHost {
            let thisMac = LocalHost.inProcess(processes: runner)
            // Calls wait for this first handshake.
            Task { _ = try? await thisMac.client.connect(over: await thisMac.connect()) }
            git = HostGitClient(client: thisMac.client)
            self.thisMac = thisMac
        } else {
            git = CLIGitClient(runner: runner)
            thisMac = nil
        }
        let support = AppSupportFolder(url: base.appending(path: "support", directoryHint: .isDirectory))
        let watcher = SystemFileWatcher(folders: FSEventsWatcher())
        let disk = DiskWorkspaceMaker(
            platform: DarwinPlatform(processes: runner, shell: "/bin/zsh"),
            agents: AgentAdapters.registry
        )
        let platform = DarwinPlatform(processes: runner, shell: "/bin/zsh")
        let probes: [AgentKind: any AgentCopyProbe] = [
            .claude: ClaudeCopyProbe(
                home: ClaudeFolders(root: homes.claude.root),
                processStart: { platform.processStart(of: $0) }
            )
        ]
        let services = StoreServices(
            git: git,
            worktrees: homes.worktrees(
                git: git,
                workspaceSettings: WorkspaceSettingsDisk(log: SilentLog()),
                maker: disk,
                scripts: disk,
                remover: disk
            ),
            adapters: AgentAdapterSet([
                ClaudeAdapter(
                    locator: LoginShellClaudeLocator(runner: runner),
                    writeHookFiles: { _ in throw CocoaError(.featureUnsupported) },
                    statusLineCommand: homes.ownStatusLine
                )
            ]),
            hookServer: LocalHookServer(receiver: UnheardHooks()),
            sessions: sessions
                ?? ClaudeSessions(home: ClaudeFolders(root: homes.claude.root), watcher: watcher, follower: watcher),
            settings: FileSettingsStore(folder: support),
            appState: FileAppStateStore(folder: support),
            notifier: SilentNotifier(),
            fileWatcher: watcher,
            folderWatcher: watcher,
            files: HostFileProbe {
                DiskFiles.kind(of: $0)
            } nestedRepositories: {
                NestedRepositories.firstLevel(in: $0)
            },
            workspaceSettings: WorkspaceSettingsDisk(log: SilentLog()),
            agentFiles: AgentFilesSync(
                platform: DarwinPlatform(processes: runner, shell: "/bin/zsh"),
                agents: AgentAdapters.registry
            ),
            inventory: DiskWorktreeInventory(
                git: git,
                agents: AgentAdapters.registry,
                probes: probes,
                home: homes.home,
                creationDate: FileCreationDate.of,
                log: SilentLog()
            ),
            occupancy: MachineProcesses(table: DarwinProcessTable(), probes: probes),
            commandLines: DarwinProcessTable(),
            leftBehind: MachineProcesses(table: DarwinProcessTable())
        )
        store = ProjectStore(project: Project(root: root), services: services, app: nil)
    }

    func remove() {
        try? FileManager.default.removeItem(at: base)
    }

    /// Runs git in the repository; `input` goes to its standard input.
    func run(_ arguments: [String], input: Data? = nil) async throws {
        try await Self.git(arguments, in: root, home: base, input: input)
    }

    /// Runs git off the main actor and waits for its end without holding a thread: other tests of a
    /// parallel run need the main actor while it runs.
    @concurrent
    private nonisolated static func git(_ arguments: [String], in root: URL, home: URL, input: Data?) async throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.environment = [
            "PATH": "/usr/bin:/bin",
            "HOME": home.path,
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "Dev",
            "GIT_AUTHOR_EMAIL": "dev@example.com",
            "GIT_COMMITTER_NAME": "Dev",
            "GIT_COMMITTER_EMAIL": "dev@example.com",
        ]
        let stdin = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
                return
            }
            if let input { stdin.fileHandleForWriting.write(input) }
            try? stdin.fileHandleForWriting.close()
        }
        guard status == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: ["git": arguments.joined(separator: " ")])
        }
    }

    /// Fills the repository with `commits` commits on main and `local` local branches, `remote`
    /// branches of origin and `tags` tags pointing at them, checked out on main.
    func fill(commits: Int, local: Int, remote: Int, tags: Int) async throws {
        try await run(["init", "-q", "-b", "main"])
        try await run(["remote", "add", "origin", "https://example.invalid/shop.git"])
        var stream = ""
        let start = 1_700_000_000
        for index in 1...commits {
            let message = "Fix the order total when coupon \(index) applies twice\n"
            let content = "<?php\n// revision \(index)\n"
            stream += "commit refs/heads/main\nmark :\(index)\n"
            stream += "committer Dev <dev@example.com> \(start + index * 600) +0000\n"
            stream += "data \(message.utf8.count)\n\(message)"
            if index > 1 { stream += "from :\(index - 1)\n" }
            stream += "M 644 inline app/Order.php\ndata \(content.utf8.count)\n\(content)\n"
        }
        func reset(_ ref: String, at index: Int) {
            stream += "reset \(ref)\nfrom :\(1 + index * 7 % commits)\n\n"
        }
        for index in 0..<local { reset("refs/heads/feature/order-\(index)-coupon", at: index) }
        for index in 0..<remote { reset("refs/remotes/origin/feature/cart-\(index)-total", at: index) }
        for index in 0..<tags { reset("refs/tags/v1.\(index).0", at: index) }
        try await run(["fast-import", "--quiet"], input: Data(stream.utf8))
        try await run(["reset", "-q", "--hard", "main"])
        // What the project's first refresh finds; the benchmarks do not refresh.
        store.repository = .git(hasCommits: true)
    }
}

/// Tells whether `condition` comes to hold within `looks` looks, `pause` apart; a look that throws is a no.
///
/// The limit counts looks, not time: in a parallel run other tests hold the main actor for
/// seconds at a time, and a deadline runs out while a test does not get to look at all.
func eventually(
    looks: Int = 6000,
    every pause: Duration = .milliseconds(5),
    _ condition: () async throws -> Bool
) async -> Bool {
    for _ in 0..<looks {
        if (try? await condition()) == true { return true }
        try? await Task.sleep(for: pause)
    }
    return (try? await condition()) == true
}

/// Fails a test that does not end within `looks` looks, `pause` apart, as `.timeLimit` does by time.
///
/// Each look takes a turn of the main actor after its pause, so a run under load that only
/// delays the test does not fail it. The guard then cancels the test; one that has not ended `grace` later never
/// resumes, and would hold the run forever, so the guard names it on stderr and ends the test process with a failure.
struct HangGuard: SuiteTrait, TestTrait, TestScoping {
    var looks = 600
    var pause = Duration.milliseconds(200)
    var grace = Duration.seconds(120)

    var isRecursive: Bool { true }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let stuck = StuckTestExit(test: "\(test.id)", grace: grace)
        defer { stuck.disarm() }
        try await withoutActuallyEscaping(function) { body in
            try await withThrowingTaskGroup { group in
                group.addTask { try await body() }
                group.addTask {
                    for _ in 0..<looks {
                        try await Task.sleep(for: pause)
                        await MainActor.run {}
                    }
                    Issue.record("No end within \(looks) looks \(pause) apart: the test hangs")
                    stuck.arm()
                }
                try await group.next()
                group.cancelAll()
            }
        }
    }
}

/// Ends the test process when a test the hang guard cancelled has not ended within its grace.
///
/// It waits on a thread of its own, not a task: a body stuck on the cooperative pool must not keep it from looking.
private nonisolated final class StuckTestExit: Sendable {
    private let test: String
    private let grace: Duration
    private let ended = Mutex(false)

    init(test: String, grace: Duration) {
        self.test = test
        self.grace = grace
    }

    func arm() {
        let seconds = Double(grace.components.seconds) + Double(grace.components.attoseconds) / 1e18
        Thread.detachNewThread { [self] in
            Thread.sleep(forTimeInterval: seconds)
            guard !ended.withLock({ $0 }) else { return }
            let line = "HangGuard: \(test) did not end within \(grace) of its cancellation; ending the test run.\n"
            FileHandle.standardError.write(Data(line.utf8))
            fflush(nil)
            _exit(1)
        }
    }

    func disarm() {
        ended.withLock { $0 = true }
    }
}

extension Trait where Self == HangGuard {
    /// Fails a test that hangs, counting looks rather than time (``HangGuard``).
    static var hangGuard: Self { HangGuard() }
}

/// Drops notifications: the system's needs an app bundle, which a test process has not.
struct SilentNotifier: Notifier {
    var activations: AsyncStream<BannerNotification.Activation> { AsyncStream { _ in } }
    func requestAuthorization() async -> Bool { false }
    func post(_ notification: BannerNotification) async {}
    func clear(tabID: String) async {}
    func refreshPending() async {}
    func pendingCounts() async -> AsyncStream<Int> { AsyncStream { _ in } }
}

/// Hooks nobody reads: the benchmarks start no agent.
private struct UnheardHooks: HookReceiver {
    func queueHook(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> AgentHookReading? {
        { AgentHookReading(events: []) }
    }

    func queueStatusLine(_ body: Data, of agent: AgentKind, agentID: String?) -> @Sendable () async -> Void {
        {}
    }

    func queueForget(session: String) {}

    func fillAgentCopy(_ post: AgentCopyPost) async -> Bool { false }
}
