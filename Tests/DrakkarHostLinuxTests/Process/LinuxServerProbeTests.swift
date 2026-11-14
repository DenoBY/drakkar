import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostLinux

/// Which background commands of an agent serve, as `/proc` tells: the same answers as macOS's probe.
@Suite(.hangGuard)
struct LinuxServerProbeTests {
    /// Runs `command` in the background as Claude Code's Bash tool does: in a shell whose `-c` script `eval`s it
    /// single-quoted.
    private func runInBackground(_ command: String) throws -> Process {
        let quoted = "'" + command.replacing("'", with: #"'"'"'"#) + "'"
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", "eval \(quoted) < /dev/null && pwd -P > /dev/null"]
        try shell.run()
        return shell
    }

    /// Ends `pid` and every process under it.
    private func end(_ pid: Int32) {
        let parents = ProcTable().snapshot().parents
        func end(_ pid: Int32) {
            for (child, parent) in parents where parent == pid { end(child) }
            kill(pid, SIGKILL)
        }
        end(pid)
    }

    /// The commands of `commands` that listen on a port of their own under `pid`.
    private static func listening(_ probe: LinuxServerProbe, _ commands: [String: String], under pid: Int32) async
        -> Set<String>
    {
        Set(await probe.activity(of: commands, under: pid).filter(\.value.listens).keys)
    }

    /// Listens on 127.0.0.1 until the shell that started it is gone: on `port`, or without one on the first free
    /// port from 18000, below the temporary ports. perl: the image of the Linux checks has no python or nc.
    private static func listen(on port: Int? = nil) -> String {
        let local = port.map(String.init) ?? "$p"
        let socket = #"IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => \#(local), Listen => 5)"#
        let bind = port == nil ? "for $p (18000..18999) { $s = \(socket) and last }" : "$s = \(socket);"
        return "perl -MIO::Socket::INET -e '\(bind) $pp = getppid(); sleep 1 while getppid() == $pp'"
    }

    @Test func aCommandWhoseProcessOrOneItStartedListensIsAServerOneThatDoesNotIsNot() async throws {
        let server = Self.listen() + #"; echo "it's over""#
        let quiet = "sleep 60; echo 'done'"
        let shells = try [runInBackground(server), runInBackground(quiet)]
        defer { for shell in shells { end(shell.processIdentifier) } }
        let commands = ["srv": server, "slp": quiet, "gone": "make lint"]

        let probe = LinuxServerProbe()
        var found: Set<String> = []
        // perl takes a moment to start and bind.
        #expect(
            await eventually {
                found = await Self.listening(probe, commands, under: getpid())
                return !found.isEmpty
            }
        )
        #expect(found == ["srv"])
        #expect(await probe.activity(of: commands, under: getpid()).keys.sorted() == ["slp", "srv"])
        // Not under another process: the server's shell is not under the quiet one's.
        #expect(await Self.listening(probe, commands, under: shells[1].processIdentifier).isEmpty)
    }

    @Test func aCommandDoesNotTakeTheShellOfALongerOneThatHoldsItNorAServerForBeingOne() async throws {
        let listen = Self.listen()
        let tests = "sleep 61"
        let both = "\(tests) & \(listen)"
        let shells = try [runInBackground(tests), runInBackground(both)]
        defer { for shell in shells { end(shell.processIdentifier) } }

        let probe = LinuxServerProbe()
        var found: Set<String> = []
        #expect(
            await eventually {
                found = await Self.listening(probe, ["tests": tests, "both": both], under: getpid())
                return !found.isEmpty
            }
        )
        #expect(found == ["both"])
        // Alone, it still takes its own shell, the one with the fewest other words.
        #expect(await Self.listening(probe, ["tests": tests], under: getpid()).isEmpty)
    }

    @Test func testsThatListenOnAPortTheSystemGaveThemRunNoServerNextToAServersOwnPortTheyDo() async throws {
        let tests = Self.listen(on: 0) + "; echo tests"
        let both = "\(Self.listen()) & \(tests)"
        let shells = try [runInBackground(tests), runInBackground(both)]
        defer { for shell in shells { end(shell.processIdentifier) } }

        let probe = LinuxServerProbe()
        var found: Set<String> = []
        #expect(
            await eventually {
                found = await Self.listening(probe, ["tests": tests, "both": both], under: getpid())
                return !found.isEmpty
            }
        )
        #expect(found == ["both"])
        // The tests' own socket listens by now, the one beside the server's having bound first or not: wait for it.
        let shell = shells[0].processIdentifier
        #expect(await eventually { Self.listensOnATemporaryPort(under: shell) })
        #expect(await Self.listening(probe, ["tests": tests], under: getpid()).isEmpty)
    }

    @Test func aServerOnAPortOfTheAgentsWorkspaceBlockServesThoughTheTemporaryPortsHoldIt() async throws {
        // Linux's temporary ports hold every workspace block; a block of its own for each run of the test.
        let temporary = LinuxServerProbe.temporaryPorts()
        let base = Int.random(in: 4100...4899) * 10
        try #require(temporary.contains(base))
        let listen =
            #"perl -MIO::Socket::INET -e 'for $p ($ENV{DRAKKAR_PORT_BASE} .. $ENV{DRAKKAR_PORT_BASE} + 9) { "#
            + #"$s = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => $p, Listen => 5) and last } "#
            + "$pp = getppid(); sleep 1 while getppid() == $pp'"
        let block = ["DRAKKAR_PORT_BASE": "\(base)", "DRAKKAR_PORT_COUNT": "10", "PATH": "/usr/bin:/bin"]
        let agents = try [
            agent(running: listen, environment: block), agent(running: listen, environment: ["PATH": "/usr/bin:/bin"]),
        ]
        defer { for agent in agents { end(agent.processIdentifier) } }

        let probe = LinuxServerProbe()
        let ownBlock = agents[0].processIdentifier
        #expect(await eventually { await Self.listening(probe, ["dev": listen], under: ownBlock) == ["dev"] })
        // Without the block, the same server's port is one of the system's temporary ports: once it listens, no server.
        let noBlock = agents[1].processIdentifier
        #expect(await eventually { Self.listensOnATemporaryPort(under: noBlock) })
        #expect(await Self.listening(probe, ["dev": listen], under: noBlock).isEmpty)
    }

    /// An agent's process with `environment` that runs `command` in the background, as ``runInBackground(_:)``.
    private func agent(running command: String, environment: [String: String]) throws -> Process {
        let quoted = "'" + command.replacing("'", with: #"'"'"'"#) + "'"
        let script = "eval \(quoted) < /dev/null && pwd -P > /dev/null"
        let agent = Process()
        agent.executableURL = URL(filePath: "/bin/sh")
        agent.arguments = ["-c", #"sh -c "$1" & wait"#, "agent", script]
        agent.environment = environment
        try agent.run()
        return agent
    }

    /// Whether a process under `pid` listens on a port the system gave it, as `ss` would tell.
    private static func listensOnATemporaryPort(under pid: Int32) -> Bool {
        let parents = ProcTable().snapshot().parents
        let temporary = LinuxServerProbe.temporaryPorts()
        let tables = ["tcp", "tcp6"].compactMap { try? POSIX.readAll("/proc/net/\($0)") }
        let sockets = tables.reduce(into: [UInt64: Int]()) {
            $0.merge(LinuxServerProbe.listeningPorts(inTable: $1)) { first, _ in first }
        }
        var queue = [pid]
        while let next = queue.popLast() {
            queue += parents.filter { $0.value == next }.map(\.key)
            for name in POSIX.names(in: "/proc/\(next)/fd") {
                guard let target = POSIX.readLink("/proc/\(next)/fd/\(name)"), target.hasPrefix("socket:["),
                    let port = UInt64(target.dropFirst("socket:[".count).dropLast()).flatMap({ sockets[$0] })
                else { continue }
                if temporary.contains(port) { return true }
            }
        }
        return false
    }

    @Test func theProcessorTimeOfACommandCountsItsProcessesOneThatWorksUsesMoreOneThatSleepsNone() async throws {
        let busy = "perl -e '1 while 1'; echo busy"
        let quiet = "sleep 60; echo quiet"
        let shells = try [runInBackground(busy), runInBackground(quiet)]
        defer { for shell in shells { end(shell.processIdentifier) } }
        let commands = ["busy": busy, "quiet": quiet]

        let probe = LinuxServerProbe()
        let first = await probe.activity(of: commands, under: getpid())
        var worked = Duration.zero
        // The kernel counts processor time in ticks: wait for some, however loaded the run.
        #expect(
            await eventually {
                let now = await probe.activity(of: commands, under: getpid())
                worked = (now["busy"]?.processorTime ?? .zero) - (first["busy"]?.processorTime ?? .zero)
                return worked >= .milliseconds(100)
            }
        )
        let second = await probe.activity(of: commands, under: getpid())
        #expect(try #require(second["quiet"]).processorTime < .milliseconds(100))
        #expect(second.values.allSatisfy { !$0.listens })
    }

    @Test func theSystemsRangeForTemporaryPortsIsReadOrTheOneLinuxUsesByDefault() throws {
        let range = LinuxServerProbe.temporaryPorts()
        #expect(range.lowerBound > 1024)
        #expect(range.upperBound <= 65535)

        let folder = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-proc-\(UUID().uuidString)", directoryHint: .isDirectory)
        let file = folder.appending(path: "sys/net/ipv4/ip_local_port_range")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("20000\t29999\n".utf8).write(to: file)
        #expect(LinuxServerProbe.temporaryPorts(root: folder.path(percentEncoded: false)) == 20000...29999)
        try Data("garbage\n".utf8).write(to: file)
        #expect(LinuxServerProbe.temporaryPorts(root: folder.path(percentEncoded: false)) == 32768...60999)
    }

    @Test func listeningSocketsOfBothTablesAreTheirPortsByInodeOthersAreLeftOut() {
        let tcp = """
              sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
               0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 31337 1 0000000000000000 100 0 0 10 0
               1: 0100007F:A3B2 0100007F:1F90 01 00000000:00000000 00:00000000 00000000  1000        0 31338 1 0000000000000000 20 4 30 10 -1
               2: 00000000:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 0 1 0000000000000000 100 0 0 10 0

            """
        let tcp6 = """
              sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
               0: 00000000000000000000000000000000:1435 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 42424 1 0000000000000000 100 0 0 10 0

            """
        #expect(LinuxServerProbe.listeningPorts(inTable: Array(tcp.utf8)) == [31337: 8080])
        #expect(LinuxServerProbe.listeningPorts(inTable: Array(tcp6.utf8)) == [42424: 5173])
        #expect(LinuxServerProbe.listeningPorts(inTable: []).isEmpty)
    }

    @Test func processorTimeIsTheProcessesAndItsWaitedForChildrensUserAndSystemTime() {
        // utime 150, stime 50, cutime 30, cstime 20 ticks; the name holds a space and a parenthesis.
        let stat = "4242 (my (odd) name) S 1 4242 4242 0 -1 4194304 100 0 0 0 150 50 30 20 20 0 1 0 12345 0 0"
        #expect(LinuxServerProbe.processorTime(ofStat: Array(stat.utf8), ticksPerSecond: 100) == .milliseconds(2500))
        #expect(LinuxServerProbe.processorTime(ofStat: Array("4242 (short) S 1".utf8), ticksPerSecond: 100) == nil)
        #expect(LinuxServerProbe.processorTime(ofStat: Array(stat.utf8), ticksPerSecond: 0) == nil)
    }

    @Test func noProcessOrNoCommandTellsNothing() async {
        let probe = LinuxServerProbe()
        #expect(await probe.activity(of: ["srv": "npm run dev"], under: Int32.max).isEmpty)
        #expect(await probe.activity(of: [:], under: getpid()).isEmpty)
        #expect(await probe.activity(of: ["srv": "npm run dev"], under: 0).isEmpty)
    }
}
