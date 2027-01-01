import DrakkarRemote
import DrakkarTestSupport
import Foundation
import Testing

/// Clean Alpine servers in Docker for the tests of installing `drakkar-host`, and two builds of it for them: this
/// checkout's and the next, to update to.
///
/// The builds are `DRAKKAR_HOST_PROGRAM` and `DRAKKAR_HOST_NEXT_PROGRAM`, or `Scripts/build_host.sh` of this checkout
/// with its own build and with `<build>.next`. Each test starts a server of its own; ssh runs with a config file of
/// the test's (`-F`), never `~/.ssh` or the user's agent.
struct InstallFixture: Sendable {
    static let image = "drakkar-remote-install-tests:1"
    static let label = "dev.drakkar.remote-install-tests"
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(
        path: "Fixtures/install-server"
    )
    static let repository = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// This Mac's CPU as Linux names it: the containers run it.
    static var architecture: String {
        #if arch(arm64)
            "aarch64"
        #else
            "x86_64"
        #endif
    }

    /// The folder of the key and the servers' configs.
    let folder: String
    /// This checkout's build.
    let current: HostBinaries
    /// The build after it.
    let next: HostBinaries

    @TaskLocal static var shared: InstallFixture?

    var key: String { folder + "/id" }

    /// Builds the image and the binaries, and makes the key.
    static func start() async throws -> InstallFixture {
        let docker = try #require(DockerSSHServer.docker)
        let folder = FileManager.default.temporaryDirectory.path + "/dri-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try await DockerSSHServer.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", folder + "/id"])
        try await DockerSSHServer.buildImage(image, from: fixtures.path, docker: docker)
        let current = try await binaries(given: "DRAKKAR_HOST_PROGRAM", into: folder + "/current", build: nil)
        let next = try await binaries(
            given: "DRAKKAR_HOST_NEXT_PROGRAM",
            into: folder + "/next",
            build: current.build + ".next"
        )
        return InstallFixture(folder: folder, current: current, next: next)
    }

    /// The binary named by the variable `given`, or one built now, in a folder as the app carries it.
    private static func binaries(given: String, into folder: String, build: String?) async throws -> HostBinaries {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let target = folder + "/drakkar-host-" + architecture
        if let path = ProcessInfo.processInfo.environment[given], !path.isEmpty {
            try FileManager.default.copyItem(atPath: path, toPath: target)
        } else {
            var environment = DockerSSHServer.environment
            environment["DRAKKAR_HOST_OUT"] = folder
            if let build { environment["DRAKKAR_HOST_BUILD"] = build }
            let script = repository.appending(path: "Scripts/build_host.sh").path
            // The build prints more than a pipe holds before it ends: into a file.
            let log = folder + "/build.log"
            FileManager.default.createFile(atPath: log, contents: nil)
            let process = Process()
            process.executableURL = URL(filePath: script)
            process.arguments = [architecture]
            process.environment = environment
            process.currentDirectoryURL = repository
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = try FileHandle(forWritingTo: URL(filePath: log))
            process.standardError = process.standardOutput
            let status = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            guard status == 0 else {
                let tail = ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").suffix(20)
                throw FixtureError(
                    description: "Scripts/build_host.sh \(architecture) failed:\n\(tail.joined(separator: "\n"))"
                )
            }
        }
        return HostBinaries(folder: folder, build: try await reportedBuild(of: target))
    }

    /// The build `drakkar-host version` reports, run in a container of the image.
    private static func reportedBuild(of binary: String) async throws -> String {
        struct Version: Decodable { var build: String }
        let docker = try #require(DockerSSHServer.docker)
        let folder = URL(filePath: binary).deletingLastPathComponent().path
        let name = URL(filePath: binary).lastPathComponent
        let output = try await DockerSSHServer.run(
            docker,
            ["run", "--rm", "--label", label, "-v", "\(folder):/b:ro", "--entrypoint", "/b/\(name)", image, "version"]
        )
        return try JSONDecoder().decode(Version.self, from: Data(output.utf8)).build
    }

    /// Starts a server.
    ///
    /// - Parameter homeBytes: The size of the user's home, a tmpfs; `nil` for the container's disk.
    /// - Returns: The server, once its sshd lets the test's key in.
    /// - Throws: `FixtureError` when the container or its sshd does not start.
    func server(homeBytes: Int? = nil) async throws -> InstallServer {
        let docker = try #require(DockerSSHServer.docker)
        let publicKey = try String(contentsOfFile: key + ".pub", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // The image's own process reaps nothing: --init does, as a server's init would.
        var arguments = ["run", "-d", "--rm", "--init", "--label", Self.label, "-p", "127.0.0.1::22"]
        if let homeBytes { arguments += ["--tmpfs", "/home/drakkar:rw,exec,size=\(homeBytes)"] }
        arguments += ["-e", "AUTHORIZED_KEY=\(publicKey)", "-e", "LIFETIME=\(DockerSSHServer.lifetime)", Self.image]
        let container = try await DockerSSHServer.run(docker, arguments).trimmingCharacters(in: .whitespacesAndNewlines)
        // Docker may list the port a moment after `run -d` returned: an empty list is not yet an answer.
        var published = ""
        var port: Int?
        let listed = await eventually(looks: 100, every: .milliseconds(100)) {
            published = (try? await DockerSSHServer.run(docker, ["port", container, "22/tcp"])) ?? ""
            port = published.split(separator: "\n").first?.split(separator: ":").last
                .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            return port != nil
        }
        guard listed, let port else {
            _ = try? await DockerSSHServer.run(docker, ["rm", "-f", container])
            throw FixtureError(description: "No ssh port of \(container): \(published)")
        }
        let config = folder + "/ssh_config-\(port)"
        try """
        Host \(InstallServer.host)
          HostName 127.0.0.1
          Port \(port)
          User drakkar
          IdentityFile \(key)
          IdentitiesOnly yes
          IdentityAgent none
          UserKnownHostsFile /dev/null
          GlobalKnownHostsFile /dev/null
          StrictHostKeyChecking no
          LogLevel ERROR
        """.write(toFile: config, atomically: true, encoding: .utf8)
        let server = InstallServer(container: container, configFile: config)
        let ready = await eventually(looks: 200, every: .milliseconds(100)) {
            (try? await runToEnd(
                "/usr/bin/ssh",
                ["-F", config, "-o", "BatchMode=yes", InstallServer.host, "true"],
                environment: DockerSSHServer.environment
            ))?.status == 0
        }
        guard ready else {
            await server.stop()
            throw FixtureError(description: "sshd in \(container) did not start")
        }
        return server
    }

    func stop() {
        try? FileManager.default.removeItem(atPath: folder)
    }
}

/// One server of `InstallFixture`.
struct InstallServer: Sendable {
    static let host = "install-test"

    let container: String
    let configFile: String

    var options: SSHOptions {
        var options = SSHOptions()
        options.configFile = configFile
        return options
    }

    /// Runs a shell line on the server as `drakkar`, past ssh.
    func run(_ line: String) async throws -> String {
        let docker = try #require(DockerSSHServer.docker)
        return try await DockerSSHServer.run(docker, ["exec", "-u", "drakkar", container, "sh", "-c", line])
    }

    func runAsRoot(_ line: String) async throws -> String {
        let docker = try #require(DockerSSHServer.docker)
        return try await DockerSSHServer.run(
            docker,
            ["exec", "--privileged", "-u", "root", "-e", "HOME=/root", container, "sh", "-c", line]
        )
    }

    /// The processes whose program is `program` and whose first argument is `command`.
    func processes(of program: String, running command: String) async throws -> [Int32] {
        let line = """
            for p in /proc/[0-9]*; do \
            [ "$(readlink "$p/exe")" = '\(program)' ] || continue; \
            [ "$(tr '\\000' '\\n' <"$p/cmdline" | sed -n 2p)" = '\(command)' ] && echo "${p#/proc/}"; \
            done; true
            """
        return try await run(line).split(separator: "\n").compactMap { Int32($0) }
    }

    func stop() async {
        guard let docker = DockerSSHServer.docker else { return }
        _ = try? await runToEnd(docker, ["rm", "-f", container], environment: DockerSSHServer.environment)
    }
}

/// Builds the binaries and the image once for the suite.
struct InstallFixtureTrait: SuiteTrait, TestScoping {
    var isRecursive: Bool { false }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let fixture = try await InstallFixture.start()
        defer { fixture.stop() }
        try await InstallFixture.$shared.withValue(fixture) { try await function() }
    }
}

extension Trait where Self == InstallFixtureTrait {
    /// Builds the install tests' image and binaries for the suite.
    static var installFixture: Self { InstallFixtureTrait() }
}
