import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The engine checks the background shells of an agent that waits for them for servers on every host, each by its
/// own system's probe: macOS's in this process on a Mac, `/proc`'s on Linux.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func shellOfAnAgentThatListensOnAPortOfItsOwnServesAQuietOneDoesNot(kind: HostKind) async throws {
        try await kind.withFreshHost { host, claude in
            let agent = try await ProbedAgent.start(on: host)
            do {
                let registry = claude.appending(path: "sessions/\(agent.pid).json")
                let now = Int(Date().timeIntervalSince1970 * 1000)
                try await host.disk.write(
                    #"{"pid":\#(agent.pid),"sessionId":"\#(Self.firstSession)","status":"busy","startedAt":\#(now)}"#,
                    to: registry
                )
                let watcher = client(of: host)
                try await watcher.connect(over: try await host.connect())
                let log = AgentNoticeLog(watcher, host: host.identity.hostId)
                try await postHook("UserPromptSubmit", agent: "pane-probe", session: Self.firstSession, to: host)
                let tasks = [("b1", agent.server), ("b2", agent.quiet)].map { id, command in
                    #"{"id":"\#(id)","type":"shell","status":"running","description":"Task \#(id)","#
                        + #""command":"\#(command)"}"#
                }
                try await postHook(
                    "Stop",
                    agent: "pane-probe",
                    session: Self.firstSession,
                    #","last_assistant_message":"Started.","background_tasks":[\#(tasks.joined(separator: ","))]"#,
                    to: host
                )
                // A server counts once it has listened, quiet, for the engine's settle of ten seconds.
                let found = {
                    log.foundFacts.compactMap { if case .serversFound(let shells) = $0 { shells } else { nil } }
                }
                #expect(await eventually(looks: 8000) { !found().isEmpty }, "\(log.turnFacts.map(\.fact))")
                #expect(found().reduce(into: Set()) { $0.formUnion($1) } == ["b1"])
                await watcher.disconnect()
            } catch {
                await agent.stop()
                throw error
            }
            await agent.stop()
        }
    }
}

/// An agent's process on a host's machine with two background shells, as Claude Code starts them: one that listens on
/// a port of its own, one that does nothing.
private struct ProbedAgent {
    let host: any HostUnderTest
    let folder: URL
    let pid: Int32
    /// The server's command.
    let server: String
    /// The quiet command.
    let quiet: String
    /// Whether the agent leads a process group of its own, which a stop ends whole.
    let leadsGroup: Bool

    /// Starts the agent on the machine of `host`.
    ///
    /// Its programs are perl where the machine has it, ending once their shell is gone, and busybox's `nc` and `sleep`
    /// where it has none, alpine, ended with the agent's group. Commands hold no quotes: a hook's body is posted in a
    /// single-quoted shell word.
    static func start(on host: any HostUnderTest) async throws -> ProbedAgent {
        let disk = host.disk
        let folder = try await disk.makeFolder(named: "drakkar-probe")
        let path = folder.path(percentEncoded: false)
        let root = URL(filePath: "/")
        let hasPerl = try await disk.run(["sh", "-c", "command -v perl"], in: root).status == 0
        let hasSetsid = try await disk.run(["sh", "-c", "command -v setsid"], in: root).status == 0
        let server = hasPerl ? "perl \(path)/listen.pl" : "nc -l -s 127.0.0.1 -p \(Int.random(in: 18000...19999))"
        let quiet = hasPerl ? "perl \(path)/quiet.pl" : "sleep 120"
        // Tests run side by side: each takes the first port, below the temporary ones, that no other has bound.
        let untilShellEnds = "$parent = getppid(); sleep 1 while getppid() == $parent;\n"
        let listen = """
            use IO::Socket::INET;
            for $port (18000..19999) {
                $socket = IO::Socket::INET->new(LocalAddr => "127.0.0.1", LocalPort => $port, Listen => 5) and last;
            }

            """
        // Claude Code's shell around a background command: `eval` of it quoted, more after it, so the shell stays.
        let shells = [server, quiet].map {
            #"sh -c "eval '\#($0)' < /dev/null && pwd -P > /dev/null" &"# + "\necho $! >> shells\n"
        }
        // Foundation's `Process` on Linux tells a program's end once a socket it hands the program is closed: the agent
        // closes every descriptor but stdio first, or the call that starts it would last as long as it.
        let detach = """
            use POSIX;
            opendir(my $folder, -d "/proc/self/fd" ? "/proc/self/fd" : "/dev/fd");
            my @open = grep { /^[0-9]+$/ && $_ > 2 } readdir($folder);
            closedir($folder);
            POSIX::close($_) for @open;
            exec @ARGV or die "exec: $!";

            """
        try await disk.write([
            (folder.appending(path: "listen.pl"), Data((listen + untilShellEnds).utf8)),
            (folder.appending(path: "quiet.pl"), Data(untilShellEnds.utf8)),
            (folder.appending(path: "detach.pl"), Data(detach.utf8)),
            (folder.appending(path: "agent.sh"), Data((shells.joined() + "wait\n").utf8)),
        ])
        let agent = (hasPerl ? "perl detach.pl " : "") + (hasSetsid ? "setsid " : "") + "sh agent.sh"
        let started = try await disk.run(
            ["sh", "-c", "\(agent) > /dev/null 2>&1 < /dev/null & echo $!"],
            in: folder
        )
        let pid = try #require(Int32(started.output.trimmingCharacters(in: .whitespacesAndNewlines)), "\(started)")
        return ProbedAgent(
            host: host,
            folder: folder,
            pid: pid,
            server: server,
            quiet: quiet,
            leadsGroup: hasSetsid
        )
    }

    /// Ends the agent and its shells, and removes its folder.
    func stop() async {
        let line = leadsGroup ? "kill -KILL -- -\(pid)" : "kill -KILL \(pid) $(cat shells)"
        _ = try? await host.disk.run(["sh", "-c", line], in: folder)
        try? await host.disk.remove(folder)
    }
}
