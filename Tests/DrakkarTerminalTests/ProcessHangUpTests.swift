import Darwin
import Testing

@testable import DrakkarTerminal

/// A hang-up of a terminal's program, on a real program in a session of its own as a terminal's shell is.
struct ProcessHangUpTests {
    @Test("A program that ignores SIGHUP gets SIGKILL after the grace, with nothing of the terminal kept")
    func ignoredHangUpEndsInKill() async throws {
        let pid = try Self.spawnInOwnSession("trap '' HUP; echo ready; exec sleep 3600")
        let task = try #require(ProcessHangUp.hangUp(pid, grace: .zero))
        await task.value
        // A no-op on a killed program; one the SIGKILL missed ends with SIGTERM and fails the test, not hangs it.
        kill(pid, SIGTERM)
        var status: Int32 = 0
        #expect(waitpid(pid, &status, 0) == pid)
        #expect(status & 0x7F == SIGKILL)
    }

    /// Starts `script` in `/bin/sh` in a new session and returns once it prints a line, its signals set by then.
    private static func spawnInOwnSession(_ script: String) throws -> pid_t {
        var pipe: [Int32] = [0, 0]
        try #require(Darwin.pipe(&pipe) == 0)
        defer { close(pipe[0]) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pipe[1], 1)
        posix_spawn_file_actions_addinherit_np(&actions, 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let arguments = ["/bin/sh", "-c", script]
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, environ)
        close(pipe[1])
        try #require(spawned == 0)
        var byte: UInt8 = 0
        try #require(read(pipe[0], &byte, 1) == 1)
        return pid
    }
}
