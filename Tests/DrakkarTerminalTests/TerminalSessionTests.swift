import Darwin
import Testing

@testable import DrakkarTerminal

/// The process session of a terminal counts only while Drakkar started its leader, as it starts a terminal's own.
struct TerminalSessionTests {
    @Test("A session led by a child of this process is the terminal's; one a grandchild leads is not")
    func sessionLedByAChild() throws {
        let child = try Self.spawnInOwnSession("echo $$; exec sleep 30")
        defer { Self.end(child.pid) }
        #expect(TerminalView.session(inFront: child.pid) == child.pid)

        let grandchild = try Self.spawnInOwnSession(
            #"exec perl -MPOSIX -e '$| = 1; if (fork) { sleep 30 } else { POSIX::setsid(); print "$$\n"; sleep 30 }'"#
        )
        defer { Self.end(grandchild.pid) }
        let leader = grandchild.printed
        defer { Self.end(leader) }
        #expect(getsid(leader) == leader)
        #expect(TerminalView.session(inFront: leader) == nil)
    }

    private static func end(_ pid: pid_t) {
        kill(pid, SIGKILL)
        var status: Int32 = 0
        waitpid(pid, &status, WNOHANG)
    }

    /// Starts `script` in `/bin/sh` in a new session and returns it with the pid it printed first.
    private static func spawnInOwnSession(_ script: String) throws -> (pid: pid_t, printed: pid_t) {
        var pipe: [Int32] = [0, 0]
        try #require(Darwin.pipe(&pipe) == 0)
        defer { close(pipe[0]) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, pipe[1], 1)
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
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while read(pipe[0], &byte, 1) == 1, byte != UInt8(ascii: "\n") { line.append(byte) }
        let printed = try #require(Int32(String(validating: line, as: UTF8.self) ?? ""))
        return (pid, printed)
    }
}
