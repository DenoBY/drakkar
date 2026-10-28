import Darwin
import Foundation
import Testing

@testable import DrakkarServices

@Suite("SystemServerProbe")
struct ServerProbeTests {
    /// Runs `command` in the background as Claude Code's Bash tool does: in a shell whose `-c` script
    /// `eval`s it single-quoted.
    private func runInBackground(_ command: String) throws -> Process {
        let quoted = "'" + command.replacing("'", with: #"'"'"'"#) + "'"
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/zsh")
        shell.arguments = [
            "-c", "setopt NO_EXTENDED_GLOB 2>/dev/null || true && eval \(quoted) < /dev/null && pwd -P >| /dev/null",
        ]
        try shell.run()
        return shell
    }

    /// Ends `pid` and every process under it.
    private func end(_ pid: Int32) {
        var buffer = [pid_t](repeating: 0, count: 64)
        let count = buffer.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, Int32($0.count)) }
        for child in buffer.prefix(Int(max(count, 0))) where child > 0 { end(child) }
        kill(pid, SIGKILL)
    }

    /// The commands of `commands` that listen on a port of their own under `pid`.
    private static func listening(_ probe: SystemServerProbe, _ commands: [String: String], under pid: Int32) async
        -> Set<String>
    {
        Set(await probe.activity(of: commands, under: pid).filter(\.value.listens).keys)
    }

    /// A dev server: listens on the first free port of 127.0.0.1 from 18000, below the temporary ports.
    ///
    /// Tests run side by side: each takes the first port no other has bound.
    private static let listenOnFixedPort = """
        /usr/bin/python3 -c 'import socket, time
        s = socket.socket()
        for p in range(18000, 19000):
            try:
                s.bind(("127.0.0.1", p)); break
            except OSError:
                pass
        s.listen(); time.sleep(60)'
        """

    @Test("A command whose process, or one it started, listens on a TCP port is a server; one that does not is not")
    func findsServers() async throws {
        let server = Self.listenOnFixedPort + #"; echo "it's over""#
        let quiet = "sleep 60; echo 'done'"
        let shells = try [runInBackground(server), runInBackground(quiet)]
        defer { for shell in shells { end(shell.processIdentifier) } }
        let commands = ["srv": server, "slp": quiet, "gone": "make lint"]

        let probe = SystemServerProbe()
        var found: Set<String> = []
        // python takes a moment to start and bind.
        for _ in 0..<100 where found.isEmpty {
            found = await Self.listening(probe, commands, under: getpid())
            if found.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(found == ["srv"])
        // Not under another process: the server's shell is not under the quiet one's.
        #expect(await Self.listening(probe, commands, under: shells[1].processIdentifier).isEmpty)
    }

    @Test("A command does not take the shell of a longer one that holds it, nor a server for being one")
    func takesClosestProcess() async throws {
        let listen = Self.listenOnFixedPort
        let tests = "sleep 61"
        let both = "\(tests) & \(listen)"
        let shells = try [runInBackground(tests), runInBackground(both)]
        defer { for shell in shells { end(shell.processIdentifier) } }

        let probe = SystemServerProbe()
        var found: Set<String> = []
        for _ in 0..<100 where found.isEmpty {
            found = await Self.listening(probe, ["tests": tests, "both": both], under: getpid())
            if found.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(found == ["both"])
        // Alone, it still takes its own shell, the one with the fewest other words.
        #expect(await Self.listening(probe, ["tests": tests], under: getpid()).isEmpty)
    }

    @Test("Tests that listen on a port the system gave them run no server; next to a server's own port they do")
    func temporaryPortIsNoServer() async throws {
        let tests =
            #"/usr/bin/python3 -c 'import socket, time; s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(); time.sleep(60)'; echo tests"#
        let both = "\(Self.listenOnFixedPort) & \(tests)"
        let shells = try [runInBackground(tests), runInBackground(both)]
        defer { for shell in shells { end(shell.processIdentifier) } }

        let probe = SystemServerProbe()
        var found: Set<String> = []
        for _ in 0..<100 where found.isEmpty {
            found = await Self.listening(probe, ["tests": tests, "both": both], under: getpid())
            if found.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(found == ["both"])
        // Its socket listens by now, on a port of the system's range.
        for _ in 0..<5 {
            #expect(await Self.listening(probe, ["tests": tests], under: getpid()).isEmpty)
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test("The processor time of a command counts its processes: one that works uses more, one that sleeps none")
    func processorTime() async throws {
        let busy = #"/usr/bin/python3 -c 'while True: pass'; echo busy"#
        let quiet = "sleep 60; echo quiet"
        let shells = try [runInBackground(busy), runInBackground(quiet)]
        defer { for shell in shells { end(shell.processIdentifier) } }
        let commands = ["busy": busy, "quiet": quiet]

        let probe = SystemServerProbe()
        let first = await probe.activity(of: commands, under: getpid())
        try await Task.sleep(for: .milliseconds(500))
        let second = await probe.activity(of: commands, under: getpid())
        let worked = try #require(second["busy"]).processorTime - (first["busy"]?.processorTime ?? .zero)
        #expect(worked >= .milliseconds(100))
        #expect(try #require(second["quiet"]).processorTime < .milliseconds(100))
        #expect(second.values.allSatisfy { !$0.listens })
    }

    @Test("The system's range for temporary ports is read, or the one macOS uses by default")
    func temporaryPorts() {
        let range = SystemServerProbe.temporaryPorts()
        #expect(range.lowerBound > 1024)
        #expect(range.upperBound <= 65535)
    }

    @Test("Words compare without quotes and backslashes, whole words only")
    func words() {
        let wrapper =
            #"source /Users/me/.claude/shell-snapshots/snapshot-zsh.sh 2>/dev/null || true && eval 'sleep 120; echo '"'"'it'"'"''"'"'s done'"'"'' < /dev/null && pwd -P >| /tmp/claude-4726-cwd"#
        let arguments = SystemServerProbe.words(wrapper)
        #expect(arguments.contains(SystemServerProbe.words("sleep 120; echo 'it''s done'")))
        #expect(arguments.contains(SystemServerProbe.words("sleep  120;\necho its done")))
        #expect(!arguments.contains(SystemServerProbe.words("leep 120")))
        #expect(!arguments.contains(SystemServerProbe.words("sleep 12")))
        #expect(SystemServerProbe.words(" \n ").isEmpty)
    }
}
