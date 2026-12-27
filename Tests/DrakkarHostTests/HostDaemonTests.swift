import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// The daemon of a Linux host.
    ///
    /// It outlives its proxies and ssh, gives way to another build without stopping sessions, keeps its hook
    /// endpoint, removes versions nothing runs, and starts under systemd where there is one. Each test has a
    /// home of its own.
    @Suite(HangGuard.linuxHost)
    struct HostDaemonTests {
        @Test func daemonOutlivesItsProxyAndServesTheNextOne() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let first = try await home.handshake()
                // The first proxy has ended with its client; the daemon is the same.
                let second = try await home.handshake()
                #expect(second.runId == first.runId, "\(machine)")
                #expect(second.hostId == first.hostId, "\(machine)")
                let modes = try await home.run("stat -c %a \(home.runFolder) \(home.runFolder)/daemon.sock")
                #expect(modes.output.split(separator: "\n") == ["700", "600"], "\(machine)")
                try await home.shutDown()
                let stopped = await eventually {
                    (try? await home.processes(of: machine.hostProgram, running: "daemon"))?.isEmpty == true
                }
                #expect(stopped, "\(machine)")
                // A stopped daemon is started again by the next proxy, a run of its own.
                let third = try await home.handshake()
                #expect(third.runId != first.runId, "\(machine)")
                await home.remove()
            }
        }

        @Test func daemonOutlivesTheSSHConnection() async throws {
            let machines = try LinuxMachines.require().filter { $0.ssh != nil }
            guard !machines.isEmpty else { try Test.cancel("ssh to the host is tested with the containers on macOS.") }
            for machine in machines {
                let ssh = try #require(machine.ssh)
                #expect(await eventually { (try? await runToEnd(ssh.command("true")))?.status == 0 }, "\(machine)")
                let command = "exec \"$HOME\"/.drakkar-host/bin/'\(machine.identity.build)'/drakkar-host proxy --stdio"
                let home = FreshHome(on: machine)
                let first = try await home.client().connect(over: try ProcessTransport(ssh.command(command)))
                // The ssh process of the first connection is gone; the second meets the same daemon.
                let client = home.client()
                let second = try await client.connect(over: try ProcessTransport(ssh.command(command)))
                await client.disconnect()
                #expect(second.runId == first.runId, "\(machine)")
            }
        }

        @Test func proxyEndsWhenItsClientLeavesWhileAttached() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let client = home.client()
                _ = try await client.connect(over: try home.proxy())
                let params = TerminalOpenParams(
                    cwd: nil,
                    command: ["sh", "-c", "printf 'ready\\n'; exec cat"],
                    environment: [:],
                    size: TerminalSize(cols: 80, rows: 24)
                )
                // A session's socket, named by a UUID, is the longest path in the run folder: at the limit in this home.
                guard case .session(let id) = try await client.call(.terminalOpen, params) else {
                    Issue.record("No session")
                    return
                }
                let screen = try await TerminalScreen.attach(id, resume: nil, size: params.size, on: client)
                #expect(await eventually { screen.text.contains("ready") }, "\(machine)")
                #expect(try await home.processes(of: nil, running: "proxy").count == 1, "\(machine)")
                await client.disconnect()
                // Its stdin ended: the daemon closes the connection, and the proxy goes, though the session runs on: no
                // program the daemon started holds the connection's socket.
                #expect(
                    await eventually(looks: 50, every: .milliseconds(100)) {
                        (try? await home.processes(of: nil, running: "proxy"))?.isEmpty == true
                    },
                    "\(machine)"
                )
                let closer = home.client()
                _ = try await closer.connect(over: try home.proxy())
                _ = try await closer.call(.terminalClose, TerminalCloseParams(sessionId: id))
                await closer.disconnect()
                #expect(await eventually { (try? await home.shutDown()) != nil }, "\(machine)")
                await home.remove()
            }
        }

        @Test func handoverKeepsTheSessionsAndTheHookEndpoint() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let old = try await home.install(as: "old")
                let new = try await home.install(as: "new")
                let before = try await home.handshake(program: old)
                let session = try await home.startSession("handover", program: old)
                let hooks = try await home.run("cat \(home.hooksFile)").output
                // The old version looks installed long ago: the cleanup would take it if nothing ran from it.
                _ = try await home.run("touch -t 200001010000 '\(home.hostFolder)/bin/old'")

                let replace = try await home.run("'\(new)' daemon --replace --detach")
                #expect(replace.status == 0, "\(machine) \(replace.errors)")
                var after: InitializeResult?
                let tookOver = await eventually {
                    after = try? await home.handshake(program: new)
                    return after.map { $0.runId != before.runId } ?? false
                }
                #expect(tookOver, "\(machine)")
                #expect(after?.hostId == before.hostId, "\(machine)")
                // A process the new daemon starts reads as one more of its daemons until it runs its own program.
                #expect(
                    await eventually { (try? await home.processes(of: new, running: "daemon"))?.count == 1 },
                    "\(machine)"
                )
                // The old daemon ends once the new one hangs up on it, a moment after the handover.
                #expect(
                    await eventually { (try? await home.processes(of: old, running: "daemon"))?.isEmpty == true },
                    "\(machine)"
                )
                #expect(try await home.isRunning(session), "\(machine)")
                // The new daemon met the session: it will not stop while it runs.
                await #expect(throws: HostError.busy(.sessionsRunning)) { try await home.shutDown() }
                // The old version still runs the session.
                #expect(try await home.run("test -x '\(old)'").status == 0, "\(machine)")
                // The same port and token: agents keep reporting to the new daemon.
                #expect(try await home.run("cat \(home.hooksFile)").output == hooks, "\(machine)")
                let endpoint = try JSONDecoder().decode(Endpoint.self, from: Data(hooks.utf8))
                if try await home.run("command -v curl").status == 0 {
                    // A GET is no hook; the token is checked first.
                    #expect(try await home.hookStatus(endpoint, token: endpoint.token) == "405", "\(machine)")
                    #expect(try await home.hookStatus(endpoint, token: "wrong") == "403", "\(machine)")
                    let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
                    let hook = #"{"session_id":"\#(session)","hook_event_name":"Stop"}"#
                    #expect(
                        try await home.post(hook, to: "/hook", endpoint, token: endpoint.token) == "200 ",
                        "\(machine)"
                    )
                    #expect(try await home.post(hook, to: "/hook", endpoint, token: "wrong") == "403 ", "\(machine)")
                    #expect(
                        try await home.post("{}", to: "/hook", endpoint, token: endpoint.token) == "400 ",
                        "\(machine)"
                    )
                    let line = #"{"session_id":"\#(session)","model":{"display_name":"Opus"}}"#
                    let answered = try await home.post(line, to: "/statusline", endpoint, token: endpoint.token)
                    // Read for the window's status bar; the agent's own line gets nothing of Drakkar's.
                    #expect(answered == "200 ", "\(machine)")
                    // Over 32 MiB of body: refused, not read on.
                    let large = try await home.run(
                        "head -c 33554500 /dev/zero | curl -s -o /dev/null -w '%{http_code}' -H 'X-Drakkar-Token: "
                            + "\(endpoint.token)' --data-binary @- http://127.0.0.1:\(endpoint.port)/hook"
                    )
                    #expect(large.output == "413", "\(machine)")
                }

                // The session ends: nothing runs the old version any more.
                try await home.signal("TERM", to: [session])
                let removed = await eventually {
                    (try? await home.run("test -e '\(home.hostFolder)/bin/old'"))?.status == 1
                }
                #expect(removed, "\(machine)")
                #expect(try await home.run("test -x '\(new)'").status == 0, "\(machine)")
                try await home.shutDown()
                await home.remove()
            }
        }

        @Test func anOlderBuildLeavesTheWorkToANewerOne() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let old = try await home.install(version: "0.0.1")
                let new = try await home.install(version: "0.0.2")
                let running = try await home.handshake(program: new.program)
                #expect(running.build == new.build, "\(machine)")
                let session = try await home.startSession("newer", program: new.program)

                let met = try await home.handshake(program: old.program)
                #expect(met.build == new.build && met.runId == running.runId, "\(machine)")
                let daemon = try await home.run("'\(old.program)' daemon --replace")
                #expect(daemon.status == 0, "\(machine) \(daemon.errors)")
                #expect(try await home.handshake(program: new.program).runId == running.runId, "\(machine)")
                #expect(try await home.isRunning(session), "\(machine)")

                let daemons = try await home.processes(of: new.program, running: "daemon")
                #expect(daemons.count == 1, "\(machine)")
                try await home.signal("TERM", to: daemons)
                #expect(
                    await eventually {
                        (try? await home.processes(of: new.program, running: "daemon"))?.isEmpty == true
                    },
                    "\(machine)"
                )
                let restarted = try await home.handshake(program: old.program)
                #expect(restarted.build == new.build && restarted.runId != running.runId, "\(machine)")
                #expect(try await home.processes(of: old.program, running: "daemon").isEmpty, "\(machine)")
                #expect(try await home.isRunning(session), "\(machine)")
                try await home.signal("TERM", to: [session])
                await home.remove()
            }
        }

        @Test func aNewerBuildTakesOverFromAnOlderOne() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let old = try await home.install(version: "0.0.1")
                let before = try await home.handshake(program: old.program)
                #expect(before.build == old.build, "\(machine)")
                let new = try await home.install(version: "0.0.2")
                let after = try await home.handshake(program: new.program)
                #expect(after.build == new.build && after.hostId == before.hostId, "\(machine)")
                await home.remove()
            }
        }

        @Test func signalStopsTheDaemonAndTheNextFindsTheSession() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let before = try await home.handshake()
                let session = try await home.startSession("signal", program: machine.hostProgram)
                let daemons = try await home.processes(of: machine.hostProgram, running: "daemon")
                #expect(daemons.count == 1, "\(machine)")
                try await home.signal("TERM", to: daemons)
                let gone = await eventually {
                    (try? await home.run("test -e \(home.runFolder)/daemon.sock"))?.status == 1
                }
                #expect(gone, "\(machine)")
                #expect(try await home.isRunning(session), "\(machine)")
                let after = try await home.handshake()
                #expect(after.runId != before.runId, "\(machine)")
                await #expect(throws: HostError.busy(.sessionsRunning)) { try await home.shutDown() }
                try await home.signal("TERM", to: [session])
                #expect(await eventually { (try? await home.shutDown()) != nil }, "\(machine)")
                await home.remove()
            }
        }

        @Test func shutdownEndingSessionsStopsThemAndTheDaemon() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                _ = try await home.handshake()
                let session = try await home.startSession("remove", program: machine.hostProgram)
                #expect(try await home.isRunning(session), "\(machine)")
                // Remove machine with Stop drakkar-host: the running session does not refuse it, it ends with the host.
                try await home.shutDown(endingSessions: true)
                #expect(await eventually { (try? await home.isRunning(session)) == false }, "\(machine)")
                let daemonGone = await eventually {
                    (try? await home.processes(of: machine.hostProgram, running: "daemon"))?.isEmpty == true
                }
                #expect(daemonGone, "\(machine)")
                await home.remove()
            }
        }

        @Test func daemonTellsItsClientsOfANearlyFullDiskAsTheMachinesNotice() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine).with(environment: ["DRAKKAR_HOST_LOW_DISK_MIB": String(1 << 32)])
                let client = home.client()
                _ = try await client.connect(over: try home.proxy())
                let notices = await eventuallyRead {
                    let notices = try await HostNotices(client: client).list(after: nil).notices
                    return notices.isEmpty ? nil : notices
                }
                #expect(notices?.map(\.kind) == [.machine], "\(machine)")
                #expect(notices?.map(\.trouble) == [.diskSpace], "\(machine)")
                await client.disconnect()
                await home.remove()
            }
        }

        @Test func daemonThatHangsIsKilledByTheNextOne() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                _ = try await home.handshake()
                let hung = try await home.processes(of: machine.hostProgram, running: "daemon")
                #expect(hung.count == 1, "\(machine)")
                let pid = try #require(hung.first)
                // Stopped, it takes connections it never answers and keeps SIGTERM pending.
                try await home.signal("STOP", to: hung)
                let started = try await home.run("'\(machine.hostProgram)' daemon --detach")
                #expect(started.status == 0, "\(machine) \(started.errors)")
                let killed = await eventually(looks: 600, every: .milliseconds(100)) {
                    (try? await home.isRunning(pid)) == false
                }
                #expect(killed, "\(machine)")
                #expect(await eventually { (try? await home.handshake()) != nil }, "\(machine)")
                try await home.signal("KILL", to: hung)
                await home.remove()
            }
        }

        @Test func cleanupRemovesOnlyVersionsNothingRunsAndNoneJustInstalled() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                _ = try await home.install(as: "unused", old: true)
                _ = try await home.install(as: "fresh")
                let running = try await home.install(as: "running", old: true)
                let session = try await home.startSession("cleanup", program: running)
                // The daemon removes what nothing runs before it answers.
                _ = try await home.handshake()
                let left = try await home.run("ls '\(home.hostFolder)/bin'").output.split(separator: "\n")
                #expect(left == ["fresh", "running"], "\(machine)")
                try await home.signal("TERM", to: [session])
                #expect(await eventually { (try? await home.shutDown()) != nil }, "\(machine)")
                await home.remove()
            }
        }

        @Test func systemdUnitKeepsTheDaemonOfEachBuild() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let build = machine.identity.build
                let program = try await home.install(as: build)
                let units = "\(home.path)/.config/systemd/user"
                // An older build's instance, enabled before: only one build starts with the machine.
                _ = try await home.run(
                    "mkdir -p '\(units)/default.target.wants' && ln -s ../drakkar-host@.service "
                        + "'\(units)/default.target.wants/drakkar-host@older.service'"
                )
                let systemd = try await home.withFakeSystemd()
                _ = try await systemd.handshake(program: program)
                let calls = try await home.run("cat '\(home.path)/calls'").output.split(separator: "\n")
                #expect(
                    calls == [
                        "systemctl --user show-environment", "systemctl --user daemon-reload",
                        "systemctl --user enable --now \(Self.instance(build))",
                        "systemctl --user disable drakkar-host@older.service",
                        "loginctl --no-ask-password enable-linger",
                    ],
                    "\(machine)"
                )
                let unit = try await home.run("cat '\(units)/drakkar-host@.service'").output
                let lines = Set(unit.split(separator: "\n").map(String.init))
                let execStart = "ExecStart=\"\(home.hostFolder)/bin/%I/drakkar-host\" daemon --replace"
                #expect(lines.contains(execStart), "\(machine)")
                #expect(lines.contains("KillMode=mixed"), "\(machine)")
                #expect(lines.contains("Restart=on-failure"), "\(machine)")
                #expect(lines.contains("WantedBy=default.target"), "\(machine)")
                await home.remove()
            }
        }

        @Test func daemonStartedInTheBackgroundMovesUnderSystemdWhenItAnswers() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let build = machine.identity.build
                let program = try await home.install(as: build)
                // No systemd yet: the daemon starts in the background.
                let background = try await home.handshake(program: program)
                let systemd = try await home.withFakeSystemd()
                // The proxy has the unit take over and goes on with the unit's daemon, not the one giving way.
                let after = try await systemd.handshake(program: program)
                #expect(after.runId != background.runId, "\(machine)")
                #expect(after.hostId == background.hostId, "\(machine)")
                let calls = try await home.run("cat '\(home.path)/calls'").output
                #expect(calls.contains("systemctl --user enable --now \(Self.instance(build))"), "\(machine)")
                // The daemon now is the unit's, which takes over from its own build.
                let daemons = try await home.processes(of: program, running: "daemon")
                let arguments = try await home.run("tr '\\000' ' ' </proc/\(daemons.first ?? 0)/cmdline").output
                #expect(daemons.count == 1 && arguments.hasSuffix("daemon --replace "), "\(machine) \(arguments)")
                await home.remove()
            }
        }

        @Test func sessionStartsInAScopeOfItsOwnUnderSystemd() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let systemd = try await home.withFakeSystemd()
                let session = try await systemd.startSession("scoped", program: machine.hostProgram)
                let calls = try await home.run("cat '\(home.path)/calls'").output.split(separator: "\n")
                let run =
                    "systemd-run --user --scope --collect --unit=drakkar-session-scoped -- "
                    + "\(machine.hostProgram) session scoped --size 80x24 -- sleep 600"
                #expect(calls.contains { $0 == run }, "\(machine) \(calls)")
                try await home.signal("TERM", to: [session])
                await home.remove()
            }
        }

        @Test func sessionWithoutSystemdStartsOnItsOwnAndSaysWhy() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let session = try await home.startSession("plain", program: machine.hostProgram)
                let log = try await home.run("cat '\(home.hostFolder)/logs/drakkar-host.log'").output
                #expect(log.contains("Session plain starts without a scope of its own"), "\(machine)")
                #expect(try await home.isRunning(session), "\(machine)")
                try await home.signal("TERM", to: [session])
                await home.remove()
            }
        }

        @Test func sharedHomeKeepsEachMachinesFolderAndTheVersionsAnotherMachineRuns() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let current = try await home.install(as: "current")
                _ = try await home.install(as: "foreign", old: true)
                _ = try await home.install(as: "stale", old: true)
                // Another machine that shares the home: its own folder, a fresh mark and one a day old.
                let other = "\(home.hostFolder)/machines/0ther000"
                let marks = "\(home.hostFolder)/marks"
                _ = try await home.run(
                    "mkdir -p -m 700 '\(other)/run' '\(marks)' && touch '\(other)/run/daemon.sock' "
                        + "'\(marks)/foreign@0ther000' && touch -t 200001010000 '\(marks)/stale@0ther000'"
                )
                // The daemon marks its versions and removes the rest before it answers.
                _ = try await home.handshake(program: current)
                let bin = try await home.run("ls '\(home.hostFolder)/bin'").output.split(separator: "\n")
                #expect(bin == ["current", "foreign"], "\(machine)")
                let machines = try await home.run("ls '\(home.hostFolder)/machines'").output.split(separator: "\n")
                let key = try #require(machines.first { $0 != "0ther000" }, "\(machine)")
                #expect(machines.count == 2, "\(machine)")
                let kept = try await home.run("ls '\(marks)'").output.split(separator: "\n")
                #expect(kept == ["current@\(key)", "foreign@0ther000"], "\(machine)")
                // The other machine's socket is its own: this daemon has its own.
                #expect(try await home.run("test -f '\(other)/run/daemon.sock'").status == 0, "\(machine)")
                await home.remove()
            }
        }

        /// The unit instance of a build, as systemd escapes it: `-` would read as `/`, and `+` is not allowed.
        static func instance(_ build: String) -> String {
            let escaped = build.replacingOccurrences(of: "-", with: "\\x2d").replacingOccurrences(
                of: "+",
                with: "\\x2b"
            )
            return "drakkar-host@\(escaped).service"
        }

        /// A `systemctl` with a user manager that answers: it logs its calls and starts an instance's daemon as
        /// the unit's `ExecStart` says.
        static let fakeSystemctl = #"""
            #!/bin/sh
            echo "systemctl $*" >>"$HOME/calls"
            [ "$2" = enable ] || exit 0
            instance=${4#drakkar-host@}
            build=$(printf '%s' "${instance%.service}" | sed -e 's/\\x2b/+/g' -e 's/\\x2d/-/g')
            unit="$HOME/.config/systemd/user/drakkar-host@.service"
            exec_start=$(sed -n 's/^ExecStart=//p' "$unit" | sed "s/%I/$build/")
            eval "set -- $exec_start"
            nohup "$@" </dev/null >/dev/null 2>&1 &
            mkdir -p "$HOME/.config/systemd/user/default.target.wants"

            """#

        /// A `systemd-run` that logs its calls and runs the command after `--` in place of a scope.
        static let fakeSystemdRun = #"""
            #!/bin/sh
            echo "systemd-run $*" >>"$HOME/calls"
            while [ "$1" != -- ]; do shift; done
            shift
            exec "$@"

            """#

        /// A `loginctl` whose request for lingering logind refuses, as for a user without the right.
        static let fakeLoginctl = #"""
            #!/bin/sh
            echo "loginctl $*" >>"$HOME/calls"
            exit 1

            """#

        struct Endpoint: Decodable {
            var port: Int
            var token: String
        }
    }
}

extension FreshHome {
    /// The same home with fake `systemctl`, `loginctl` and `systemd-run` first on `PATH`, which log their calls to
    /// `calls` in the home.
    func withFakeSystemd() async throws -> FreshHome {
        let fakes = "\(path)/fake"
        let tests = HostSuites.HostDaemonTests.self
        let line =
            "mkdir -p '\(fakes)' && cat >'\(fakes)/systemctl' <<'EOF'\n\(tests.fakeSystemctl)EOF\n"
            + "cat >'\(fakes)/loginctl' <<'EOF'\n\(tests.fakeLoginctl)EOF\n"
            + "cat >'\(fakes)/systemd-run' <<'EOF'\n\(tests.fakeSystemdRun)EOF\n"
            + "chmod +x '\(fakes)/systemctl' '\(fakes)/loginctl' '\(fakes)/systemd-run'"
        guard try await run(line).status == 0 else { throw FixtureError(description: "No fake systemd.") }
        return withPrograms(in: fakes)
    }

    /// The HTTP status the hook endpoint answers a request with `token`.
    func hookStatus(_ endpoint: HostSuites.HostDaemonTests.Endpoint, token: String) async throws -> String {
        try await run(
            "curl -s -o /dev/null -w '%{http_code}' -H 'X-Drakkar-Token: \(token)' "
                + "http://127.0.0.1:\(endpoint.port)/hook"
        ).output
    }

    /// The HTTP status and body the hook endpoint answers a POST of `body` to `path` with `token`, a space between.
    func post(
        _ body: String,
        to path: String,
        _ endpoint: HostSuites.HostDaemonTests.Endpoint,
        token: String
    ) async throws -> String {
        try await run(
            "printf '%s' '\(body)' | curl -s -w ' %{http_code}' -H 'X-Drakkar-Token: \(token)' --data-binary @- "
                + "http://127.0.0.1:\(endpoint.port)\(path) | awk '{ code = $NF; $NF = \"\"; print code \" \" $0 }'"
        ).output.trimmingCharacters(in: .newlines)
    }
}

extension HostSuites.HostDaemonTests {
    @Test func hooksAreReadInTheOrderTheyCame() async throws {
        for machine in try LinuxMachines.require() {
            // The daemon logs each request as its order takes it: the second goes once the first is in.
            let home = FreshHome(on: machine).with(environment: ["DRAKKAR_HOST_HOOK_TRACE": "1"])
            _ = try await home.handshake()
            guard try await home.run("command -v curl").status == 0 else {
                await home.remove()
                continue
            }
            let endpoint = try JSONDecoder().decode(
                Endpoint.self,
                from: Data(try await home.run("cat \(home.hooksFile)").output.utf8)
            )
            let session = "5f0c2a8e-9a3c-4f5e-8b1d-2c7e6a4b9d10"
            let post =
                "curl -s -o /dev/null -H 'X-Drakkar-Token: \(endpoint.token)' -H 'X-Drakkar-Agent: pane-1' "
                + "--data-binary @- http://127.0.0.1:\(endpoint.port)/hook"
            // A tool's end with 16 MiB of output, then a permission once the daemon read the tool's end whole and queued
            // it, while the engine still works on it: the agent's status is the later hook's. Curl uploads the large
            // one (`-T`) with no `Expect: 100-continue`, which would hold the body back a second. An empty socket queue
            // is no such sign: the listener empties it long before it decoded the body. Which of two requests a moment
            // apart is read first is `HookOrder`'s, checked on the engine (`hooksReadInOrder`).
            let body = "\(home.path)/tool-end.json"
            let toolEnd =
                #"{ printf '{"session_id":"\#(session)","hook_event_name":"PostToolUse","tool_name":"Bash","#
                + #""tool_input":{"command":"ls"},"tool_response":{"stdout":"'; head -c 16777216 /dev/zero | tr '\0' x; "#
                + #"printf '"}}'; } > '\#(body)'"#
            let made = try await home.run(toolEnd)
            #expect(made.status == 0, "\(machine) \(made.errors)")
            let uploading = post.replacing("--data-binary @-", with: "-X POST -H 'Expect:' -T '\(body)'")
            let permission =
                #"printf '%s' '{"session_id":"\#(session)","hook_event_name":"PermissionRequest","tool_name":"Bash","#
                + #""tool_input":{"command":"ls"}}'"#
            let queued = "grep -qE 'hook queued: hook [0-9]{8,} bytes' '\(home.hostFolder)/logs/drakkar-host.log'"
            let sent = try await home.run(
                "\(uploading) & up=$!; "
                    + "until \(queued) || ! kill -0 $up 2> /dev/null; do sleep 0.01; done; "
                    + "\(queued) || { echo 'the daemon logged no queued tool end' >&2; exit 3; }; "
                    + "\(permission) | \(post); wait"
            )
            #expect(sent.status == 0, "\(machine) \(sent.errors)")
            let client = home.client()
            _ = try await client.connect(over: try home.proxy())
            var deliveries = await client.events([.agents]).makeAsyncIterator()
            guard case .snapshot(_, let snapshots) = try await deliveries.next() else {
                Issue.record("No snapshot of the agents on \(machine)")
                continue
            }
            let records = try #require(snapshots.first?.payload).decode([AgentRecord].self)
            #expect(records.map(\.status) == [.needsYou], "\(machine)")
            await client.disconnect()
            try await home.shutDown()
            await home.remove()
        }
    }
}
