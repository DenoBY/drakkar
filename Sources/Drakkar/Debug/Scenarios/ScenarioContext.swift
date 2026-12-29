#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// An end-to-end scenario: steps a user takes in the real app, each checked before the next.
struct Scenario {
    /// Where `--block` and the run's summary put it.
    let block: ScenarioBlock
    /// The code it checks, its own file included: a change there runs it on `Scripts/scenarios.sh --changed`.
    let covers: ScenarioPaths
    /// One sentence for `--list`.
    let summary: String
    /// The Interface font size the app runs at, `nil` for the default; `Scripts/scenarios.sh` passes
    /// no `DRAKKAR_*` variable through, so a scenario names its size here.
    let interfaceFontSize: Double?
    /// How many times the app launches on the same root: each launch but the last ends with
    /// ``ScenarioContext/quitForNextLaunch(from:)``, and the body tells them apart by ``ScenarioContext/launch``.
    let launches: Int
    /// Whether it connects a Linux server: `Scripts/scenarios.sh` starts one for it (`Scripts/scenario_server.sh`).
    let needsServer: Bool
    /// Whether that server has what a stand-in of Codex runs with (the stage `agents` of its Dockerfile).
    let serverRunsAgents: Bool
    /// Whether the app looks like the official build (``OfficialBuildLook``): pictures for the website.
    let looksOfficial: Bool
    /// Whether the app runs an official build's version with ``PlayedUpdater``, which the scenario plays an update on.
    let playsUpdates: Bool
    /// Whether the pages the app opens go to ``ScenarioBrowser`` (``ScenarioApp/browser``) instead of the user's
    /// browser: a sign-in at ``ScenarioOAuthServer`` then comes back on its own.
    let usesStandInBrowser: Bool
    let otherAgents: [AgentKind]
    /// How long each launch may take, ``ScenarioRun/timeLimit`` when `nil`; `Scripts/scenarios.sh` reads it from the
    /// listing and stops a launch that hangs a minute past it.
    ///
    /// A scenario whose launch waits out a server's timeouts takes longer, and so does a tool that films for minutes
    /// (``Scenarios/tools``).
    let timeLimit: Duration?
    let body: @MainActor (ScenarioContext) async throws -> Void

    /// A scenario of `block` that checks `covers` and the file that declares it.
    init(
        block: ScenarioBlock,
        covers: ScenarioPaths,
        summary: String,
        interfaceFontSize: Double? = nil,
        launches: Int = 1,
        needsServer: Bool = false,
        serverRunsAgents: Bool = false,
        looksOfficial: Bool = false,
        playsUpdates: Bool = false,
        usesStandInBrowser: Bool = false,
        otherAgents: [AgentKind] = [],
        timeLimit: Duration? = nil,
        file: String = #filePath,
        body: @escaping @MainActor (ScenarioContext) async throws -> Void
    ) {
        self.block = block
        let own = file.range(of: "/Sources/", options: .backwards).map {
            String(file[$0.lowerBound...].dropFirst())
        }
        self.covers = covers.adding(own.map { [$0] } ?? [])
        self.summary = summary
        self.interfaceFontSize = interfaceFontSize
        self.launches = max(1, launches)
        self.needsServer = needsServer
        self.serverRunsAgents = serverRunsAgents
        self.looksOfficial = looksOfficial
        self.playsUpdates = playsUpdates
        self.usesStandInBrowser = usesStandInBrowser
        self.otherAgents = otherAgents
        self.timeLimit = timeLimit
        self.body = body
    }
}

/// The step that failed; the report already holds its message.
struct ScenarioStepFailed: Error {
    let step: String
}

/// The steps of a scenario as it reads: ``prepare(_:_:)``, ``step(_:within:_:expect:)`` and ``shot(_:of:)``.
///
/// ```swift
/// let repo = try await s.prepare("Make the shop repository") { try await s.disk.makeRepository("shop") }
/// var window: NSWindow?
/// try await s.step("Open shop as Finder hands it over") {
///     s.user.openFromFinder(repo)
/// } expect: {
///     window = try s.ui.projectWindow(of: repo)
/// }
/// await s.shot("opened", of: window)
/// ```
final class ScenarioContext {
    /// How long a step waits for what its action leads to, unless it says otherwise.
    static let stepLimit = Duration.seconds(15)
    /// How long a shot waits for the script's picture.
    static let shotLimit = Duration.seconds(10)

    let app: ScenarioApp
    let root: ScenarioRoot
    /// Which launch of the app on this root this is, from 1 (``Scenario/launches``).
    let launch: Int
    /// What the user does: the menu bar, the keyboard, the pointer.
    let user: UserInput
    /// What the windows show.
    let ui: UIProbe
    /// What is on disk: git and files.
    let disk: DiskProbe
    /// Whether the app quit for the next launch (``quitForNextLaunch(from:)``).
    private(set) var hasQuit = false
    private let recorder: ScenarioRecorder
    /// False unless the run was started with `--shots`: then ``shot(_:of:)`` does nothing.
    private let takesShots: Bool
    private var shots = 0

    init(app: ScenarioApp, root: ScenarioRoot, launch: Int = 1, takesShots: Bool, recorder: ScenarioRecorder) {
        self.app = app
        self.root = root
        self.launch = launch
        self.takesShots = takesShots
        self.recorder = recorder
        user = UserInput(app: app)
        ui = UIProbe(app: app)
        disk = DiskProbe(repos: root.repos, gitConfig: root.gitConfig)
    }

    // MARK: - Steps

    /// Sets up what the user has no window for, such as a repository on disk, and returns it.
    ///
    /// - Throws: ``ScenarioStepFailed`` when `body` throws.
    func prepare<Value>(_ title: String, _ body: () async throws -> Value) async throws -> Value {
        let index = recorder.begin(title, kind: .prepare)
        do {
            let value = try await body()
            recorder.pass(index)
            return value
        } catch {
            recorder.fail(index, message: ScenarioOutput.describe(error))
            throw ScenarioStepFailed(step: title)
        }
    }

    /// Does `action` as the user does it, then waits up to `limit` for `expect` to hold.
    ///
    /// - Parameters:
    ///   - title: What the user does, for the report: `Press ⌘W`.
    ///   - limit: How long `expect` may take to hold.
    ///   - action: The user's action; it runs once.
    ///   - expect: Throws ``ScenarioCheckFailure`` (``check(_:_:got:)``) while what should follow is not
    ///     there yet; it runs again until it passes or the time is up.
    /// - Throws: ``ScenarioStepFailed`` when the action throws or `expect` never holds.
    func step(
        _ title: String,
        within limit: Duration = stepLimit,
        _ action: () async throws -> Void,
        expect: () async throws -> Void
    ) async throws {
        let index = recorder.begin(title, kind: .step)
        do {
            try await action()
        } catch {
            recorder.fail(index, message: "the action failed: \(ScenarioOutput.describe(error))")
            throw ScenarioStepFailed(step: title)
        }
        if let failure = await ScenarioWait.until(within: limit, expect) {
            recorder.fail(index, message: ScenarioOutput.describe(failure))
            throw ScenarioStepFailed(step: title)
        }
        recorder.pass(index)
    }

    /// Returns the moment `text` shows in `window`, as a user who acts on it at once.
    ///
    /// For an action that has to come before what the app does right after showing it. Looks every 10 ms, not at each try of a step's `expect`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when it does not show within `limit`.
    func whenShown(_ text: String, in window: NSWindow, within limit: Duration = .seconds(30)) async throws {
        let failure = await ScenarioWait.until(within: limit, every: .milliseconds(10)) {
            guard ui.labels(text, in: window).isEmpty else { return }
            throw ScenarioCheckFailure(expected: "“\(text)” shown", actual: "not yet")
        }
        if let failure { throw failure }
    }

    /// Adds `text` to the report's notes: something the run could not check on this machine, not a failure.
    func note(_ text: String) {
        recorder.note(text)
    }

    /// Quits with ⌘Q in `window` as the user does: the last step of every launch but the last.
    ///
    /// The app saves and stops everything as ever, and `Scripts/scenarios.sh` launches it again on the same root. The
    /// process does not end with the quit: the scenario ends it once the report is written.
    ///
    /// - Parameters:
    ///   - window: The window in front.
    ///   - agentsPlace: The project whose working agent the quit stops, as its question names it; `nil` for a quit
    ///     that asks nothing.
    /// - Throws: ``ScenarioStepFailed`` when the quit asks something else or does not finish.
    func quitForNextLaunch(from window: NSWindow, stoppingAgentOf agentsPlace: String? = nil) async throws {
        var finished = false
        app.delegate.quitFinished = { finished = true }
        func requireFinished() throws {
            try check(finished, "Drakkar saved its state and stopped its machines", got: "still quitting")
        }
        if let agentsPlace {
            try await QuitBusyScenario.pressQuit("Press ⌘Q", in: window, s: self) {
                let dialog = try ui.requireDialog(QuitBusyScenario.question, in: window)
                _ = try ui.label(agentsPlace.uppercased(), in: window, inside: dialog)
            }
            try await step("Click Quit", within: .seconds(30)) {
                let dialog = try ui.requireDialog(QuitBusyScenario.question, in: window)
                try user.press(try ui.button("Quit", in: window, inside: dialog))
            } expect: {
                try requireFinished()
            }
        } else {
            try await QuitBusyScenario.pressQuit("Press ⌘Q", in: window, s: self, within: .seconds(30)) {
                try requireFinished()
            }
        }
        hasQuit = true
    }

    /// Asks `Scripts/scenarios.sh` for a picture of `window` and waits for it; one that does not come
    /// is a note in the report, not a failure.
    ///
    /// The request is `shots/<n>-<name>.request` holding the window number, the picture
    /// `shots/<n>-<name>.png`, or `shots/<n>-<name>.failed` with screencapture's error. Only that window
    /// is taken, never the screen.
    ///
    /// The picture leaves the app as it found it: the notices in `window` keep the time they had left, and
    /// the window the user looked at is still the one they look at, as when no picture is taken.
    func shot(_ name: String, of window: NSWindow?) async {
        guard takesShots else { return }
        guard app.updateRequired == nil else {
            await takePicture(name, of: window)
            return
        }
        // A slow picture would outlast the notices, and the next step would miss what the user saw.
        let stack = NoticeStack.of(window)
        let store = app.store
        if let stack { store.noticeCenter.hold(stack.place) }
        let looked = (isActive: store.appWindows.isActive, keyWindowID: store.appWindows.keyWindowID)
        await takePicture(name, of: window)
        // The window comes in front for the picture: the app may resign active on the way, and the next
        // notice would go to macOS instead of the window.
        if store.appWindows.isActive != looked.isActive { store.appWindows.isActive = looked.isActive }
        if store.appWindows.keyWindowID != looked.keyWindowID { store.appWindows.keyWindowID = looked.keyWindowID }
        if let stack { store.noticeCenter.release(stack.place) }
    }

    private func takePicture(_ name: String, of window: NSWindow?) async {
        shots += 1
        // The shots of the launch before stay in the root: a later launch's go beside them.
        let stem = ScenarioShot.stem(index: shots, name: launch > 1 ? "launch \(launch) \(name)" : name)
        let index = recorder.begin("Screenshot \(stem)", kind: .shot)
        guard let window, window.isVisible else {
            recorder.miss(index, message: "no window on screen to take")
            return
        }
        // Terminals draw nothing while their window is covered: the window comes in front of the other
        // apps' windows for the picture, without the keyboard. On a Space that is not on screen (another
        // app full screen) it stays covered, and the picture shows its terminals empty.
        window.orderFrontRegardless()
        window.displayIfNeeded()
        let covered = await ScenarioWait.until(within: .seconds(1)) {
            try check(window.occlusionState.contains(.visible), "the window uncovered", got: "covered")
        }
        if covered != nil {
            recorder.note("\(stem): the window is not on screen (another Space?); its terminals show empty")
        }
        let request = root.shots.appending(path: "\(stem).request")
        let picture = root.shots.appending(path: "\(stem).png")
        do {
            // Written whole under another name first: the script must never read half a number.
            let partial = root.shots.appending(path: "\(stem).request.partial")
            try Data("\(window.windowNumber)\n".utf8).write(to: partial)
            try FileManager.default.moveItem(at: partial, to: request)
        } catch {
            recorder.miss(index, message: "request not written: \(ScenarioOutput.describe(error))")
            return
        }
        // The script writes `.failed` when screencapture fails: waiting on would keep the scenario's menus
        // open while a permission prompt takes the window's key, and resigning key closes them.
        let failure = root.shots.appending(path: "\(stem).failed")
        let exists = { (file: URL) in FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) }
        _ = await ScenarioWait.until(within: Self.shotLimit, every: .milliseconds(200)) {
            try check(exists(picture) || exists(failure), "\(picture.lastPathComponent)", got: "no picture")
        }
        if exists(picture) {
            recorder.pass(index, file: picture.lastPathComponent)
        } else if exists(failure) {
            let error = (try? String(contentsOf: failure, encoding: .utf8)) ?? ""
            let reason = error.trimmingCharacters(in: .whitespacesAndNewlines)
            // Without Screen Recording the window's own drawing still shows everything but its terminals.
            let drawn = root.shots.appending(path: "\(stem)-drawn.png")
            let wrote = (try? Harnesses.drawing(of: window).map { try $0.write(to: drawn) }) != nil
            let instead = wrote ? "; the window's own drawing, terminals empty, is \(drawn.lastPathComponent)" : ""
            recorder.miss(
                index,
                message: "screencapture failed: \(reason.isEmpty ? "no message" : reason)\(instead)"
            )
        } else {
            recorder.miss(index, message: "no picture within \(Self.shotLimit.components.seconds) s")
        }
    }

    /// Films `window` for `seconds` while `actions` run, into `shots/<n>-<name>.mp4`.
    ///
    /// Only with `Scripts/scenarios.sh --shots`; without it only the actions run. A film that does not come is a note
    /// in the report, not a failure.
    ///
    /// The request is `shots/<n>-<name>.record` holding the window number, the seconds and the numbers of `others`;
    /// the script films only that window and `others` where they show over it (`Scripts/window_recording.swift`),
    /// makes `.recording` once the first frames come and `.failed` with the error when it cannot. With
    /// `endsWithActions` the film ends as the actions end, `seconds` its longest: the scenario then makes `.stop`.
    /// While it films, `.shown` names those of `others` on screen: the window server can tell an app kept behind the
    /// user's windows as not on screen while it is.
    func record(
        _ name: String,
        of window: NSWindow,
        alsoShowing others: [NSWindow] = [],
        seconds: Int,
        endsWithActions: Bool = false,
        while actions: () async throws -> Void
    ) async throws {
        guard takesShots else {
            try await actions()
            return
        }
        shots += 1
        let stem = ScenarioShot.stem(index: shots, name: launch > 1 ? "launch \(launch) \(name)" : name)
        let index = recorder.begin("Film \(stem)", kind: .shot)
        window.orderFrontRegardless()
        window.displayIfNeeded()
        let file = { (suffix: String) in self.root.shots.appending(path: "\(stem).\(suffix)") }
        let exists = { (suffix: String) in
            FileManager.default.fileExists(atPath: file(suffix).path(percentEncoded: false))
        }
        do {
            let over = others.map { String($0.windowNumber) }.joined(separator: ",")
            try Data("\(window.windowNumber) \(seconds) \(over)\n".utf8).write(to: file("record.partial"))
            try FileManager.default.moveItem(at: file("record.partial"), to: file("record"))
        } catch {
            recorder.miss(index, message: "request not written: \(ScenarioOutput.describe(error))")
            try await actions()
            return
        }
        _ = await ScenarioWait.until(within: .seconds(10), every: .milliseconds(50)) {
            try check(exists("recording") || exists("failed"), "the film started", got: "not yet")
        }
        let shown =
            others.isEmpty
            ? nil
            : Task { @MainActor in
                while !Task.isCancelled {
                    let numbers = others.filter(\.isVisible).map { String($0.windowNumber) }.joined(separator: ",")
                    try? Data(numbers.utf8).write(to: file("shown"), options: .atomic)
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        let stop = {
            shown?.cancel()
            guard endsWithActions else { return }
            FileManager.default.createFile(atPath: file("stop").path(percentEncoded: false), contents: nil)
        }
        do {
            try await actions()
        } catch {
            stop()
            throw error
        }
        stop()
        _ = await ScenarioWait.until(within: .seconds(seconds + 20), every: .milliseconds(200)) {
            try check(exists("mp4") || exists("failed"), "\(stem).mp4", got: "no film")
        }
        if exists("mp4") {
            recorder.pass(index, file: file("mp4").lastPathComponent)
        } else {
            let error = (try? String(contentsOf: file("failed"), encoding: .utf8)) ?? "no film in time"
            recorder.miss(index, message: "window_recording: \(error.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    // MARK: - Checks

    /// Throws unless `condition` holds; `actual` says what there is instead.
    func check(
        _ condition: Bool,
        _ expected: @autoclosure () -> String,
        got actual: @autoclosure () -> String
    ) throws(ScenarioCheckFailure) {
        try ScenarioCheckFailure.require(condition, expected(), got: actual())
    }

    /// Returns `value`, or throws when there is none.
    func found<Value>(
        _ value: Value?,
        _ expected: @autoclosure () -> String,
        got actual: @autoclosure () -> String = "none"
    ) throws(ScenarioCheckFailure) -> Value {
        guard let value else { throw ScenarioCheckFailure(expected: expected(), actual: actual()) }
        return value
    }
}
#endif
