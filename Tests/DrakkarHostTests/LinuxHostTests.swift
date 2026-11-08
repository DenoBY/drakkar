import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

extension HostSuites {
    /// `drakkar-host` itself on Linux: its commands, its folder, and the way a Mac reaches it over ssh.
    @Suite(.hangGuard)
    struct LinuxHostTests {
        func handshake(over transport: any HostTransport, build: String) async throws -> InitializeResult {
            let client = HostClient(
                identity: HostClient.Identity(
                    build: build,
                    client: ClientInfo(kind: .mac, id: "linux-host-tests", name: "Linux host tests"),
                    requiresExactBuild: true
                )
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
                let home = "/tmp/drakkar-fresh-" + UUID().uuidString.prefix(8)
                let fresh = "export HOME=\(home); mkdir -p \"$HOME\"; "
                let first = try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                let second = try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                #expect(first.hostId == second.hostId, "\(machine)")
                #expect(first.hostId != machine.identity.hostId, "\(machine)")
                let modes = try await machine.run(
                    "cd \(home)/.drakkar-host && stat -c %a . state state/host-id logs logs/drakkar-host.log; "
                        + "rm -rf \(home)"
                )
                #expect(modes.output.split(separator: "\n") == ["700", "700", "600", "700", "600"], "\(machine)")
            }
        }

        @Test func proxiesStartingAtOnceShareOneID() async throws {
            for machine in try LinuxMachines.require() {
                let home = "/tmp/drakkar-fresh-" + UUID().uuidString.prefix(8)
                let fresh = "export HOME=\(home); mkdir -p \"$HOME\"; "
                let ids = try await withThrowingTaskGroup(of: HostID.self) { group in
                    for _ in 0..<8 {
                        group.addTask {
                            try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                                .hostId
                        }
                    }
                    return try await group.reduce(into: Set<HostID>()) { $0.insert($1) }
                }
                _ = try await machine.run("rm -rf \(home)")
                #expect(ids.count == 1, "\(machine)")
            }
        }

        @Test func homeSharedWithAnotherMachineGivesThisOneAnIDOfItsOwn() async throws {
            for machine in try LinuxMachines.require() {
                let home = "/tmp/drakkar-fresh-" + UUID().uuidString.prefix(8)
                let fresh = "export HOME=\(home); mkdir -p \"$HOME\"; "
                let first = try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                // As if another server made the id kept in a home both mount.
                _ = try await machine.run("sed -i '2s/.*/another-machine/' \(home)/.drakkar-host/state/host-id")
                let second = try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                let third = try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                _ = try await machine.run("rm -rf \(home)")
                #expect(second.hostId != first.hostId, "\(machine)")
                #expect(third.hostId == second.hostId, "\(machine)")
            }
        }

        @Test func logOverItsLimitMovesAside() async throws {
            for machine in try LinuxMachines.require() {
                let home = "/tmp/drakkar-fresh-" + UUID().uuidString.prefix(8)
                let logs = "\(home)/.drakkar-host/logs"
                let big = 9 * 1024 * 1024
                _ = try await machine.run(
                    "mkdir -p -m 700 \(home)/.drakkar-host \(logs) && "
                        + "head -c \(big) /dev/zero >\(logs)/drakkar-host.log"
                )
                let fresh = "export HOME=\(home); "
                _ = try await handshake(over: try machine.proxy(after: fresh), build: machine.identity.build)
                let sizes = try await machine.run(
                    "stat -c %s \(logs)/drakkar-host.log.1 \(logs)/drakkar-host.log; rm -rf \(home)"
                )
                #expect(sizes.output.split(separator: "\n") == ["\(big)", "0"], "\(machine)")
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
