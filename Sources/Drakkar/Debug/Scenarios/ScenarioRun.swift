#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation

/// The app a scenario drives: the delegate AppKit talks to and what its launch built.
struct ScenarioApp {
    let delegate: AppDelegate
    private let built: LaunchedApp?
    /// The only window of a launch that stopped at a newer Drakkar's data, which built nothing else.
    let updateRequired: NSWindow?
    /// The updater the scenario plays an update with (``Scenario/playsUpdates``).
    var playedUpdater: PlayedUpdater?
    /// The browser that takes the pages the app opens (``Scenario/usesStandInBrowser``).
    var browser: ScenarioBrowser?
    /// The Keychain the app keeps connections' values and sign-ins in, in memory for the run.
    var keychain: (any KeychainStore)?
    var idleLimit: ScenarioIdleLimit?
    var relay: ScenarioRelay?

    /// The app as `launched` built it.
    init(
        delegate: AppDelegate,
        launched: LaunchedApp,
        playedUpdater: PlayedUpdater?,
        browser: ScenarioBrowser?,
        keychain: (any KeychainStore)?,
        idleLimit: ScenarioIdleLimit?,
        relay: ScenarioRelay?
    ) {
        self.delegate = delegate
        built = launched
        updateRequired = nil
        self.playedUpdater = playedUpdater
        self.browser = browser
        self.keychain = keychain
        self.idleLimit = idleLimit
        self.relay = relay
    }

    /// The app of a launch that stopped at a newer Drakkar's data and shows `updateRequired` alone.
    init(delegate: AppDelegate, updateRequired: NSWindow, playedUpdater: PlayedUpdater?) {
        self.delegate = delegate
        built = nil
        self.updateRequired = updateRequired
        self.playedUpdater = playedUpdater
    }

    /// What the launch built; a launch that stopped at a newer Drakkar's data built nothing.
    var launched: LaunchedApp {
        guard let built else { preconditionFailure("The launch stopped at a newer Drakkar's data") }
        return built
    }

    var store: AppStore { launched.store }
    var pool: TerminalPool { launched.pool }
    var terminalApp: TerminalApp { launched.terminalApp }
}

/// One end-to-end scenario on the real app, as `Scripts/scenarios.sh` starts it.
///
/// Run with `DRAKKAR_HARNESS=scenario`, `DRAKKAR_SCENARIO=<name>` (one of ``Scenarios/catalog``),
/// `DRAKKAR_SCENARIO_ROOT=<folder>` and `DRAKKAR_FAKE_CLAUDE=<program standing in for claude>`. The app
/// launches with ``LaunchEnvironment/scenario(root:standIns:)``, the scenario does what a user does,
/// the report goes to `<root>/report.json` and the last stdout line is ``ScenarioReport/outcomeLine``.
/// A scenario of several launches runs once per launch, `DRAKKAR_SCENARIO_LAUNCH=<n>` on the same root; each launch
/// but the last ends with ``ScenarioReport/relaunchLine(_:)`` once it passed.
/// The process exits with 0 on a pass and 1 otherwise, without asking anything on the way out; a run that
/// cannot start (unknown name, no stand-in claude, a root that is not a harness folder) prints its FAIL line
/// and exits with 1 too.
final class ScenarioRun {
    /// The value of `DRAKKAR_HARNESS` that runs a scenario.
    static let harness = "scenario"
    /// The whole run fails past this.
    static let timeLimit = Duration.seconds(120)
    /// After the time limit, how long the main thread gets to end the run before the process just exits.
    private static let mainThreadGrace = 10.0

    let scenario: Scenario
    let root: ScenarioRoot
    /// Which launch on the root this is, `DRAKKAR_SCENARIO_LAUNCH`: 1 empties the root, a later one finds it as the
    /// launch before left it.
    let launch: Int
    let environment: LaunchEnvironment
    /// `DRAKKAR_SCENARIO_SHOTS=1` (`Scripts/scenarios.sh --shots`): without it ``ScenarioContext/shot(_:of:)``
    /// takes nothing, so a run never needs Screen Recording.
    let takesShots: Bool
    private let recorder: ScenarioRecorder
    private var finished = false
    /// Hear the app coming in front of other apps and going behind them, see ``keepCountedInFront(_:)``.
    private var activationObserver: (any NSObjectProtocol)?
    private var resignObserver: (any NSObjectProtocol)?
    /// The key window the scenario had set when macOS last made the run active.
    private var keyWindowBeforeActivation: UUID?
    private static let log = DrakkarLog(.app)

    private init(
        scenario: Scenario,
        root: ScenarioRoot,
        launch: Int,
        fakeClaude: URL,
        takesShots: Bool,
        recorder: ScenarioRecorder
    ) {
        self.scenario = scenario
        self.root = root
        self.launch = launch
        self.takesShots = takesShots
        self.recorder = recorder
        var environment = LaunchEnvironment.scenario(
            root: root.url,
            standIns: Self.standIns(of: scenario, beside: fakeClaude)
        )
        if scenario.looksOfficial {
            environment.officialLook = OfficialBuildLook(folder: environment.folder)
            // Its updater is the stand-in, which asks nobody.
            environment.checksForUpdates = true
        }
        if scenario.playsUpdates {
            environment.playedUpdates = (PlayedUpdater(), PlayedUpdater.installed)
            environment.checksForUpdates = true
        }
        if scenario.usesStandInBrowser { environment.browser = ScenarioBrowser() }
        AgentKind.tried.withLock { $0 = scenario.otherAgents }
        self.environment = environment
    }

    private static func standIns(of scenario: Scenario, beside fakeClaude: URL) -> [AgentKind: URL] {
        let scripts = fakeClaude.deletingLastPathComponent()
        let others = AgentKind.agents.filter { $0 != .claude }.map { kind in
            let missingInsteadOfTheUsersOwn = "no-\(kind.name)"
            let program = scenario.otherAgents.contains(kind) ? "fake-\(kind.name).sh" : missingInsteadOfTheUsersOwn
            return (kind, scripts.appending(path: program, directoryHint: .notDirectory))
        }
        return Dictionary(uniqueKeysWithValues: [(.claude, fakeClaude)] + others)
    }

    /// The run the environment asks for, with its root emptied; `nil` when it cannot run, after the
    /// FAIL line says why.
    static func requested(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ScenarioRun? {
        let name = environment["DRAKKAR_SCENARIO"] ?? ""
        do {
            let scenario = try Scenarios.named(name)
            let fakeClaude = try fakeClaude(environment["DRAKKAR_FAKE_CLAUDE"])
            let asked = environment["DRAKKAR_SCENARIO_LAUNCH"] ?? "1"
            guard let launch = Int(asked), (1...scenario.launches).contains(launch) else {
                throw ScenarioSetupError.noSuchLaunch(asked, of: scenario.launches)
            }
            // Last: a run that cannot start leaves the root as it was.
            let root = try ScenarioRoot.prepare(environment["DRAKKAR_SCENARIO_ROOT"], emptying: launch == 1)
            let recorder = ScenarioRecorder(scenario: name, file: root.report)
            return ScenarioRun(
                scenario: scenario,
                root: root,
                launch: launch,
                fakeClaude: fakeClaude,
                takesShots: environment["DRAKKAR_SCENARIO_SHOTS"] == "1",
                recorder: recorder
            )
        } catch {
            var report = ScenarioReport(scenario: name.isEmpty ? "unnamed" : name, startedAt: Date())
            report.failRun(step: "launch", message: ScenarioOutput.describe(error), at: Date())
            ScenarioOutput.line(report.outcomeLine)
            // The message may name the root or the stand-in's path.
            log.error("Scenario not started", detail: ScenarioOutput.describe(error))
            return nil
        }
    }

    private static func fakeClaude(_ path: String?) throws(ScenarioSetupError) -> URL {
        guard let path, let url = URL(absolutePath: path, isDirectory: false) else { throw .noFakeClaude }
        guard FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false)) else {
            throw .fakeClaudeNotExecutable(path)
        }
        return url
    }

    /// Runs the scenario on the launched app, then ends the process.
    func perform(on app: ScenarioApp) async {
        if let window = app.updateRequired {
            await performStopped(on: app, window: window)
            return
        }
        // The stand-in claude sends no hooks: what the scenario plays reaches the host's turns too.
        app.store.playHooks(into: app.launched.thisMac.engine)
        watchTheClock()
        keepCountedInFront(app)
        let context = ScenarioContext(
            app: app,
            root: root,
            launch: launch,
            takesShots: takesShots,
            recorder: recorder
        )
        var handedTo: String?
        do {
            try await context.step("Drakkar starts") {
            } expect: {
                try context.check(
                    app.delegate.launched && app.store.stateKeeper.isReady,
                    "the saved windows restored",
                    got: "still starting"
                )
                guard !environment.activatesApp else { return }
                let requests = ScenarioActivation.requests
                try context.check(
                    requests.isEmpty,
                    "this Drakkar not asking macOS to make it active",
                    got: requests.joined(separator: ", ")
                )
                // Made active by macOS, the scenario's window would take the user's clicks and keys, and switching
                // away would close its menus.
                guard NSApp.isActive else { return }
                handedTo = ScenarioActivation.handFrontBack()
                let handing = handedTo.map { "handed the front to \($0)" } ?? "no app took the front"
                throw ScenarioCheckFailure(
                    expected: "this Drakkar behind the user's apps",
                    actual: "active, made so by macOS; \(handing)"
                )
            }
            if let handedTo {
                context.note("macOS made this Drakkar active at launch; it handed the front to \(handedTo)")
            }
            try await scenario.body(context)
            if launch < scenario.launches, !context.hasQuit {
                recorder.failRun(
                    step: "launch \(launch) of \(scenario.launches)",
                    message: "the launch ended without quitting for the next one"
                )
            }
        } catch let failed as ScenarioStepFailed {
            Self.log.notice("Scenario failed at \(failed.step)")
        } catch {
            recorder.failRun(step: recorder.runningStep ?? "scenario", message: ScenarioOutput.describe(error))
        }
        end()
    }

    /// Runs the scenario on a launch that stopped at a newer Drakkar's data, its one window `window`, then ends the
    /// process.
    private func performStopped(on app: ScenarioApp, window: NSWindow) async {
        watchTheClock()
        let context = ScenarioContext(app: app, root: root, launch: launch, takesShots: takesShots, recorder: recorder)
        do {
            try await context.step("Drakkar starts and stops at the data") {
            } expect: {
                try context.check(window.isVisible, "the window that asks for the update", got: "none")
                let others = NSApp.windows.filter { $0.isVisible && $0 !== window }
                try context.check(others.isEmpty, "no other window", got: "\(others.count)")
            }
            try await scenario.body(context)
        } catch let failed as ScenarioStepFailed {
            Self.log.notice("Scenario failed at \(failed.step)")
        } catch {
            recorder.failRun(step: recorder.runningStep ?? "scenario", message: ScenarioOutput.describe(error))
        }
        end()
    }

    /// Keeps the app counted as the one in front and the window the scenario looks at as the key one.
    ///
    /// Every scenario expects both: macOS may make a run active for a moment, as when the app in front quits. Going behind
    /// again would send its notices to the history instead of the window, and with the window no longer key a
    /// click on a tab would not count as the user seeing it.
    private func keepCountedInFront(_ app: ScenarioApp) {
        let store = app.store
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Before the window really becomes key and then resigns, which clears what the scenario set.
            MainActor.assumeIsolated { self?.keyWindowBeforeActivation = store.appWindows.keyWindowID }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // After the app delegate, which hears the same notification and counts the app behind.
            Task { @MainActor in
                store.appWindows.isActive = true
                if let kept = self?.keyWindowBeforeActivation, store.appWindows.keyWindowID != kept {
                    store.appWindows.keyWindowID = kept
                }
            }
        }
    }

    /// How long this run may take: the scenario's own limit, else ``timeLimit``.
    private var limit: Duration { scenario.timeLimit ?? Self.timeLimit }

    /// Fails the run past ``limit``; a main thread that does not answer then gets the process ended
    /// from another thread.
    private func watchTheClock() {
        let limit = limit
        Task { [weak self] in
            try? await Task.sleep(for: limit)
            self?.timeOut()
        }
        let recorder = recorder
        let root = root.url
        let seconds = Double(limit.components.seconds) + Self.mainThreadGrace
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            recorder.failRun(step: recorder.runningStep ?? "end", message: "the main thread stopped answering")
            ScenarioOutput.line(recorder.report.outcomeLine)
            ScenarioChildren.endBackgroundPrograms(under: root)
            ScenarioRun.quit(1)
        }
    }

    private func timeOut() {
        guard !finished else { return }
        recorder.failRun(
            step: recorder.runningStep ?? "end",
            message: "the scenario ran out of its \(limit.components.seconds) s"
        )
        end()
    }

    /// Writes the report and the outcome line and ends the process: no Quit question, nothing left waiting.
    ///
    /// A launch that passed before the scenario's last says so with ``ScenarioReport/relaunchLine(_:)``: the script
    /// launches the app again.
    private func end() {
        guard !finished else { return }
        finished = true
        let report = recorder.finish()
        let relaunches = report.status == .pass && launch < scenario.launches
        ScenarioOutput.line(relaunches ? ScenarioReport.relaunchLine(report.scenario) : report.outcomeLine)
        // A run under way goes on into the next launch, as after the user's quit.
        if !relaunches {
            ScenarioChildren.endBackgroundPrograms(under: root.url)
            ScenarioChildren.endPrograms(workingIn: root.url)
        }
        Self.quit(report.status == .pass ? 0 : 1)
    }

    /// Ends the process at once with `status`.
    ///
    /// `_exit`, not `exit`: the report is on disk and stdout is written unbuffered, and `exit` would run
    /// atexit handlers and static destructors while libghostty's threads still work. The panes' programs
    /// get SIGHUP when the process's terminals close with it; the programs the scenario started itself
    /// end first (``ScenarioChildren``).
    nonisolated static func quit(_ status: Int32) -> Never {
        ScenarioChildren.shared.endAll()
        _exit(status)
    }
}

/// Why a scenario could not start.
enum ScenarioSetupError: Error {
    case unknownScenario(String, known: [String])
    case brokenCatalog([String])
    case noRoot
    case notAHarnessFolder(String)
    case rootTooLong(String)
    case rootNotPrepared(String)
    case noFakeClaude
    case fakeClaudeNotExecutable(String)
    case noSuchLaunch(String, of: Int)
    case notLeftByLaunch(String)

    var message: String {
        switch self {
        case .unknownScenario(let name, let known):
            "no scenario named “\(name)”; there are \(known.joined(separator: ", "))"
        case .brokenCatalog(let problems): problems.joined(separator: "; ")
        case .noRoot: "DRAKKAR_SCENARIO_ROOT is not an absolute path"
        case .notAHarnessFolder(let path): "\(path) holds files and no .drakkar-harness: left as is"
        case .rootTooLong(let path): "\(path) is too long for a Unix socket path inside it; use $TMPDIR/ds-XXXXXXXX"
        case .rootNotPrepared(let reason): "the root could not be emptied: \(reason)"
        case .noFakeClaude: "DRAKKAR_FAKE_CLAUDE is not an absolute path: scenarios never run the real claude"
        case .fakeClaudeNotExecutable(let path): "\(path) is not an executable file"
        case .noSuchLaunch(let launch, let launches):
            "DRAKKAR_SCENARIO_LAUNCH=\(launch) is not a launch of this scenario's 1 to \(launches)"
        case .notLeftByLaunch(let path): "\(path) holds no .drakkar-harness: no earlier launch of the run left it"
        }
    }
}

/// Lines for `Scripts/scenarios.sh`, which reads the run's stdout.
enum ScenarioOutput {
    nonisolated static func line(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    /// `error` as a report message.
    nonisolated static func describe(_ error: any Error) -> String {
        // A harness report is read by a developer: an error of any type names itself by its type and case.
        // swiftlint:disable:next error_text_direct
        (error as? ScenarioSetupError)?.message ?? String(describing: error)
    }
}
#endif
