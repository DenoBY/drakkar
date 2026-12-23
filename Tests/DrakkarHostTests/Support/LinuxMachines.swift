import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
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
    /// The container's image, `nil` on Linux.
    var image: String?

    var description: String { name }

    /// Runs a shell command line on the machine.
    func run(_ line: String) async throws -> ProgramResult {
        try await runToEnd(shell + [line], environment: environment)
    }

    /// The machine's disk: a container's through its shell, this machine's own on Linux.
    var disk: any TestDisk {
        #if os(macOS)
            MachineDisk(machine: self)
        #else
            LocalDisk()
        #endif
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

/// The Linux machines of a run, or why there are none.
enum LinuxMachines: Sendable {
    case ready([LinuxMachine])
    /// Nothing here can run them, such as a Mac without Docker: their tests are skipped.
    case unavailable(String)
    /// They should have started and did not: their tests fail.
    case failed(String)

    @TaskLocal static var current: LinuxMachines = .failed("The suite is not inside HostSuites.")

    /// The names of the machines, the same whether they start or not.
    static var names: [String] {
        #if os(macOS)
            ["alpine", "ubuntu"]
        #else
            ["local"]
        #endif
    }

    /// The machines.
    ///
    /// - Throws: Cancels the test, which is then skipped, when nothing here can run them; fails it when they
    ///   did not start.
    static func require() throws -> [LinuxMachine] {
        switch current {
        case .ready(let machines): return machines
        case .unavailable(let reason): try Test.cancel(Comment(rawValue: reason))
        case .failed(let reason): throw FixtureError(description: reason)
        }
    }

    /// The machine named `name`.
    static func require(_ name: String) throws -> LinuxMachine {
        guard let machine = try require().first(where: { $0.name == name }) else {
            throw FixtureError(description: "No Linux machine \(name).")
        }
        return machine
    }
}

/// Starts the Linux machines once for the suites inside it, and removes them after the last.
struct LinuxMachinesTrait: SuiteTrait, TestScoping {
    var isRecursive: Bool { false }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let (machines, cleanup) = await LinuxFixture.start()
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
    /// Starts the Linux machines: containers on macOS, this machine on Linux.
    static var linuxMachines: Self { LinuxMachinesTrait() }
}

/// The suites that need the Linux machines, inside one so the machines start once a run.
@Suite(.linuxMachines)
enum HostSuites {}

enum LinuxFixture {
    static let hostID = HostID(rawValue: UUID().uuidString.lowercased())

    /// The build `drakkar-host version` reports.
    static func build(from version: ProgramResult) throws -> String {
        struct Version: Decodable { var build: String }
        guard version.status == 0,
            let decoded = try? JSONDecoder().decode(Version.self, from: Data(version.output.utf8))
        else { throw FixtureError(description: "drakkar-host version failed: \(version.errors)") }
        return decoded.build
    }

    /// A program the run is told to use instead of its own build, by `DRAKKAR_HOST_PROGRAM`.
    static var givenProgram: String? {
        guard let path = ProcessInfo.processInfo.environment["DRAKKAR_HOST_PROGRAM"], !path.isEmpty else {
            return nil
        }
        return URL(filePath: path, relativeTo: URL(filePath: FileManager.default.currentDirectoryPath + "/"))
            .standardizedFileURL.path
    }

    #if os(Linux)
        /// This machine, with `drakkar-host` of this build or `DRAKKAR_HOST_PROGRAM`, and a home of its own.
        static func start() async -> (LinuxMachines, @Sendable () async -> Void) {
            let program =
                givenProgram
                ?? URL(filePath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent()
                .appending(path: "drakkar-host").path
            guard FileManager.default.isExecutableFile(atPath: program) else {
                let reason = "No drakkar-host at \(program)."
                // Scripts/check_shared_linux.sh (CI=1) builds it: missing there, it is a failure, not a test to skip.
                return (ProcessInfo.processInfo.environment["CI"] == nil ? .unavailable(reason) : .failed(reason), {})
            }
            // Short: the daemon's sockets live in the home only while their paths fit a socket address.
            let home = URL(filePath: "/tmp/dh-" + UUID().uuidString.prefix(8).lowercased())
            do {
                let state = home.appending(path: ".drakkar-host/state")
                try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
                try Data("\(hostID.rawValue)\n\(machineID())\n".utf8).write(to: state.appending(path: "host-id"))
                var environment = ProcessInfo.processInfo.environment
                environment["HOME"] = home.path
                // The host's git commits with the tests' identity, as the images give every home. Its global config
                // stays the home's own, which gitAccess writes: git locks /dev/null and fails, or as root replaces it.
                for (name, value) in TestProcesses.environment
                where name.hasPrefix("GIT_") && name != "GIT_CONFIG_GLOBAL" {
                    environment[name] = value
                }
                let build = try build(from: try await runToEnd([program, "version"], environment: environment))
                let machine = LinuxMachine(
                    name: "local",
                    shell: ["/bin/sh", "-c"],
                    environment: environment,
                    hostProgram: program,
                    identity: HostEngine.Identity(hostId: hostID, build: build),
                    ssh: nil,
                    image: nil
                )
                return (
                    .ready([machine]),
                    {
                        // The daemon outlives the run otherwise: on this machine, not in a container.
                        try? await FreshHome(machine: machine, path: home.path).shutDown()
                        try? FileManager.default.removeItem(at: home)
                    }
                )
            } catch {
                try? FileManager.default.removeItem(at: home)
                return (.failed("The local Linux machine did not start: \(error)"), {})
            }
        }

        /// This machine's id as `drakkar-host` keeps it beside the host id.
        static func machineID() -> String {
            for file in ["/etc/machine-id", "/var/lib/dbus/machine-id"] {
                let id = ((try? String(contentsOfFile: file, encoding: .utf8)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty { return id }
            }
            return ""
        }
    #else
        /// One container of each image, with `drakkar-host` of this Mac's CPU, fresh from `Scripts/build_host.sh`
        /// or given by `DRAKKAR_HOST_PROGRAM`.
        static func start() async -> (LinuxMachines, @Sendable () async -> Void) {
            guard ProcessInfo.processInfo.environment["DRAKKAR_NO_LINUX_MACHINES"] == nil else {
                return (.unavailable("A quick check leaves the Linux host's tests out."), {})
            }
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
            await Docker.removeLeftovers(docker: docker)
            let folder = FileManager.default.temporaryDirectory.appending(path: "dlh-" + UUID().uuidString.prefix(8))
            var started = Docker.Started()
            do {
                let binary = try await hostProgram()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let key = folder.appending(path: "id").path
                try await Docker.check(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key])
                let publicKey = try String(contentsOfFile: key + ".pub", encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                var machines: [LinuxMachine] = []
                for name in LinuxMachines.names {
                    let image = try await Docker.image(name, binary: binary, docker: docker)
                    started.images.append(image)
                    let container = try await Docker.check(
                        [docker, "run", "-d", "--rm"] + Docker.labels + [
                            "-p", "127.0.0.1::22", "-e", "AUTHORIZED_KEY=\(publicKey)",
                            "-e", "HOST_ID=\(hostID.rawValue)", image,
                        ]
                    )
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    started.containers.append(container)
                    var machine = try await machine(name, container: container, key: key, docker: docker)
                    machine.image = image
                    machines.append(machine)
                }
                let all = started
                return (.ready(machines), { await Docker.remove(all, folder: folder, docker: docker) })
            } catch {
                await Docker.remove(started, folder: folder, docker: docker)
                return (.failed("The Linux machines did not start: \(error)"), {})
            }
        }

        /// The binary to install: `DRAKKAR_HOST_PROGRAM`, or this checkout's, built now if its sources changed.
        ///
        /// `Scripts/build_host.sh` rebuilds only what changed, and stamps the build with the commit, so the
        /// binary never lags behind the sources under test.
        static func hostProgram() async throws -> URL {
            if let given = givenProgram { return URL(filePath: given) }
            return try await buildHost(environment: [:], into: Docker.repository.appending(path: "build/host"))
        }

        /// Builds this checkout's binary with `Scripts/build_host.sh`.
        ///
        /// - Parameters:
        ///   - environment: What the script takes besides this process's environment, such as `DRAKKAR_HOST_BUILD`.
        ///   - folder: Where the binary goes.
        /// - Returns: The binary.
        /// - Throws: `FixtureError` when the build fails.
        static func buildHost(environment: [String: String], into folder: URL) async throws -> URL {
            let script = Docker.repository.appending(path: "Scripts/build_host.sh").path
            let given = Docker.environment.merging(environment) { _, new in new }
                .merging(["DRAKKAR_HOST_OUT": folder.path]) { _, new in new }
            let result = try await runToEnd([script, Docker.arch], environment: given)
            guard result.status == 0 else {
                let tail = (result.output + result.errors).split(separator: "\n").suffix(20).joined(separator: "\n")
                throw FixtureError(description: "Scripts/build_host.sh \(Docker.arch) failed:\n\(tail)")
            }
            return folder.appending(path: "drakkar-host-\(Docker.arch)")
        }

        /// The machine of a container started from a fixture image, once its sshd runs.
        static func machine(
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
                ssh: SSHAccess(port: port, key: key),
                image: nil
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

        /// The labels of what a run starts: the run's process, so a later run removes what a killed one left.
        static let fixtureLabel = "dev.drakkar.tests=linux-host"
        static let ownerKey = "dev.drakkar.tests.owner"
        static var labels: [String] {
            ["--label", fixtureLabel, "--label", "\(ownerKey)=\(getpid())"]
        }

        /// What a run started.
        struct Started: Sendable {
            var images: [String] = []
            var containers: [String] = []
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
        /// - Returns: The image's id.
        static func image(_ name: String, binary: URL, docker: String) async throws -> String {
            let fixtures = repository.appending(path: "Tests/DrakkarHostTests/Fixtures/linux-host")
            let context = FileManager.default.temporaryDirectory.appending(path: "dlh-image-" + UUID().uuidString)
            try FileManager.default.copyItem(at: fixtures, to: context)
            defer { try? FileManager.default.removeItem(at: context) }
            try FileManager.default.copyItem(at: binary, to: context.appending(path: "drakkar-host"))
            // A proxy of this Mac goes in by name only; Docker keeps these out of the image's history.
            let proxies = ["HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "no_proxy"]
                .filter { environment[$0] != nil }
                .flatMap { ["--build-arg", $0] }
            let dockerfile = context.appending(path: "\(name).Dockerfile").path
            let id = try await check([docker, "build", "-q"] + labels + ["-f", dockerfile] + proxies + [context.path])
            return id.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Removes what a run started, and its folder.
        static func remove(_ started: Started, folder: URL, docker: String) async {
            for container in started.containers {
                _ = try? await runToEnd([docker, "rm", "-f", container], environment: environment)
            }
            for image in started.images {
                // Another live run may use the same image: Docker then keeps it.
                _ = try? await runToEnd([docker, "rmi", image], environment: environment)
            }
            try? FileManager.default.removeItem(at: folder)
        }

        /// Removes the containers and images of runs whose process is gone.
        static func removeLeftovers(docker: String) async {
            let containers = await leftovers(listing: [docker, "ps", "-aq"], docker: docker)
            for container in containers {
                _ = try? await runToEnd([docker, "rm", "-f", container], environment: environment)
            }
            for image in await leftovers(listing: [docker, "images", "-q"], docker: docker) {
                _ = try? await runToEnd([docker, "rmi", "-f", image], environment: environment)
            }
        }

        /// The ids `listing` gives of the fixture's containers or images whose owner process is gone.
        private static func leftovers(listing: [String], docker: String) async -> [String] {
            let listed = try? await runToEnd(listing + ["--filter", "label=\(fixtureLabel)"], environment: environment)
            let ids = Set((listed?.output ?? "").split(separator: "\n").map(String.init))
            var gone: [String] = []
            for id in ids {
                let format = "{{index .Config.Labels \"\(ownerKey)\"}}"
                let owner = try? await runToEnd([docker, "inspect", "--format", format, id], environment: environment)
                let pid = Int32((owner?.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                if let pid, kill(pid, 0) != 0, errno == ESRCH { gone.append(id) }
            }
            return gone
        }
    }
#endif

extension HostClient.Configuration {
    /// A client of the tests' Linux hosts: its handshake may wait a minute, as a burst of the run's tests opens a
    /// proxy each through `docker exec`, far slower than ssh to a server, and the first one starts the daemon.
    ///
    /// The heartbeat gives the connection as long: unanswered PINGs end it after `pingInterval` times
    /// `missedPingLimit`, 25 s by default, and would cut a handshake still within its minute with `offline`.
    static var linuxTests: Self {
        var configuration = Self()
        configuration.handshakeTimeout = .seconds(60)
        let ping = configuration.connection.pingInterval ?? .seconds(5)
        configuration.connection.missedPingLimit = Int((configuration.handshakeTimeout / ping).rounded(.up))
        return configuration
    }
}

extension HangGuard {
    /// The guard of a test against the Linux machines: it outlasts a few handshakes of up to a minute each
    /// (``HostClient/Configuration/linuxTests``), which a loaded run takes, and still ends a test that hangs.
    static var linuxHost: Self { HangGuard(looks: 1200) }
}
