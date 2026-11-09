import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

extension HostSuites {
    /// The daemon under a real systemd: a container of `Fixtures/linux-host/systemd.Dockerfile`, with systemd as
    /// PID 1 and a login over ssh that starts the user's systemd.
    @Suite(HangGuard(looks: 2400))
    struct HostSystemdTests {
        @Test func daemonLivesInItsUnitAfterLogoutAndHandsOverToTheNextBuildsUnit() async throws {
            #if os(macOS)
                let builds = try LinuxMachines.require().map(\.identity.build)
                let server = try await SystemdServer.start(build: try #require(builds.first))
                do {
                    try await check(server)
                } catch {
                    await server.remove()
                    throw error
                }
                await server.remove()
            #else
                try Test.cancel("The systemd container runs on macOS, in Docker.")
            #endif
        }

        #if os(macOS)
            private func check(_ server: SystemdServer) async throws {
                let old = server.build
                let next = server.nextBuild
                let oldUnit = "drakkar-host@\(old.replacingOccurrences(of: "+", with: "\\x2b")).service"
                let nextUnit = "drakkar-host@\(next.replacingOccurrences(of: "+", with: "\\x2b")).service"

                // A daemon started in the background before the unit, as before systemd answered: the next proxy
                // moves it under its unit, whose daemon takes over.
                #expect(try await server.ssh("'\(server.program(old))' daemon --detach").status == 0)
                let background = try await server.handshake(build: old)
                var inUnit: InitializeResult?
                _ = await eventually(looks: 1500, every: .milliseconds(20)) {
                    inUnit = try? await server.handshake(build: old)
                    return inUnit.map { $0.runId != background.runId } ?? false
                }
                let first = try #require(inUnit)
                #expect(try await server.user("systemctl --user is-active '\(oldUnit)'") == "active")
                #expect(try await server.user("systemctl --user is-enabled '\(oldUnit)'") == "enabled")
                #expect(try await server.user("systemctl --user show -p KillMode --value '\(oldUnit)'") == "mixed")
                let mainPid = try await server.user("systemctl --user show -p MainPID --value '\(oldUnit)'")
                #expect(try await server.user("cat /proc/\(mainPid)/cgroup").hasSuffix("/" + oldUnit))

                // Lingering: drakkar may not turn it on itself here, root does, and check tells.
                let before = try await server.report(build: old)
                #expect(before.linger == true || before.problems.contains("noLinger"))
                #expect(try await server.root("loginctl enable-linger drakkar").status == 0)
                let after = try await server.report(build: old)
                #expect(after.linger == true)
                #expect(!after.problems.contains("noLinger"))

                // Every login ends; the daemon lives on in the user's systemd.
                let loggedOut = await eventually(looks: 1500, every: .milliseconds(20)) {
                    (try? await server.root("loginctl list-sessions --no-legend | grep -cw drakkar").output)?
                        .trimmingCharacters(in: .whitespacesAndNewlines) == "0"
                }
                #expect(loggedOut)
                #expect(try await server.handshake(build: old).runId == first.runId)

                // A session of the old build, in a scope of its own: the daemon's unit stopping does not reach it.
                #expect(
                    try await server.ssh("'\(server.program(old))' session scoped --detach -- sleep 600").status == 0
                )
                let scope = "drakkar-session-scoped.scope"
                #expect(try await server.user("systemctl --user is-active '\(scope)'") == "active")
                let session = try await server.user(
                    "for p in /proc/[0-9]*; do tr '\\000' ' ' <$p/cmdline 2>/dev/null "
                        + "| grep -q '^\(server.program(old)) session scoped ' && echo ${p#/proc/}; done"
                )
                #expect(try await server.user("cat /proc/\(session)/cgroup").hasSuffix("/" + scope))
                #expect(try await server.ssh("systemctl --user stop '\(oldUnit)'").status == 0)
                #expect(try await server.ssh("kill -0 \(session)").status == 0)
                // The next proxy starts the unit again, whose daemon meets the session.
                let restarted = try await server.handshake(build: old)
                #expect(restarted.runId != first.runId)

                // The next build's proxy, whose unit's daemon takes over.
                var taken: InitializeResult?
                _ = await eventually(looks: 1500, every: .milliseconds(20)) {
                    taken = try? await server.handshake(build: next)
                    return taken != nil
                }
                let nextRun = try #require(taken)
                #expect(nextRun.build == next)
                #expect(nextRun.runId != restarted.runId)
                #expect(nextRun.hostId == first.hostId)
                #expect(try await server.user("systemctl --user is-active '\(nextUnit)'") == "active")
                #expect(try await server.user("systemctl --user is-enabled '\(nextUnit)'") == "enabled")
                #expect(try await server.user("systemctl --user is-enabled '\(oldUnit)'") == "disabled")
                let stopped = await eventually(looks: 1500, every: .milliseconds(20)) {
                    (try? await server.user("systemctl --user is-active '\(oldUnit)'")) == "inactive"
                }
                #expect(stopped)
                #expect(try await server.ssh("kill -0 \(session)").status == 0)
                #expect(try await server.user("cat /proc/\(session)/cgroup").hasSuffix("/" + scope))
                // The old build's version stays while its session runs.
                #expect(try await server.ssh("test -x '\(server.program(old))'").status == 0)
                _ = try await server.ssh("kill \(session)")
            }
        #endif
    }
}

#if os(macOS)
    /// A container of `systemd.Dockerfile`, reached over ssh as `drakkar`, with `drakkar-host` of this build and of
    /// a next build installed.
    struct SystemdServer {
        let docker: String
        let container: String
        let image: String
        let folder: URL
        let ssh: SSHAccess
        let build: String
        let nextBuild: String

        /// Starts the container.
        ///
        /// The next build is `DRAKKAR_HOST_NEXT_PROGRAM`, or this checkout's built with the build `<build>.next`.
        static func start(build: String) async throws -> SystemdServer {
            guard let docker = Docker.program else { throw FixtureError(description: "No Docker.") }
            let folder = FileManager.default.temporaryDirectory.appending(path: "dsd-" + UUID().uuidString.prefix(8))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var image: String?
            var container: String?
            do {
                let nextBuild = build + ".next"
                let program = try await LinuxFixture.hostProgram()
                let next: URL
                if let given = ProcessInfo.processInfo.environment["DRAKKAR_HOST_NEXT_PROGRAM"], !given.isEmpty {
                    next = URL(
                        filePath: given,
                        relativeTo: URL(filePath: FileManager.default.currentDirectoryPath + "/")
                    )
                } else {
                    next = try await LinuxFixture.buildHost(
                        environment: ["DRAKKAR_HOST_BUILD": nextBuild],
                        into: folder.appending(path: "next")
                    )
                }
                let built = try await Docker.image("systemd", binary: program, docker: docker)
                image = built
                let key = folder.appending(path: "id").path
                try await Docker.check(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key])
                let started = try await Docker.check(
                    [docker, "run", "-d", "--rm"] + Docker.labels + [
                        "--privileged", "--cgroupns=host", "-v", "/sys/fs/cgroup:/sys/fs/cgroup:rw",
                        "--tmpfs", "/run", "--tmpfs", "/run/lock", "--tmpfs", "/tmp", "-p", "127.0.0.1::22", built,
                    ]
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
                container = started
                let publicKey = try String(contentsOfFile: key + ".pub", encoding: .utf8)
                let bin = "/home/drakkar/.drakkar-host/bin/\(nextBuild)"
                try await Docker.check([docker, "cp", next.path, "\(started):/var/tmp/drakkar-host-next"])
                try await Docker.check(
                    [
                        docker, "exec", started, "sh", "-c",
                        "install -d -m 700 -o drakkar -g drakkar /home/drakkar/.ssh '\(bin)' "
                            + "&& printf '%s' '\(publicKey.trimmingCharacters(in: .whitespacesAndNewlines))' "
                            + ">/home/drakkar/.ssh/authorized_keys && chown drakkar:drakkar /home/drakkar/.ssh/authorized_keys "
                            + "&& chmod 600 /home/drakkar/.ssh/authorized_keys "
                            + "&& install -m 755 -o drakkar -g drakkar /var/tmp/drakkar-host-next '\(bin)/drakkar-host'",
                    ]
                )
                let published = try await Docker.check([docker, "port", started, "22/tcp"])
                let port = published.split(separator: "\n").first?.split(separator: ":").last
                    .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard let port else { throw FixtureError(description: "No ssh port: \(published)") }
                let server = SystemdServer(
                    docker: docker,
                    container: started,
                    image: built,
                    folder: folder,
                    ssh: SSHAccess(port: port, key: key),
                    build: build,
                    nextBuild: nextBuild
                )
                let reached = await eventually(looks: 1500, every: .milliseconds(20)) {
                    (try? await runToEnd(server.ssh.command("true")))?.status == 0
                }
                guard reached else { throw FixtureError(description: "The systemd container takes no ssh.") }
                return server
            } catch {
                if let container {
                    _ = try? await runToEnd([docker, "rm", "-f", container], environment: Docker.environment)
                }
                if let image { _ = try? await runToEnd([docker, "rmi", image], environment: Docker.environment) }
                try? FileManager.default.removeItem(at: folder)
                throw error
            }
        }

        /// The installed binary of `build`.
        func program(_ build: String) -> String {
            "/home/drakkar/.drakkar-host/bin/\(build)/drakkar-host"
        }

        /// Runs a command line as `drakkar` over ssh, a login of its own.
        func ssh(_ line: String) async throws -> ProgramResult {
            try await runToEnd(ssh.command(line))
        }

        /// What a command line as `drakkar` prints, trimmed.
        func user(_ line: String) async throws -> String {
            try await ssh(line).output.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Runs a command line as root, outside any login.
        func root(_ line: String) async throws -> ProgramResult {
            try await runToEnd([docker, "exec", container, "sh", "-c", line], environment: Docker.environment)
        }

        /// The handshake through `proxy --stdio` of `build` over ssh, which then hangs up.
        func handshake(build: String) async throws -> InitializeResult {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: build,
                    client: ClientInfo(kind: .mac, id: "systemd-tests", name: "systemd tests"),
                    requiresExactBuild: true
                )
            )
            let result = try await client.connect(
                over: try ProcessTransport(ssh.command("exec '\(program(build))' proxy --stdio"))
            )
            await client.disconnect()
            return result
        }

        struct Report: Decodable {
            var linger: Bool?
            var problems: [String]
        }

        /// What `drakkar-host check` of `build` reports.
        func report(build: String) async throws -> Report {
            try JSONDecoder().decode(Report.self, from: Data(try await ssh("'\(program(build))' check").output.utf8))
        }

        /// Removes the container, its image and the folder.
        func remove() async {
            _ = try? await runToEnd([docker, "rm", "-f", container], environment: Docker.environment)
            _ = try? await runToEnd([docker, "rmi", image], environment: Docker.environment)
            try? FileManager.default.removeItem(at: folder)
        }
    }
#endif
