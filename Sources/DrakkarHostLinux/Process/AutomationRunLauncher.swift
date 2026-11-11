import DrakkarHost
import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Runs each run of a server's automations in a process of its own, `drakkar-host automation-run --run <id>`, in a
/// transient systemd scope of its own where the user's systemd answers.
///
/// As with sessions (`SessionLauncher`), the daemon's unit stopping, a newer build's handover, its memory limit or an
/// OOM kill of it do not reach the run: its programs are the process's children, its output goes to the run's file,
/// and the next daemon follows it by its lock. Without a user systemd to talk to the process only leaves the
/// daemon's session, and the log says why.
package final class AutomationRunLauncher: AutomationRunProcesses {
    /// How often a daemon tries a run's lock that another holds a moment, settling what the run left.
    private static let lockRetry = Duration.milliseconds(20)

    private let program: String
    private let folder: URL
    private let log: any HostLog
    private let systemd: SystemdLookup
    /// The runs' processes this daemon started, its children until they end.
    private let children = Mutex<[UUID: (pid: pid_t, end: Task<Int32, Never>)]>([:])
    /// The runs this daemon holds, settling what their processes left: their lock files name no live process.
    private let held = Mutex<Set<UUID>>([])

    /// - Parameters:
    ///   - program: This binary, which the run's process is.
    ///   - folder: The data folder of the automations.
    ///   - log: Where the way runs start, and why, is told.
    package init(program: String, dataFolder folder: URL, log: any HostLog) {
        self.program = program
        self.folder = folder
        self.log = log
        systemd = SystemdLookup(log: log)
    }

    package func start(_ run: UUID) async throws(AutomationRunStartFailure) {
        let arguments = Self.arguments(program: program, run: run, systemdRun: await systemd.systemdRun())
        let pid: pid_t
        do {
            pid = try Spawn.start(arguments)
        } catch {
            throw AutomationRunStartFailure(String(describing: error))
        }
        // The daemon's child to its end (`systemd-run --scope` becomes the run's process): unreaped, it would stay a
        // zombie of the daemon's.
        children.withLock { $0[run] = (pid, Task { await Spawn.exit(of: pid) }) }
    }

    /// The command that starts a run's process: in a scope of its own named by the run with `systemd-run`, as it is
    /// without.
    static func arguments(program: String, run: UUID, systemdRun: String?) -> [String] {
        let id = run.uuidString.lowercased()
        let own = [program, AutomationRunCommand.name, "--run", id]
        guard let systemdRun else { return own }
        return [systemdRun, "--user", "--scope", "--collect", "--quiet", "--unit=drakkar-automation-\(id)", "--"] + own
    }

    package func claim(_ run: UUID) async -> AutomationRunClaim? {
        let lock = AutomationRunProcessFiles.lock(of: run, inDataFolder: folder)
        // The process removes its run's folder only once the run is settled; nothing holds a run without one.
        guard Self.folderExists(of: lock) else { return .free }
        let path = lock.path(percentEncoded: false)
        do {
            guard let descriptor = try HostFolder.tryLock(path) else { return nil }
            return claim(run, descriptor)
        } catch {
            log.error("A run's lock does not open", detail: String(describing: error))
            return .free
        }
    }

    package func claimAtEnd(_ run: UUID) async -> AutomationRunClaim {
        if let child = children.withLock({ $0[run] }) {
            _ = await child.end.value
            children.withLock { _ = $0.removeValue(forKey: run) }
        } else if let descriptor = await Self.waitForLock(lockPath(of: run)) {
            return claim(run, descriptor)
        }
        // Another daemon may hold it a moment, as it settles what the process could not.
        while true {
            if let claim = await claim(run) { return claim }
            if Task.isCancelled { return .free }
            try? await Task.sleep(for: Self.lockRetry)
        }
    }

    package func stop(_ run: UUID) {
        if let pid = children.withLock({ $0[run]?.pid }) {
            kill(pid, AutomationRunCommand.stopSignal)
            return
        }
        // A lock this daemon holds names a process that ended.
        guard !held.withLock({ $0.contains(run) }) else { return }
        let path = lockPath(of: run)
        guard let bytes = try? POSIX.readAll(path),
            let line = String(bytes: bytes.prefix { $0 != UInt8(ascii: "\n") }, encoding: .utf8),
            let pid = Int32(line), pid > 0
        else { return }
        // The pid is the run's only while its lock is held: a free lock names a process that ended.
        do {
            if let descriptor = try HostFolder.tryLock(path) {
                POSIX.closeDescriptor(descriptor)
            } else {
                kill(pid, AutomationRunCommand.stopSignal)
            }
        } catch {
            log.error("A run's lock does not open", detail: String(describing: error))
        }
    }

    private func lockPath(of run: UUID) -> String {
        AutomationRunProcessFiles.lock(of: run, inDataFolder: folder).path(percentEncoded: false)
    }

    /// Whether the folder of `file` is there.
    static func folderExists(of file: URL) -> Bool {
        var status = stat()
        return stat(file.deletingLastPathComponent().path(percentEncoded: false), &status) == 0
            && status.st_mode & S_IFMT == S_IFDIR
    }

    private func claim(_ run: UUID, _ descriptor: Int32) -> AutomationRunClaim {
        held.withLock { _ = $0.insert(run) }
        return AutomationRunClaim {
            self.held.withLock { _ = $0.remove(run) }
            POSIX.closeDescriptor(descriptor)
        }
    }

    /// Waits on a thread of its own until nothing else holds the lock at `path`, then holds it.
    ///
    /// - Returns: Its descriptor; `nil` when it does not open, as when the run's folder is gone.
    private static func waitForLock(_ path: String) async -> Int32? {
        let descriptor = POSIX.openDescriptor(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0)
        guard descriptor >= 0 else { return nil }
        let held = await BlockingThread.run {
            while flock(descriptor, LOCK_EX) != 0 {
                guard errno == EINTR else { return false }
            }
            return true
        }
        guard held == true else {
            POSIX.closeDescriptor(descriptor)
            return nil
        }
        return descriptor
    }
}

/// `drakkar-host automation-run --run <id>`: one run of an automation in a process of its own, which the daemon
/// starts and the next daemon follows.
package enum AutomationRunCommand {
    /// The subcommand's name.
    package static let name = "automation-run"
    /// The signal of the user's Stop, which the daemon sends: a SIGTERM or SIGINT comes from the system.
    static let stopSignal = SIGUSR1

    /// Runs the run to its end, holding its lock for the process's life, its pid written in it.
    ///
    /// - Parameters:
    ///   - run: The run, whose record and start file the scheduler wrote.
    ///   - parts: What the run works with, as the daemon's scheduler.
    /// - Returns: The exit status: 0 once the run is settled or no longer waits for this process, 1 when its lock
    ///   cannot be had.
    package static func run(_ run: UUID, parts: AutomationRunnerParts) async -> Int32 {
        // The user's Stop, from the daemon, and the system's; from here on, before the run starts.
        let (stops, stop) = AsyncStream.makeStream(of: AutomationRunStopCause.self)
        Signals.handle([stopSignal, SIGTERM, SIGINT]) { signal in
            stop.yield(signal == stopSignal ? .user : .processStopped)
        }
        signal(SIGPIPE, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        setsid()
        let file = AutomationRunProcessFiles.lock(of: run, inDataFolder: parts.folder)
        // A daemon settled the run without its process before it started, and removed its folder.
        guard AutomationRunLauncher.folderExists(of: file) else { return 0 }
        let path = file.path(percentEncoded: false)
        let lock: Int32
        do {
            lock = try await HostFolder.lockWithoutBlocking(path)
        } catch {
            parts.log.error("A run's lock cannot be had", detail: String(describing: error))
            return 1
        }
        let pid = Array("\(getpid())\n".utf8)
        if ftruncate(lock, 0) != 0 || pwrite(lock, pid, pid.count, 0) != pid.count {
            parts.log.error("A run's process could not write its pid", detail: String(cString: strerror(errno)))
        }
        _ = await AutomationRunSupervisor(parts: parts).run(run, stops: stops)
        // The lock goes with the process, after its run's folder.
        return 0
    }
}

/// Whether the user's systemd answers, asked once.
private actor SystemdLookup {
    private let log: any HostLog
    private var answer: String??

    init(log: any HostLog) {
        self.log = log
    }

    func systemdRun() async -> String? {
        if let answer { return answer }
        let found: String?
        switch await SessionLauncher.userSystemd() {
        case .available(let systemdRun):
            found = systemdRun
        case .unavailable(let reason):
            log.info("Automations' runs start without scopes of their own: \(reason).")
            found = nil
        }
        answer = .some(found)
        return found
    }
}
