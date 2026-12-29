import DrakkarProtocol
import DrakkarRemote
import DrakkarTestSupport
import Foundation
import Testing

/// An sshd in a Docker container on this Mac, for the integration tests: a user with a key and a
/// password, and `fake-drakkar-host` in place of `drakkar-host proxy --stdio`.
///
/// The container listens on 127.0.0.1 at the first port of this workspace (`DRAKKAR_PORT_BASE`, else
/// `PORT`, else 41000). It has a name of its own and a label with the run's process, is removed when the suite ends,
/// and exits by itself after half an hour if a run is killed first; the next run removes it sooner, since it would
/// hold the port. ssh runs with a config file of its own (`-F`), so `~/.ssh` and the user's agent are never read or
/// written.
struct DockerSSHServer: Sendable {
    /// The workspace's first port: the container's.
    static let port: Int = {
        let environment = ProcessInfo.processInfo.environment
        return (environment["DRAKKAR_PORT_BASE"] ?? environment["PORT"]).flatMap { Int($0) } ?? 41000
    }()
    /// A port of the loopback nothing listens on: one the system just handed out and took back.
    ///
    /// A port of the workspace's may be another server's.
    static var closedPort: Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bound in
                bind(descriptor, bound, length) == 0 ? getsockname(descriptor, bound, &length) : -1
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }
    static let label = "dev.drakkar.remote-tests"
    /// The label of the run's process: a later run removes what a killed one left on the port.
    static let ownerKey = "dev.drakkar.remote-tests.owner"
    /// Seconds the container lives at most.
    static let lifetime = 1800
    static let image = "drakkar-remote-tests-sshd:1"
    static let password = "correct horse battery"
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/sshd")

    /// The `Host` with the test key and the server's key already known.
    static let keyHost = "drakkar-test"
    /// The `Host` whose key ssh has not seen: its `known_hosts` is emptied by `forgetNewKeyHost()`.
    static let newKeyHost = "drakkar-test-newkey"
    /// The `Host` that signs in with the password only.
    static let passwordHost = "drakkar-test-password"
    /// The `Host` whose config names a control socket, as a user's own master would.
    static let userControlHost = "drakkar-test-usercontrol"

    /// The folder of the key, the config and the `known_hosts` files.
    let folder: String
    /// This run's container.
    let container: String

    @TaskLocal static var current: DockerSSHServer?

    /// The options that point ssh at this server's config.
    var options: SSHOptions {
        var options = SSHOptions()
        options.configFile = folder + "/ssh_config"
        return options
    }

    var userControlSocket: String { folder + "/um" }

    /// `fake-drakkar-host` of build 100.
    static let command = RemoteCommand(["/usr/local/bin/fake-drakkar-host", "100", "fixture-host"])

    func forgetNewKeyHost() throws {
        try Data().write(to: URL(filePath: folder + "/known_hosts_new"))
    }

    // MARK: - Docker

    static let docker = [
        "/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker",
    ]
    .first { FileManager.default.isExecutableFile(atPath: $0) }

    /// Whether Docker runs here: without it the integration tests are skipped.
    static func dockerAvailable() async -> Bool {
        guard let docker else { return false }
        return
            (try? await runToEnd(docker, ["info", "--format", "{{.ServerVersion}}"], environment: environment).status)
            == 0
    }

    static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return environment
    }

    @discardableResult
    static func run(_ program: String, _ arguments: [String]) async throws -> String {
        let result = try await runToEnd(program, arguments, environment: environment)
        guard result.status == 0 else {
            throw FixtureError(description: "\(program) \(arguments.joined(separator: " ")) exited \(result.status)")
        }
        return result.output
    }

    /// The label of the tests' images: the build after a change leaves the one before it untagged.
    static let imageLabel = "dev.drakkar.test-image"

    /// Builds a test image from the folder, then removes the untagged images of earlier builds, which nothing uses.
    static func buildImage(_ image: String, from folder: String, docker: String) async throws {
        try await run(docker, ["build", "-q", "--label", "\(imageLabel)=1", "-t", image, folder])
        _ = try? await runToEnd(
            docker,
            ["image", "prune", "-f", "--filter", "dangling=true", "--filter", "label=\(imageLabel)"],
            environment: environment
        )
    }

    /// Builds the image, starts the container and writes the ssh config.
    static func start() async throws -> DockerSSHServer {
        let docker = try #require(docker)
        let folder = FileManager.default.temporaryDirectory.path + "/drs-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try await run(
            "/usr/bin/ssh-keygen",
            ["-q", "-t", "ed25519", "-N", "", "-C", "drakkar-test", "-f", folder + "/id"]
        )
        let publicKey = try String(contentsOfFile: folder + "/id.pub", encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try await buildImage(image, from: fixtures.path, docker: docker)
        await removeLeftovers(docker: docker)
        let container = "drakkar-remote-tests-" + UUID().uuidString.prefix(8).lowercased()
        try await run(
            docker,
            [
                "run", "-d", "--rm", "--name", container, "--label", label, "--label", "\(ownerKey)=\(getpid())",
                "-p", "127.0.0.1:\(port):22",
                "-e", "AUTHORIZED_KEY=\(publicKey)", "-e", "PASSWORD=\(password)", "-e", "LIFETIME=\(lifetime)", image,
            ]
        )
        var keys = ""
        for _ in 0..<100 {
            let scan = try await runToEnd(
                "/usr/bin/ssh-keyscan",
                ["-p", String(port), "-t", "ed25519", "127.0.0.1"],
                environment: environment
            )
            keys = scan.output
            if !keys.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard !keys.isEmpty else {
            _ = try? await runToEnd(docker, ["rm", "-f", container], environment: environment)
            throw FixtureError(description: "sshd in the container did not start")
        }
        try keys.write(toFile: folder + "/known_hosts", atomically: true, encoding: .utf8)
        try Data().write(to: URL(filePath: folder + "/known_hosts_new"))
        let config = """
            Host \(keyHost) \(userControlHost)
              IdentityFile \(folder)/id
              IdentitiesOnly yes
              UserKnownHostsFile \(folder)/known_hosts
            Host \(userControlHost)
              ControlPath \(folder)/um
            Host \(newKeyHost)
              IdentityFile \(folder)/id
              IdentitiesOnly yes
              UserKnownHostsFile \(folder)/known_hosts_new
              StrictHostKeyChecking ask
            Host \(passwordHost)
              PubkeyAuthentication no
              PreferredAuthentications password
              UserKnownHostsFile \(folder)/known_hosts
            Host *
              HostName 127.0.0.1
              Port \(port)
              User drakkar
              IdentityAgent none
              GlobalKnownHostsFile /dev/null
              UpdateHostKeys no
            """
        try config.write(toFile: folder + "/ssh_config", atomically: true, encoding: .utf8)
        return DockerSSHServer(folder: folder, container: container)
    }

    /// Removes the containers of runs whose process is gone, such as a run killed before its suite ended.
    static func removeLeftovers(docker: String) async {
        let listed = try? await runToEnd(docker, ["ps", "-aq", "--filter", "label=\(label)"], environment: environment)
        for id in (listed?.output ?? "").split(separator: "\n").map(String.init) {
            let format = "{{index .Config.Labels \"\(ownerKey)\"}}"
            let owner = try? await runToEnd(docker, ["inspect", "--format", format, id], environment: environment)
            let pid = Int32((owner?.output ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            guard let pid, kill(pid, 0) != 0, errno == ESRCH else { continue }
            _ = try? await runToEnd(docker, ["rm", "-f", id], environment: environment)
        }
    }

    func goSilent() async throws { try await Self.run(try #require(Self.docker), ["pause", container]) }
    func answerAgain() async throws { try await Self.run(try #require(Self.docker), ["unpause", container]) }

    /// Removes the container and the folder.
    func stop() async {
        if let docker = Self.docker {
            _ = try? await runToEnd(docker, ["rm", "-f", container], environment: Self.environment)
        }
        try? FileManager.default.removeItem(atPath: folder)
    }
}

/// Runs a suite with the container up, once for the whole suite, and removes it afterwards.
struct DockerSSHServerTrait: SuiteTrait, TestScoping {
    var isRecursive: Bool { false }

    func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let server = try await DockerSSHServer.start()
        do {
            try await DockerSSHServer.$current.withValue(server) { try await function() }
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()
    }
}

extension Trait where Self == DockerSSHServerTrait {
    /// Starts the sshd container for the suite.
    static var dockerSSHServer: Self { DockerSSHServerTrait() }
}
