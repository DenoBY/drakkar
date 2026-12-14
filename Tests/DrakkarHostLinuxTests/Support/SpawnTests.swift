import Dispatch
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

/// How a Linux host starts a program: only its stdio, every signal at its default.
@Suite(.hangGuard)
struct SpawnTests {
    /// Tells the threads that open descriptors to stop.
    private final class Stop: Sendable {
        private let flag = Atomic(false)
        var isSet: Bool { flag.load(ordering: .relaxed) }
        func set() { flag.store(true, ordering: .relaxed) }
    }

    /// The pipes and sockets the process `pid` holds above stderr, as `/proc` lists them.
    private static func foreignDescriptors(of pid: pid_t) -> [String] {
        let folder = "/proc/\(pid)/fd"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.compactMap { name in
            guard let fd = Int32(name), fd > 2, let target = POSIX.readLink("\(folder)/\(name)"),
                target.hasPrefix("pipe:") || target.hasPrefix("socket:")
            else { return nil }
            return "\(fd) \(target)"
        }
    }

    @Test("A program gets none of the host's descriptors, though other threads open some without close-on-exec")
    func noDescriptorOpenedMeanwhile() {
        let stop = Stop()
        let openers = DispatchGroup()
        // As SwiftNIO accepts connections: without close-on-exec, at any moment.
        for _ in 0..<4 {
            DispatchQueue.global().async(group: openers) {
                while !stop.isSet {
                    var ends: [Int32] = [-1, -1]
                    guard pipe(&ends) == 0 else { continue }
                    let socket = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
                    close(ends[0])
                    close(ends[1])
                    if socket >= 0 { close(socket) }
                }
            }
        }
        let found = Mutex<[String]>([])
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            for _ in 0..<100 {
                do {
                    let pid = try Spawn.start(["/bin/sleep", "60"])
                    let foreign = Self.foreignDescriptors(of: pid)
                    kill(pid, SIGKILL)
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                    if !foreign.isEmpty { found.withLock { $0.append("inherited \(foreign)") } }
                } catch {
                    found.withLock { $0.append("\(error)") }
                }
            }
        }
        stop.set()
        openers.wait()
        let problems = found.withLock { $0 }
        #expect(problems.isEmpty, "\(problems.count) of 800 starts: \(problems.prefix(5))")
    }

    @Test("A name is found on PATH; the program starts in its folder with its stdout, no signal ignored or blocked")
    func startsAsAsked() async throws {
        var ends: [Int32] = [-1, -1]
        try #require(pipe(&ends) == 0)
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        defer { close(ends[0]) }
        // What the host ignores and what the starting thread blocks go back to their defaults.
        let ignored = signal(SIGUSR2, SIG_IGN)
        defer { signal(SIGUSR2, ignored) }
        var blocked = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGUSR1)
        var kept = sigset_t()
        pthread_sigmask(SIG_BLOCK, &blocked, &kept)
        var options = Spawn.Options()
        options.directory = "/proc"
        options.stdout = ends[1]
        let started: Result<pid_t, SystemError>
        do {
            // grep in the shell's place, not its child: dash blocks every signal while it vforks a command.
            started = .success(
                try Spawn.start(
                    ["sh", "-c", "pwd; exec grep -E '^Sig(Blk|Ign)' /proc/self/status"],
                    environment: nil,
                    options: options
                )
            )
        } catch {
            started = .failure(error)
        }
        // Before any suspension: the mask is this thread's.
        pthread_sigmask(SIG_SETMASK, &kept, nil)
        close(ends[1])
        let pid = try started.get()
        #expect(await Spawn.exit(of: pid) == 0)
        let output = try #require(String(bytes: try POSIX.readAll(ends[0], path: "stdout"), encoding: .utf8))
        #expect(output == "/proc\nSigBlk:\t0000000000000000\nSigIgn:\t0000000000000000\n", "\(output)")
    }

    @Test("A run whose caller gives up ends its program with SIGKILL when SIGTERM does not")
    func cancelledRunKillsAfterTheGrace() async throws {
        let folder = try TempFolder()
        let ready = folder.url.appending(path: "ready").path(percentEncoded: false)
        let run = Task {
            try await Spawn.run(
                ["/bin/sh", "-c", #"trap '' TERM; : > "$0"; while :; do sleep 0.1; done"#, ready],
                timeout: .seconds(600),
                grace: .milliseconds(200)
            )
        }
        #expect(await eventually { FileManager.default.fileExists(atPath: ready) })
        run.cancel()
        #expect(try await run.value == 128 + SIGKILL)
    }

    @Test("A program that is not on PATH does not start")
    func missingProgram() {
        let error = #expect(throws: SystemError.self) { try Spawn.start(["drakkar-no-such-program"]) }
        #expect(error?.code == ENOENT)
    }
}
