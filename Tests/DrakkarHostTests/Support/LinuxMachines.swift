import DrakkarHost
import DrakkarModel
import Foundation
import Testing

/// A Linux machine with `drakkar-host` installed, for the tests of the Linux host: on macOS a Docker container
/// of `Fixtures/linux-host`, on Linux this machine with a home folder of the test's own.
struct LinuxMachine: Sendable, CustomStringConvertible {
    /// `alpine` or `ubuntu` for a container, `local` for this machine.
    let name: String
    /// The program and arguments that run a shell command line on the machine, as its user.
    let shell: [String]
    /// The environment of what runs there; `nil` for this process's.
    let environment: [String: String]?
    /// The installed `drakkar-host`, as a path on the machine.
    let hostProgram: String
    /// The id and build the host reports.
    let identity: HostEngine.Identity
    /// The container's sshd on this Mac's loopback, `nil` on Linux.
    let ssh: SSHAccess?

    var description: String { name }

    /// Runs a shell command line on the machine.
    func run(_ line: String) async throws -> ProgramResult {
        try await runToEnd(shell + [line], environment: environment)
    }

    /// Opens `drakkar-host proxy --stdio`, run by a shell command line that `prefix` starts.
    func proxy(after prefix: String = "") throws -> ProcessTransport {
        try ProcessTransport(shell + [prefix + "exec '\(hostProgram)' proxy --stdio"], environment: environment)
    }
}

/// How the tests reach a container's sshd.
struct SSHAccess: Sendable {
    let port: Int
    /// The private key `drakkar` signs in with.
    let key: String

    /// The ssh command that runs `line` as `drakkar`, with nothing of this user's ssh setup.
    func command(_ line: String) -> [String] {
        [
            "/usr/bin/ssh", "-F", "/dev/null", "-i", key, "-p", String(port),
            "-o", "IdentitiesOnly=yes", "-o", "IdentityAgent=none", "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "GlobalKnownHostsFile=/dev/null", "-o", "LogLevel=ERROR",
            "drakkar@127.0.0.1", line,
        ]
    }
}

/// The Linux machines of a suite, or why there are none here.
enum LinuxMachines: Sendable {
    case ready([LinuxMachine])
    case unavailable(String)

    @TaskLocal static var current: LinuxMachines = .unavailable("The suite has no .linuxMachines trait.")

    /// The machines.
    ///
    /// - Throws: Cancels the test, which is then skipped, when this Mac has no Docker or no Linux build of
    ///   `drakkar-host`.
    static func require() throws -> [LinuxMachine] {
        switch current {
        case .ready(let machines): return machines
        case .unavailable(let reason): try Test.cancel(Comment(rawValue: reason))
        }
    }
}

/// Gives a suite its Linux machines, and removes them after it.
struct LinuxMachinesTrait: SuiteTrait, TestScoping {
    var isRecursive: Bool { false }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let (machines, cleanup) = try await LinuxFixture.start()
        do {
            try await LinuxMachines.$current.withValue(machines) { try await function() }
        } catch {
            await cleanup()
            throw error
        }
        await cleanup()
    }
}

extension Trait where Self == LinuxMachinesTrait {
    /// Starts the Linux machines for the suite: containers on macOS, this machine on Linux.
    static var linuxMachines: Self { LinuxMachinesTrait() }
}

struct FixtureError: Error, CustomStringConvertible {
    let description: String
}

private enum LinuxFixture {
    static let hostID = HostID(rawValue: UUID().uuidString.lowercased())

    /// The build `drakkar-host version` reports.
    static func build(from version: ProgramResult) throws -> String {
        struct Version: Decodable { var build: String }
        guard version.status == 0,
            let decoded = try? JSONDecoder().decode(Version.self, from: Data(version.output.utf8))
        else { throw FixtureError(description: "drakkar-host version failed: \(version.errors)") }
        return decoded.build
    }

    #if os(Linux)
        /// This machine, with `drakkar-host` from this build and a home of its own.
        static func start() async throws -> (LinuxMachines, @Sendable () async -> Void) {
            let program = URL(filePath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent()
                .appending(path: "drakkar-host").path
            guard FileManager.default.isExecutableFile(atPath: program) else {
                return (.unavailable("No drakkar-host next to the tests at \(program)."), {})
            }
            let home = FileManager.default.temporaryDirectory.appending(path: "drakkar-home-" + UUID().uuidString)
            let state = home.appending(path: ".drakkar-host/state")
            try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
            try Data((hostID.rawValue + "\n").utf8).write(to: state.appending(path: "host-id"))
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = home.path
            let build = try build(from: try await runToEnd([program, "version"], environment: environment))
            let machine = LinuxMachine(
                name: "local",
                shell: ["/bin/sh", "-c"],
                environment: environment,
                hostProgram: program,
                identity: HostEngine.Identity(hostId: hostID, build: build),
                ssh: nil
            )
            return (.ready([machine]), { try? FileManager.default.removeItem(at: home) })
        }
    #else
        /// One container of each image, with `drakkar-host` of this Mac's CPU from `Scripts/build_host.sh`.
        static func start() async throws -> (LinuxMachines, @Sendable () async -> Void) {
            guard let docker = Docker.program else {
                return (.unavailable("No Docker on this Mac: the Linux host's tests are skipped."), {})
            }
            let info = try? await runToEnd(
                [docker, "info", "--format", "{{.ServerVersion}}"],
                environment: Docker.environment
            )
            guard info?.status == 0 else {
                return (.unavailable("Docker does not run: the Linux host's tests are skipped."), {})
            }
            let binary = Docker.repository.appending(path: "build/host/drakkar-host-\(Docker.arch)")
            guard FileManager.default.isReadableFile(atPath: binary.path) else {
                let reason =
                    "No Linux build of drakkar-host: Scripts/build_host.sh \(Docker.arch) makes \(binary.path)."
                return (.unavailable(reason), {})
            }
            let folder = FileManager.default.temporaryDirectory.appending(path: "dlh-" + UUID().uuidString.prefix(8))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let cleanup: @Sendable ([String]) async -> Void = { containers in
                for container in containers {
                    _ = try? await runToEnd([docker, "rm", "-f", container], environment: Docker.environment)
                }
                try? FileManager.default.removeItem(at: folder)
            }
            var containers: [String] = []
            do {
                let key = folder.appending(path: "id").path
                try await Docker.check(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key])
                let publicKey = try String(contentsOfFile: key + ".pub", encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                var machines: [LinuxMachine] = []
                for name in ["alpine", "ubuntu"] {
                    let image = try await Docker.image(name, binary: binary, docker: docker)
                    let container = try await Docker.check([
                        docker, "run", "-d", "--rm", "--label", "dev.drakkar.tests=linux-host",
                        "-p", "127.0.0.1::22", "-e", "AUTHORIZED_KEY=\(publicKey)",
                        "-e", "HOST_ID=\(hostID.rawValue)", image,
                    ])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    containers.append(container)
                    machines.append(try await machine(name, container: container, key: key, docker: docker))
                }
                let started = containers
                return (.ready(machines), { await cleanup(started) })
            } catch {
                await cleanup(containers)
                throw error
            }
        }

        private static func machine(
            _ name: String,
            container: String,
            key: String,
            docker: String
        ) async throws -> LinuxMachine {
            let shell = [docker, "exec", "-i", "-u", "drakkar", container, "sh", "-c"]
            // The entrypoint writes the id, then becomes sshd.
            let ready = await eventually {
                let probe = "test -s ~/.drakkar-host/state/host-id && test \"$(cat /proc/1/comm)\" = sshd"
                return (try? await runToEnd(shell + [probe], environment: Docker.environment))?.status == 0
            }
            guard ready else { throw FixtureError(description: "The \(name) container did not start.") }
            let build = try await Docker.check(shell + ["ls ~/.drakkar-host/bin"])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let published = try await Docker.check([docker, "port", container, "22/tcp"])
            let port = published.split(separator: "\n").first?.split(separator: ":").last
                .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let port else {
                throw FixtureError(description: "No ssh port of the \(name) container: \(published)")
            }
            return LinuxMachine(
                name: name,
                shell: shell,
                environment: Docker.environment,
                hostProgram: "/home/drakkar/.drakkar-host/bin/\(build)/drakkar-host",
                identity: HostEngine.Identity(hostId: hostID, build: build),
                ssh: SSHAccess(port: port, key: key)
            )
        }
    #endif
}

#if os(macOS)
    /// Docker on this Mac.
    enum Docker {
        static let program = [
            "/usr/local/bin/docker", "/opt/homebrew/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker",
        ]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

        /// The environment of `docker`: a test run's `PATH` may lack its credential helpers.
        static var environment: [String: String] {
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = [
                "/usr/local/bin", "/opt/homebrew/bin", "/Applications/Docker.app/Contents/Resources/bin", "/usr/bin",
                "/bin", "/usr/sbin", "/sbin",
            ]
            .joined(separator: ":")
            return environment
        }

        /// The repository this file is in.
        static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()

        /// This Mac's CPU as Linux names it.
        static var arch: String {
            #if arch(arm64)
                "aarch64"
            #else
                "x86_64"
            #endif
        }

        /// Runs `arguments`, throwing when it fails.
        ///
        /// - Returns: What it printed.
        @discardableResult
        static func check(_ arguments: [String]) async throws -> String {
            let result = try await runToEnd(arguments, environment: environment)
            guard result.status == 0 else {
                let command = arguments.joined(separator: " ")
                throw FixtureError(description: "\(command) exited \(result.status): \(result.errors)")
            }
            return result.output
        }

        /// Builds the image `name` of `Fixtures/linux-host` with `binary` installed.
        ///
        /// - Returns: The image's id: the tag may already name another run's build.
        static func image(_ name: String, binary: URL, docker: String) async throws -> String {
            let fixtures = repository.appending(path: "Tests/DrakkarHostTests/Fixtures/linux-host")
            let context = FileManager.default.temporaryDirectory.appending(path: "dlh-image-" + UUID().uuidString)
            try FileManager.default.copyItem(at: fixtures, to: context)
            defer { try? FileManager.default.removeItem(at: context) }
            try FileManager.default.copyItem(at: binary, to: context.appending(path: "drakkar-host"))
            let tag = "drakkar-host-tests-\(name)"
            // A proxy of this Mac goes in by name only; Docker keeps these out of the image's history.
            let proxies = ["HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy"]
                .filter { environment[$0] != nil }
                .flatMap { ["--build-arg", $0] }
            let dockerfile = context.appending(path: "\(name).Dockerfile").path
            let id = try await check([docker, "build", "-q", "-t", tag, "-f", dockerfile] + proxies + [context.path])
            return id.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
#endif
