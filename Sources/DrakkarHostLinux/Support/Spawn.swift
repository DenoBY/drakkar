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

/// Starts programs with `posix_spawn`: Swift must not call `fork()`.
package enum Spawn {
    /// Starts a program with stdin, stdout and stderr on `/dev/null`, the signals the host handles or ignores
    /// back to their defaults, and none blocked.
    ///
    /// Every other descriptor of the host is opened close-on-exec, so the program gets none of them: a daemon
    /// that kept the ssh channel's pipes would hold the connection open.
    ///
    /// - Parameters:
    ///   - arguments: The program, an absolute path or a name looked up on `PATH`, then its arguments.
    ///   - environment: `NAME=value` entries; `nil` for this process's.
    /// - Returns: The child's pid.
    /// - Throws: `SystemError` when the program cannot be started.
    package static func start(_ arguments: [String], environment: [String]? = nil) throws(SystemError) -> pid_t {
        guard let program = arguments.first else { throw SystemError("posix_spawn", path: nil, reason: "no program") }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for number in [SIGPIPE, SIGHUP, SIGTERM, SIGINT] { sigaddset(&defaults, number) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        // The threads Swift's runtime and Dispatch run on block most signals, and a child inherits the mask of
        // the thread that starts it: a program started so would never see SIGTERM or SIGHUP.
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        let environment = environment ?? ProcessInfo.processInfo.environment.map { "\($0.key)=\($0.value)" }
        let argv = arguments.map { strdup($0) } + [nil]
        let envp = environment.map { strdup($0) } + [nil]
        defer {
            for pointer in argv + envp { free(pointer) }
        }
        var pid: pid_t = 0
        let status = argv.withUnsafeBufferPointer { argv in
            envp.withUnsafeBufferPointer { envp in
                program.hasPrefix("/")
                    ? posix_spawn(&pid, program, &actions, &attributes, argv.baseAddress, envp.baseAddress)
                    : posix_spawnp(&pid, program, &actions, &attributes, argv.baseAddress, envp.baseAddress)
            }
        }
        guard status == 0 else { throw SystemError("posix_spawn", path: program, code: status) }
        return pid
    }

    /// Runs a program to its end, its output on `/dev/null`.
    ///
    /// One that runs past `timeout`, or whose caller is cancelled, gets SIGTERM, and SIGKILL a little later.
    ///
    /// - Returns: Its exit status.
    /// - Throws: `SystemError` when it cannot be started.
    package static func run(_ arguments: [String], timeout: Duration = .seconds(30)) async throws(SystemError) -> Int32
    {
        let pid = try start(arguments)
        let timer = Task {
            try await Task.sleep(for: timeout)
            kill(pid, SIGTERM)
            try await Task.sleep(for: .seconds(2))
            kill(pid, SIGKILL)
        }
        defer { timer.cancel() }
        return await withTaskCancellationHandler {
            await exit(of: pid)
        } onCancel: {
            kill(pid, SIGTERM)
        }
    }

    /// Waits for a child to end, on a thread of its own: `waitpid` blocks.
    ///
    /// - Returns: Its exit status, or 128 plus the signal that ended it.
    package static func exit(of pid: pid_t) async -> Int32 {
        await BlockingThread.run { waitBlocking(pid) } ?? 127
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
