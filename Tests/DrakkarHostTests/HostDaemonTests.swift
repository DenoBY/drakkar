import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

extension HostSuites {
    /// The daemon of a Linux host.
    ///
    /// It outlives its proxies and ssh, gives way to another build without stopping sessions, keeps its hook
    /// endpoint, removes versions nothing runs, and starts under systemd where there is one. Each test has a
    /// home of its own.
    @Suite(.hangGuard)
    struct HostDaemonTests {
        @Test func daemonOutlivesItsProxyAndServesTheNextOne() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let first = try await home.handshake()
                // The first proxy has ended with its client; the daemon is the same.
                let second = try await home.handshake()
                #expect(second.runId == first.runId, "\(machine)")
                #expect(second.hostId == first.hostId, "\(machine)")
                let modes = try await home.run("stat -c %a '\(home.runFolder)' '\(home.runFolder)/daemon.sock'")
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

        @Test func handoverKeepsTheSessionsAndTheHookEndpoint() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let old = try await home.install(as: "old")
                let new = try await home.install(as: "new")
                let before = try await home.handshake(program: old)
                let session = try await home.startSession("handover", program: old)
                let hooks = try await home.run("cat '\(home.hostFolder)/state/hooks.json'").output
                // The old version looks installed long ago: the cleanup would take it if nothing ran from it.
                _ = try await home.run("touch -t 200001010000 '\(home.hostFolder)/bin/old'")

                let replace = try await home.run("'\(new)' daemon --replace --detach")
                #expect(replace.status == 0, "\(machine) \(replace.errors)")
                var after: InitializeResult?
                _ = await eventually {
                    after = try? await home.handshake(program: new)
                    return after.map { $0.runId != before.runId } ?? false
                }
                #expect(after?.hostId == before.hostId, "\(machine)")
                #expect(try await home.processes(of: new, running: "daemon").count == 1, "\(machine)")
                #expect(try await home.processes(of: old, running: "daemon").isEmpty, "\(machine)")
                #expect(try await home.isRunning(session), "\(machine)")
                // The new daemon met the session: it will not stop while it runs.
                await #expect(throws: HostError.busy(.sessionsRunning)) { try await home.shutDown() }
                // The old version still runs the session.
                #expect(try await home.run("test -x '\(old)'").status == 0, "\(machine)")
                // The same port and token: agents keep reporting to the new daemon.
                #expect(try await home.run("cat '\(home.hostFolder)/state/hooks.json'").output == hooks, "\(machine)")
                let endpoint = try JSONDecoder().decode(Endpoint.self, from: Data(hooks.utf8))
                if try await home.run("command -v curl").status == 0 {
                    #expect(try await home.hookStatus(endpoint, token: endpoint.token) == "404", "\(machine)")
                    #expect(try await home.hookStatus(endpoint, token: "wrong") == "403", "\(machine)")
                }

                // The session ends: nothing runs the old version any more.
                _ = try await home.run("kill \(session)")
                let removed = await eventually {
                    (try? await home.run("test -e '\(home.hostFolder)/bin/old'"))?.status == 1
                }
                #expect(removed, "\(machine)")
                #expect(try await home.run("test -x '\(new)'").status == 0, "\(machine)")
                try await home.shutDown()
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
                _ = try await home.run("kill -TERM \(daemons.map(String.init).joined(separator: " "))")
                let gone = await eventually {
                    (try? await home.run("test -e '\(home.runFolder)/daemon.sock'"))?.status == 1
                }
                #expect(gone, "\(machine)")
                #expect(try await home.isRunning(session), "\(machine)")
                let after = try await home.handshake()
                #expect(after.runId != before.runId, "\(machine)")
                await #expect(throws: HostError.busy(.sessionsRunning)) { try await home.shutDown() }
                _ = try await home.run("kill \(session)")
                #expect(await eventually { (try? await home.shutDown()) != nil }, "\(machine)")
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
                _ = try await home.run("kill \(session)")
                #expect(await eventually { (try? await home.shutDown()) != nil }, "\(machine)")
                await home.remove()
            }
        }

        @Test func systemdUnitKeepsTheDaemonOfEachBuild() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let build = machine.identity.build
                let program = try await home.install(as: build)
                let escaped = build.replacingOccurrences(of: "+", with: "\\x2b")
                let units = "\(home.path)/.config/systemd/user"
                // An older build's instance, enabled before: only one build starts with the machine.
                _ = try await home.run(
                    "mkdir -p '\(units)/default.target.wants' && ln -s ../drakkar-host@.service "
                        + "'\(units)/default.target.wants/drakkar-host@older.service' && mkdir -p '\(home.path)/fake' && "
                        + "cat >'\(home.path)/fake/systemctl' <<'EOF'\n\(Self.fakeSystemctl)EOF\n"
                        + "cat >'\(home.path)/fake/loginctl' <<'EOF'\n\(Self.fakeLoginctl)EOF\n"
                        + "chmod +x '\(home.path)/fake/systemctl' '\(home.path)/fake/loginctl'"
                )
                let systemd = home.withPrograms(in: "\(home.path)/fake")
                let first = try await systemd.handshake(program: program)
                let second = try await systemd.handshake(program: program)
                #expect(second.runId == first.runId, "\(machine)")
                let calls = try await home.run("cat '\(home.path)/calls'").output.split(separator: "\n")
                #expect(
                    calls == [
                        "systemctl --user show-environment", "systemctl --user daemon-reload",
                        "systemctl --user enable --now drakkar-host@\(escaped).service",
                        "systemctl --user disable drakkar-host@older.service",
                        "loginctl --no-ask-password enable-linger",
                        // The second proxy finds the daemon and starts nothing.
                    ],
                    "\(machine)"
                )
                let unit = try await home.run("cat '\(units)/drakkar-host@.service'").output
                let lines = Set(unit.split(separator: "\n").map(String.init))
                #expect(lines.contains("ExecStart=\"\(home.hostFolder)/bin/%I/drakkar-host\" daemon"), "\(machine)")
                #expect(lines.contains("KillMode=process"), "\(machine)")
                #expect(lines.contains("Restart=on-failure"), "\(machine)")
                #expect(lines.contains("WantedBy=default.target"), "\(machine)")
                try await systemd.shutDown()
                await home.remove()
            }
        }

        /// A `systemctl` with a user manager that answers: it logs its calls and starts an instance's daemon as
        /// the unit's `ExecStart` says.
        static let fakeSystemctl = #"""
            #!/bin/sh
            echo "systemctl $*" >>"$HOME/calls"
            [ "$2" = enable ] || exit 0
            instance=${4#drakkar-host@}
            build=$(printf '%s' "${instance%.service}" | sed 's/\\x2b/+/g')
            exec_start=$(sed -n 's/^ExecStart=//p' "$HOME/.config/systemd/user/drakkar-host@.service" | sed "s/%I/$build/")
            eval "set -- $exec_start"
            nohup "$@" </dev/null >/dev/null 2>&1 &
            mkdir -p "$HOME/.config/systemd/user/default.target.wants"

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
    /// The HTTP status the hook endpoint answers a request with `token`.
    func hookStatus(_ endpoint: HostSuites.HostDaemonTests.Endpoint, token: String) async throws -> String {
        try await run(
            "curl -s -o /dev/null -w '%{http_code}' -H 'X-Drakkar-Token: \(token)' "
                + "http://127.0.0.1:\(endpoint.port)/hook"
        ).output
    }
}
