import AppKit
import DrakkarCore
import DrakkarServices
import DrakkarState
import Foundation

/// A second launch of Drakkar on the same data folder hands its folder to the running one and quits
/// (skill `architecture`, one Drakkar per data folder).
///
/// The second launch is the user's launch, without a harness: whatever it does before handing over
/// runs as it would for the user. Before that it reads only the data folder, `<root>/support` here.
/// Had it not handed over, it would start in full on the user's home and `~/.claude`: it does that only
/// when the handover fails and the data folder is free. So the folder stays held for as long as the second
/// launch may run, even if this process ends first: ``LockKeeper`` keeps a copy of the lock in a `sleep`.
enum SecondLaunchScenario {
    /// How long the second launch may take to hand over and quit: it gives up sending after 5 s.
    static let launchLimit = Duration.seconds(30)

    static let scenario = Scenario(
        summary:
            "A second launch with the repository as its argument hands it over to the running Drakkar and quits with 0"
    ) { s in
        let repo = try await s.prepare("Make the repository shop on main") {
            try await s.disk.makeRepository("shop")
        }
        let support = AppSupportFolder(url: s.root.url.appending(path: "support", directoryHint: .isDirectory))
        try await s.prepare("Make sure Launch Services knows this Drakkar, so the second launch brings it forward") {
            // Otherwise opening the app's bundle would start one more Drakkar, outside the scenario's root.
            try requireKnownToLaunchServices(s)
            try requireHeld(support, s: s)
        }
        let keeper = try await s.prepare("Keep the data folder held even if this Drakkar ends first") {
            let keeper = try LockKeeper(lock: support.file(InstanceLock.fileName))
            do {
                let held = try await s.disk.openFiles(of: keeper.pid)
                let lock = LockKeeper.realPath(of: support.file(InstanceLock.fileName))
                try s.check(held.contains(lock), "the keeper holding \(lock)", got: held.joined(separator: ", "))
            } catch {
                keeper.stop()
                throw error
            }
            return keeper
        }
        defer { keeper.stop() }

        let second = SecondLaunch(root: s.root.url, support: support.url, folder: repo)
        defer { second.stop() }
        try await s.step("Launch Drakkar again with shop as its argument", within: launchLimit) {
            try second.start()
        } expect: {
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

    private static func requireKnownToLaunchServices(_ s: ScenarioContext) throws {
        let bundle = Bundle.main.bundleURL.standardizedFileURL
        try s.check(bundle.pathExtension == "app", "a run from Drakkar.app", got: bundle.path(percentEncoded: false))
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
}

/// Another launch of this app as the user starts it: no harness, the scenario's data folder, a folder as
/// its argument.
final class SecondLaunch {
    private let process = Process()
    private let root: URL

    init(root: URL, support: URL, folder: URL) {
        self.root = root
        let home = root.appending(path: "home", directoryHint: .notDirectory).path(percentEncoded: false)
        let current = ProcessInfo.processInfo.environment
        process.executableURL = Bundle.main.executableURL
        process.arguments = [folder.path(percentEncoded: false)]
        process.currentDirectoryURL = URL(filePath: "/", directoryHint: .isDirectory)
        // Only what a launch from a terminal would have, pointed into the root where a variable can say so.
        process.environment = [
            "DRAKKAR_SUPPORT_DIR": support.path(percentEncoded: false),
            "HOME": home,
            "ZDOTDIR": home,
            "PATH": current["PATH"] ?? "/usr/bin:/bin",
            "TMPDIR": current["TMPDIR"] ?? NSTemporaryDirectory(),
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
        ]
    }

    /// Starts it; its output goes to `second-launch.log` in the root.
    func start() throws {
        let log = root.appending(path: "second-launch.log")
        FileManager.default.createFile(atPath: log.path(percentEncoded: false), contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        process.standardOutput = handle
        process.standardError = handle
        process.standardInput = FileHandle.nullDevice
        try process.run()
    }

    var isRunning: Bool { process.isRunning }
    /// True when it ended by exiting rather than by a signal.
    var exited: Bool { !process.isRunning && process.terminationReason == .exit }
    var status: Int32 { process.isRunning ? -1 : process.terminationStatus }

    /// Ends it if it still runs: a launch left behind would outlive the scenario.
    func stop() {
        guard process.processIdentifier > 0, process.isRunning else { return }
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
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

    /// - Throws: ``ScenarioCheckFailure`` when this process has no open lock file at `lock` or the
    ///   keeper cannot start.
    init(lock: URL) throws(ScenarioCheckFailure) {
        guard let descriptor = Self.descriptor(of: lock) else {
            throw ScenarioCheckFailure(expected: "the lock file open in this process", actual: "not open")
        }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        // Only the lock goes along, as descriptor 3; nothing else this process has open.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        for target in Int32(0)...2 {
            posix_spawn_file_actions_addopen(&actions, target, "/dev/null", target == 0 ? O_RDONLY : O_WRONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, descriptor, 3)
        var child: pid_t = 0
        let arguments = ["/bin/sleep", Self.lifetime]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let result = posix_spawn(&child, "/bin/sleep", &actions, &attributes, &argv, [nil])
        guard result == 0 else {
            throw ScenarioCheckFailure(expected: "the lock keeper started", actual: String(cString: strerror(result)))
        }
        pid = child
    }

    /// Ends the keeper and waits for it, so it leaves no process behind.
    func stop() {
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, 0)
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
