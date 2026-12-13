import CDrakkarPTY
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

/// Starts programs with `drakkar_spawn`, whose child is C until it runs the program: Swift must not call `fork()`.
package enum Spawn {
    /// How a program starts besides its arguments and environment.
    struct Options {
        /// The folder it starts in, `nil` for the host's.
        var directory: String?
        /// The descriptors that become its stdin, stdout and stderr, `nil` for `/dev/null`.
        var stdin: Int32?
        var stdout: Int32?
        var stderr: Int32?
        /// The path of a pseudo-terminal's other end: the program, in a session of its own, gets it as its stdio
        /// and controlling terminal.
        var terminal: String?
        /// A process group of its own, which a stop of the whole group reaches.
        var ownGroup = false
    }

    /// Starts a program with stdin, stdout and stderr on `/dev/null`, the signals the host handles or ignores
    /// back to their defaults, and none blocked.
    ///
    /// The child closes every other descriptor before it runs the program, one another thread opens meanwhile
    /// included, so the program gets none of the host's: a daemon that kept the ssh channel's pipes would hold the
    /// connection open.
    ///
    /// - Parameters:
    ///   - arguments: The program, an absolute path or a name looked up on `PATH`, then its arguments.
    ///   - environment: `NAME=value` entries; `nil` for this process's.
    /// - Returns: The child's pid.
    /// - Throws: `SystemError` when the program cannot be started.
    package static func start(_ arguments: [String], environment: [String]? = nil) throws(SystemError) -> pid_t {
        try start(arguments, environment: environment, options: Options())
    }

    /// Starts a program as ``start(_:environment:)`` does, with its own folder, stdio and process group.
    static func start(_ arguments: [String], environment: [String]?, options: Options) throws(SystemError) -> pid_t {
        guard let program = arguments.first else { throw SystemError("drakkar_spawn", path: nil, reason: "no program") }
        let environment = environment ?? ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        let path = strdup(program)
        let directory = options.directory.map { strdup($0) }
        let terminal = options.terminal.map { strdup($0) }
        defer {
            for pointer in argv + envp + [path, directory ?? nil, terminal ?? nil] { free(pointer) }
        }
        var pid: pid_t = 0
        let status = argv.withUnsafeBufferPointer { argv in
            envp.withUnsafeBufferPointer { envp in
                var request = drakkar_spawn_request(
                    program: path,
                    argv: argv.baseAddress,
                    envp: envp.baseAddress,
                    directory: directory.flatMap { UnsafePointer($0) },
                    stdin_fd: options.stdin ?? -1,
                    stdout_fd: options.stdout ?? -1,
                    stderr_fd: options.stderr ?? -1,
                    terminal: terminal.flatMap { UnsafePointer($0) },
                    new_session: options.terminal == nil ? 0 : 1,
                    new_group: options.ownGroup ? 1 : 0,
                    search_path: program.hasPrefix("/") ? 0 : 1
                )
                return drakkar_spawn(&request, &pid)
            }
        }
        guard status == 0 else { throw SystemError("drakkar_spawn", path: program, code: status) }
        return pid
    }

    /// Replaces this process with the program of `arguments`, found on the `PATH` of `environment`: its standard
    /// streams stay this process's own.
    ///
    /// - Parameters:
    ///   - arguments: The program, an absolute path or a name, then its arguments.
    ///   - environment: `NAME=value` entries, all the program gets.
    /// - Throws: `SystemError` when the program could not be run; it returns only then.
    package static func become(_ arguments: [String], environment: [String]) throws(SystemError) {
        guard let name = arguments.first else { throw SystemError("execve", path: nil, reason: "no program") }
        let path = environment.first { $0.hasPrefix("PATH=") }.map { String($0.dropFirst("PATH=".count)) }
        let program = name.contains("/") ? name : Executables.find(name, in: path) ?? name
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        execve(program, argv, envp)
        throw SystemError("execve", path: program)
    }

    /// Runs a program to its end, its output on `/dev/null`.
    ///
    /// One that runs past `timeout`, or whose caller is cancelled, gets SIGTERM, and SIGKILL after `grace`.
    ///
    /// - Returns: Its exit status.
    /// - Throws: `SystemError` when it cannot be started.
    package static func run(
        _ arguments: [String],
        timeout: Duration = .seconds(30),
        grace: Duration = .seconds(2)
    ) async throws(SystemError) -> Int32 {
        let pid = try start(arguments)
        let stop = DelayedStop(of: pid, grace: grace)
        stop.after(timeout)
        defer { stop.cancel() }
        return await withTaskCancellationHandler {
            await exit(of: pid)
        } onCancel: {
            stop.after(.zero)
        }
    }

    /// Waits for a child to end, on a thread of its own: `waitpid` blocks.
    ///
    /// - Returns: Its exit status, or 128 plus the signal that ended it.
    package static func exit(of pid: pid_t) async -> Int32 {
        // A task of its own: a cancelled caller's wait would end before the child's, and leave it unreaped.
        await Task { await BlockingThread.run { waitBlocking(pid) } ?? 127 }.value
    }

    private static func waitBlocking(_ pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            guard errno == EINTR else { return 127 }
        }
        // WIFEXITED and WEXITSTATUS are macros Swift does not import.
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    /// The path of this process's program, through `/proc`: a relative or `PATH` name would not do for a
    /// program started from elsewhere.
    package static var ownProgram: String? {
        POSIX.readLink("/proc/self/exe")
    }
}

/// The stop of a program ``Spawn/run(_:timeout:grace:)`` runs: SIGTERM after a delay, then SIGKILL after the grace.
private final class DelayedStop: Sendable {
    private let pid: pid_t
    private let grace: Duration
    private let pending = Mutex<Task<Void, any Error>?>(nil)

    init(of pid: pid_t, grace: Duration) {
        self.pid = pid
        self.grace = grace
    }

    /// Stops the program after `delay`, in place of a stop set before.
    func after(_ delay: Duration) {
        let pid = pid
        let grace = grace
        pending.withLock { pending in
            pending?.cancel()
            pending = Task {
                try await Task.sleep(for: delay)
                kill(pid, SIGTERM)
                try await Task.sleep(for: grace)
                kill(pid, SIGKILL)
            }
        }
    }

    /// Sends no more signals: a pid waited for may be another program's by now.
    func cancel() {
        pending.withLock { $0?.cancel() }
    }
}
