#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import Foundation

/// A second launch of Drakkar on the same data folder hands its folder to the running one and quits
/// (skill `architecture`, one Drakkar per data folder).
///
/// The second launch is the user's launch, without a harness: whatever it does before handing over
/// runs as it would for the user. Before that it reads only the data folder, `<root>/support` here.
/// Had it not handed over, it would start in full: only when the handover fails and the data folder is
/// free. Three things keep it inside the root even then:
/// - ``LockKeeper`` keeps the folder held for as long as the second launch may run, even if this
///   process ends first;
/// - both are ``ScenarioChildren``: they end with this run however it ends;
/// - its home is the root's (`CFFIXED_USER_HOME`, which Foundation reads, unlike `HOME`).
enum SecondLaunchScenario {
    /// How long the second launch may take to hand over and quit: it gives up sending after 5 s.
    static let launchLimit = Duration.seconds(30)

    static let scenario = Scenario(
        block: .workspaces,
        covers: ScenarioPaths(
            "Sources/Drakkar/AppDelegate.swift",
            "Sources/Drakkar/LaunchEnvironment.swift",
        ),
        summary:
            "A second launch with the repository as its argument hands it over to the running Drakkar and quits with 0"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        let second = SecondLaunch(root: s.root.url, support: support.url, folder: repo)
        try await s.prepare("Make sure Launch Services knows this Drakkar, so the second launch brings it forward") {
            // Otherwise opening the app's bundle would start one more Drakkar, outside the scenario's root.
            try requireKnownToLaunchServices(s)
            try requireHeld(support, s: s)
        }
        try await s.prepare("Make sure the home folder Foundation finds for the second launch is the root's") {
            let home = try await foundationHome(with: second.environment)
            try ScenarioCheckFailure.requireEqual(home, second.home, "the home folder of the second launch")
        }
        let keeper = try await s.prepare("Keep the data folder held even if this Drakkar ends first") {
            try await LockKeeper.start(lock: support.file(InstanceLock.fileName), root: s.root.url, s: s)
        }
        do {
            try await launch(second, repo: repo, support: support, s: s)
        } catch {
            await second.stop()
            await keeper.stop()
            throw error
        }
        await second.stop()
        await keeper.stop()
    }

    private static func launch(_ second: SecondLaunch, repo: URL, support: AppSupportFolder, s: ScenarioContext)
        async throws
    {
        // The second launch is never active either, as one from a terminal: only Launch Services can
        // bring this Drakkar forward then.
        try await s.step("Work in another app") {
            NSApp.deactivate()
        } expect: {
            try s.check(!NSApp.isActive, "this Drakkar not active", got: "active")
        }
        // On a locked screen the lock screen stays in front and no app comes forward, whoever asks.
        var locked = screenLocked()
        try await s.step("Launch Drakkar again with shop as its argument", within: launchLimit) {
            try second.start()
        } expect: {
            locked = locked || screenLocked()
            if !locked { try s.check(NSApp.isActive, "this Drakkar brought forward", got: "not active") }
            try s.check(!second.isRunning, "the second launch gone", got: "still running")
            try s.check(
                second.status == 0 && second.exited,
                "the second launch to exit with 0",
                got: second.exited ? "exit status \(second.status)" : "killed by signal \(second.status)"
            )
            _ = try s.ui.project(at: repo)
            let window = try s.ui.projectWindow(of: repo)
            try s.check(window.isVisible, "the project window on screen", got: "hidden")
        }
        if locked { s.note("the screen was locked: this Drakkar coming forward was not checked") }

        try await s.step("Look at the running Drakkars") {
        } expect: {
            let copies = NSWorkspace.shared.runningApplications.filter {
                $0.bundleURL?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
            }
            try s.check(
                copies.map(\.processIdentifier) == [getpid()],
                "only this Drakkar from \(Bundle.main.bundleURL.lastPathComponent)",
                got: "pids \(copies.map(\.processIdentifier))"
            )
            try requireHeld(support, s: s)
        }
        await s.shot("handed-over", of: try s.ui.projectWindow(of: repo))
    }

    /// True while the screen is locked: the login window is the app in front.
    private static func screenLocked() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
    }

    private static func requireKnownToLaunchServices(_ s: ScenarioContext) throws {
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        try s.check(bundle.pathExtension == "app", "a run from an .app bundle", got: bundle.path(percentEncoded: false))
        let known = NSWorkspace.shared.runningApplications.first { $0.processIdentifier == getpid() }
        try s.check(
            known?.bundleURL?.standardizedFileURL == bundle,
            "Launch Services to list this process with \(bundle.lastPathComponent)",
            got: known?.bundleURL?.path(percentEncoded: false) ?? "not listed"
        )
    }

    /// Fails unless this process holds `support`: its lock names this pid.
    private static func requireHeld(_ support: AppSupportFolder, s: ScenarioContext) throws {
        let text = try String(contentsOf: support.file(InstanceLock.fileName), encoding: .utf8)
        let holder = text.trimmingCharacters(in: .whitespacesAndNewlines)
        try ScenarioCheckFailure.requireEqual(holder, "\(getpid())", "the pid in instance.lock")
    }

    /// The home folder Foundation gives a program started with `environment`, asked of a Foundation
    /// script, as `FileManager.homeDirectoryForCurrentUser` answers it.
    private static func foundationHome(with environment: [String: String]) async throws -> String {
        let script = #"ObjC.import("Foundation"); $.NSFileManager.defaultManager.homeDirectoryForCurrentUser.path.js"#
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: "/usr/bin/osascript",
                arguments: ["-l", "JavaScript", "-e", script],
                environment: environment,
                timeout: .seconds(20)
            )
        )
        return (String(bytes: result.stdout, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Another launch of this app as the user starts it: no harness, the scenario's data folder, a folder as
/// its argument.
final class SecondLaunch {
    /// Its home folder, `<root>/home`.
    let home: String
    /// Its whole environment: only what a launch from a terminal would have, pointed into the root
    /// where a variable can say so.
    let environment: [String: String]
    private let root: URL
    private let arguments: [String]
    private var pid: pid_t = 0
    /// Its wait status once it ended.
    private var ended: Int32?

    init(root: URL, support: URL, folder: URL) {
        self.root = root
        home = root.appending(path: "home", directoryHint: .notDirectory).path(percentEncoded: false)
        let current = ProcessInfo.processInfo.environment
        environment = [
            "DRAKKAR_SUPPORT_DIR": support.path(percentEncoded: false),
            "HOME": home,
            // Foundation's home folder: `HOME` does not change it, this does.
            "CFFIXED_USER_HOME": home,
            "ZDOTDIR": home,
            "PATH": current["PATH"] ?? "/usr/bin:/bin",
            "TMPDIR": current["TMPDIR"] ?? NSTemporaryDirectory(),
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
        ]
        arguments = [Bundle.main.executablePath ?? "", folder.path(percentEncoded: false)]
    }

    /// Starts it from `/` as one of the run's ``ScenarioChildren``; its output goes to
    /// `second-launch.log` in the root.
    func start() throws {
        let log = root.appending(path: "second-launch.log").path(percentEncoded: false)
        pid = try ScenarioChildren.shared.start(arguments, environment: environment, root: root) { actions in
            posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&actions, 1, log, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
            posix_spawn_file_actions_adddup2(&actions, 1, 2)
            posix_spawn_file_actions_addchdir(&actions, "/")
        }
    }

    var isRunning: Bool {
        guard pid > 0 else { return false }
        if ended == nil { ended = ScenarioChildren.shared.reap(pid) }
        return ended == nil
    }

    /// True when it ended by exiting rather than by a signal.
    var exited: Bool {
        !isRunning && ended.map { $0 & 0x7f == 0 } == true
    }

    /// Its exit status, or the signal that ended it; -1 while it runs.
    var status: Int32 {
        guard !isRunning, let ended else { return -1 }
        return exited ? (ended >> 8) & 0xff : ended & 0x7f
    }

    /// Ends it if it still runs, without holding up the main thread while it goes.
    func stop() async {
        guard isRunning else { return }
        kill(pid, SIGKILL)
        _ = await ScenarioWait.until(within: .seconds(5), every: .milliseconds(20)) {
            try ScenarioCheckFailure.require(!isRunning, "the second launch ended", got: "still running")
        }
    }
}

/// A `sleep` that holds a copy of this process's lock on its data folder, so the folder stays held
/// while it lives even if this process ends.
///
/// A `flock` belongs to the open file, not the process: a child that inherits the descriptor keeps
/// the lock until both are gone.
final class LockKeeper {
    let pid: pid_t
    /// Longer than a second launch takes to give up; the keeper ends by itself after it.
    private static let lifetime = "60"
    private static let program = "/bin/sleep"

    /// Starts a keeper of `lock` as one of the run's ``ScenarioChildren`` and checks that it holds the lock.
    static func start(lock: URL, root: URL, s: ScenarioContext) async throws -> LockKeeper {
        let keeper = try LockKeeper(lock: lock, root: root)
        do {
            let held = try await s.disk.openFiles(of: keeper.pid)
            let path = realPath(of: lock)
            try s.check(held.contains(path), "the keeper holding \(path)", got: held.joined(separator: ", "))
        } catch {
            await keeper.stop()
            throw error
        }
        return keeper
    }

    /// - Throws: ``ScenarioCheckFailure`` when this process has no open lock file at `lock` or the
    ///   keeper cannot start.
    private init(lock: URL, root: URL) throws(ScenarioCheckFailure) {
        guard let descriptor = Self.descriptor(of: lock) else {
            throw ScenarioCheckFailure(expected: "the lock file open in this process", actual: "not open")
        }
        // A copy above 3: with the lock at 3 itself, dup2 onto the same number keeps its close-on-exec flag and
        // the keeper would start without it.
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 4)
        guard copy >= 0 else {
            throw ScenarioCheckFailure(
                expected: "a copy of the lock's descriptor",
                actual: String(cString: strerror(errno))
            )
        }
        defer { close(copy) }
        pid = try ScenarioChildren.shared.start([Self.program, Self.lifetime], root: root) { actions in
            // Only the lock goes along, as descriptor 3; nothing else this process has open.
            for target in Int32(0)...2 {
                posix_spawn_file_actions_addopen(&actions, target, "/dev/null", target == 0 ? O_RDONLY : O_WRONLY, 0)
            }
            posix_spawn_file_actions_adddup2(&actions, copy, 3)
        }
    }

    /// Ends the keeper and reaps it, without holding up the main thread while it goes.
    func stop() async {
        kill(pid, SIGKILL)
        let pid = pid
        var ended = false
        _ = await ScenarioWait.until(within: .seconds(5), every: .milliseconds(20)) {
            if !ended { ended = ScenarioChildren.shared.reap(pid) != nil }
            try ScenarioCheckFailure.require(ended, "the keeper ended", got: "still running")
        }
    }

    /// The path of `file` as the kernel names it, `/private/var/folders/…`: `resolvingSymlinksInPath`
    /// drops `/private`.
    static func realPath(of file: URL) -> String {
        guard let resolved = realpath(file.path(percentEncoded: false), nil) else {
            return file.path(percentEncoded: false)
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The descriptor this process has open on `file`.
    private static func descriptor(of file: URL) -> Int32? {
        let target = realPath(of: file)
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        for descriptor in 0..<getdtablesize() where fcntl(descriptor, F_GETPATH, &path) == 0 {
            let bytes = path.prefix { $0 != 0 }.map(UInt8.init(bitPattern:))
            if String(bytes: bytes, encoding: .utf8) == target { return descriptor }
        }
        return nil
    }
}

extension DiskProbe {
    /// The files `pid` has open, by path, as `lsof` lists them.
    func openFiles(of pid: pid_t) async throws -> [String] {
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: "/usr/sbin/lsof",
                arguments: ["-n", "-P", "-Fn", "-p", "\(pid)"],
                timeout: .seconds(20)
            )
        )
        let output = String(bytes: result.stdout, encoding: .utf8) ?? ""
        return output.split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
    }
}
#endif
