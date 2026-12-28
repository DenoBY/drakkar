import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

extension HostSuites {
    /// `drakkar-host` itself on Linux: its commands, its folder, and the way a Mac reaches it over ssh.
    @Suite(HangGuard.linuxHost)
    struct LinuxHostTests {
        func handshake(over transport: any HostTransport, build: String) async throws -> InitializeResult {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: build,
                    client: ClientInfo(kind: .mac, id: "linux-host-tests", name: "Linux host tests"),
                    requiresExactBuild: true
                ),
                configuration: .linuxTests
            )
            defer { Task { await client.disconnect() } }
            return try await client.connect(over: transport)
        }

        @Test func versionNamesTheBuildAndTheMachine() async throws {
            struct Version: Decodable {
                var build: String
                var protocolVersion: Int
                var os: String
                var arch: String
            }
            for machine in try LinuxMachines.require() {
                let result = try await machine.run("'\(machine.hostProgram)' version")
                #expect(result.status == 0, "\(machine)")
                let version = try JSONDecoder().decode(Version.self, from: Data(result.output.utf8))
                #expect(version.build == machine.identity.build, "\(machine)")
                #expect(version.protocolVersion == ProtocolVersion.current, "\(machine)")
                #expect(version.os == "linux", "\(machine)")
                #expect(["aarch64", "x86_64"].contains(version.arch), "\(machine)")
            }
        }

        @Test func unknownCommandShowsTheUsage() async throws {
            for machine in try LinuxMachines.require() {
                let result = try await machine.run("'\(machine.hostProgram)' serve")
                #expect(result.status == 64, "\(machine)")
                #expect(result.output.isEmpty, "\(machine)")
                #expect(result.errors.contains("proxy --stdio"), "\(machine)")
            }
        }

        @Test func proxyRefusesAFileForStdout() async throws {
            for machine in try LinuxMachines.require() {
                let result = try await machine.run(
                    "out=$(mktemp); '\(machine.hostProgram)' proxy --stdio </dev/null >\"$out\"; status=$?; "
                        + "rm -f \"$out\"; exit $status"
                )
                #expect(result.status == 1, "\(machine)")
                #expect(result.errors.contains("not files"), "\(machine)")
            }
        }

        @Test func hostMakesItsIDOnceAndKeepsItsFolderPrivate() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let first = try await home.handshake()
                let second = try await home.handshake()
                #expect(first.hostId == second.hostId, "\(machine)")
                #expect(first.hostId != machine.identity.hostId, "\(machine)")
                let modes = try await home.run(
                    "cd \(home.hostFolder) && m=$(echo machines/*) && stat -c %a . state state/host-id logs "
                        + "logs/drakkar-host.log machines $m $m/state $m/state/hooks.json $m/run $m/run/daemon.sock "
                        + "$m/run/sessions"
                )
                let expected = ["700", "700", "600", "700", "600", "700", "700", "700", "600", "700", "600", "700"]
                #expect(modes.output.split(separator: "\n").map(String.init) == expected, "\(machine)")
                await home.remove()
            }
        }

        @Test func proxiesStartingAtOnceMeetOneDaemon() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let runs = try await withThrowingTaskGroup(of: InitializeResult.self) { group in
                    for _ in 0..<8 {
                        group.addTask { try await home.handshake() }
                    }
                    return try await group.reduce(into: [InitializeResult]()) { $0.append($1) }
                }
                #expect(Set(runs.map(\.hostId)).count == 1, "\(machine)")
                #expect(Set(runs.map(\.runId)).count == 1, "\(machine)")
                // The others waited for the lock and leave once they see the one that serves.
                #expect(
                    await eventually {
                        (try? await home.processes(of: machine.hostProgram, running: "daemon"))?.count == 1
                    },
                    "\(machine)"
                )
                await home.remove()
            }
        }

        @Test func homeSharedWithAnotherMachineGivesThisOneAnIDOfItsOwn() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let first = try await home.handshake()
                try await home.shutDown()
                // As if another server made the id kept in a home both mount.
                _ = try await home.run("sed -i '2s/.*/another-machine/' \(home.hostFolder)/state/host-id")
                // The next daemon reads the id again.
                let second = try await home.handshake()
                let third = try await home.handshake()
                await home.remove()
                #expect(second.hostId != first.hostId, "\(machine)")
                #expect(third.hostId == second.hostId, "\(machine)")
            }
        }

        @Test func logOverItsLimitMovesAside() async throws {
            for machine in try LinuxMachines.require() {
                let home = FreshHome(on: machine)
                let logs = "\(home.hostFolder)/logs"
                let big = 9 * 1024 * 1024
                _ = try await home.run(
                    "mkdir -p -m 700 \(home.hostFolder) \(logs) && head -c \(big) /dev/zero >\(logs)/drakkar-host.log"
                )
                _ = try await home.handshake()
                let sizes = try await home.run("stat -c %s \(logs)/drakkar-host.log.1 \(logs)/drakkar-host.log")
                let sizesRead = sizes.output.split(separator: "\n").compactMap { Int($0) }
                // The daemon's own lines follow in the new file.
                #expect(sizesRead.count == 2 && sizesRead[0] == big && sizesRead[1] < 64 * 1024, "\(machine)")
                await home.remove()
            }
        }

        @Test func checkReportsWhatTheMachineHasAndLacks() async throws {
            struct Report: Decodable {
                var os: String
                var arch: String
                var hostFolderWritable: Bool
                var memoryBytes: UInt64?
                var diskFreeBytes: UInt64?
                var tools: [String: String]
                var problems: [String]
            }
            for machine in try LinuxMachines.require() {
                let result = try await machine.run("'\(machine.hostProgram)' check")
                let report = try JSONDecoder().decode(Report.self, from: Data(result.output.utf8))
                #expect(report.os == "linux", "\(machine)")
                #expect(["aarch64", "x86_64"].contains(report.arch), "\(machine)")
                #expect(report.hostFolderWritable, "\(machine)")
                #expect((report.memoryBytes ?? 0) > 0, "\(machine)")
                #expect((report.diskFreeBytes ?? 0) > 0, "\(machine)")
                #expect(report.problems.contains("noGit") == (report.tools["git"] == nil), "\(machine)")
                #expect(report.problems.contains("noSSH") == (report.tools["ssh"] == nil), "\(machine)")
                let files = RootCertificateFiles.known.map { "[ -s \($0) ]" }.joined(separator: " || ")
                let hasRoots = try await machine.run(files).status == 0
                #expect(report.problems.contains("noRootCertificates") == !hasRoots, "\(machine)")
                #expect(result.status == (report.problems.isEmpty ? 0 : 1), "\(machine)")
            }
        }

        @Test func macReachesTheHostOverSSH() async throws {
            let machines = try LinuxMachines.require().filter { $0.ssh != nil }
            guard !machines.isEmpty else { try Test.cancel("ssh to the host is tested with the containers on macOS.") }
            for machine in machines {
                let ssh = try #require(machine.ssh)
                // sshd may still be binding its port.
                #expect(await eventually { (try? await runToEnd(ssh.command("true")))?.status == 0 }, "\(machine)")
                // The command a Mac runs: `RemoteCommand.hostProxy(build:)`.
                let command = "exec \"$HOME\"/.drakkar-host/bin/'\(machine.identity.build)'/drakkar-host proxy --stdio"
                let result = try await handshake(
                    over: try ProcessTransport(ssh.command(command)),
                    build: machine.identity.build
                )
                #expect(result.hostId == machine.identity.hostId, "\(machine)")
                #expect(result.build == machine.identity.build, "\(machine)")
                #expect(result.os == "linux", "\(machine)")
            }
        }
    }
}
