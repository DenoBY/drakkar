import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// A project gets a place on a live server: a partial clone of a public origin there, and a bundle from this Mac's
/// host; by hand only.
///
/// `DRAKKAR_LIVE_PLACES` is the docker container of the server, whose user `dev` reaches the origin
/// `DRAKKAR_LIVE_PLACES_ORIGIN`; `DRAKKAR_LIVE_PLACES_HOST` the Linux `drakkar-host` of this checkout. Everything goes in
/// a home of the test's own there, removed after it.
@Suite(
    "A project gets a place on a live server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_PLACES"] != nil)
)
struct LivePlacesTests {
    private let environment = ProcessInfo.processInfo.environment
    private var container: String { environment["DRAKKAR_LIVE_PLACES"] ?? "" }
    private let docker = "/usr/local/bin/docker"

    /// Runs `script` in the container as `dev`.
    @discardableResult
    private func run(_ script: String) async throws -> String {
        let result = try await runToEnd([docker, "exec", "-i", "-u", "dev", container, "sh", "-c", script])
        guard result.status == 0 else {
            throw FixtureError(description: "\(script.prefix(160)) exited \(result.status): \(result.errors)")
        }
        return result.output
    }

    @Test("A clone of origin and a bundle from this Mac each make a place there")
    func places() async throws {
        let binary = try #require(environment["DRAKKAR_LIVE_PLACES_HOST"])
        let origin = try #require(environment["DRAKKAR_LIVE_PLACES_ORIGIN"])
        let home = "/tmp/dplaces-" + UUID().uuidString.prefix(8).lowercased()
        do {
            try await places(home: home, binary: binary, origin: origin)
        } catch {
            await tearDown(home: home)
            throw error
        }
        await tearDown(home: home)
    }

    /// Stops the test's daemon and removes its home.
    private func tearDown(home: String) async {
        _ = try? await run("pkill -f '^\(home)/bin/drakkar-host' || true; rm -rf '\(home)'")
    }

    private func places(home: String, binary: String, origin: String) async throws {
        try await run("install -d -m 700 '\(home)' '\(home)/bin' '\(home)/.drakkar-host'")
        let staged = "/var/tmp/" + URL(filePath: home).lastPathComponent + "-host"
        _ = try await runToEnd([docker, "cp", binary, "\(container):\(staged)"])
        _ = try await runToEnd([
            docker, "exec", "-u", "root", container, "sh", "-c",
            "install -o dev -g dev -m 755 '\(staged)' '\(home)/bin/drakkar-host' && rm '\(staged)'",
        ])
        let program = "\(home)/bin/drakkar-host"
        let build = try LinuxFixture.build(from: try await runToEnd([docker, "exec", container, program, "version"]))
        let machine = LinuxMachine(
            name: "live",
            shell: [docker, "exec", "-i", "-u", "dev", "-e", "HOME=\(home)", container, "sh", "-c"],
            environment: nil,
            hostProgram: program,
            identity: HostEngine.Identity(hostId: HostID(rawValue: "live"), build: build),
            ssh: nil,
            image: nil
        )
        let server = try await MoveSide.connect(
            LinuxStdioHost(machine: machine),
            claude: URL(filePath: "\(home)/claude"),
            keepsSessionsByID: true
        )
        let places = HostPlaces(client: server.client)

        let shares = Mutex<[Double]>([])
        let cloned = try await places.clone(ProjectID(), origin: origin, at: "~/projects/cloned") { share, _ in
            shares.withLock { $0.append(share) }
        }
        #expect(cloned.path.path(percentEncoded: false) == "\(home)/projects/cloned/")
        let facts = try #require(try await places.info("~/projects/cloned").repository)
        #expect(facts.origin == origin)
        #expect(facts.head?.count == 40)
        let config = try await server.git(["config", "--get", "remote.origin.partialclonefilter"], in: cloned.path)
        #expect(config.trimmingCharacters(in: .whitespacesAndNewlines) == "blob:none")
        print("live places: \(shares.withLock { $0.count }) progress lines, last \(shares.withLock { $0.last ?? -1 })")

        let disk = LocalDisk()
        let macClaude = try disk.makeFolder(named: "drakkar-live-places-claude")
        defer { try? FileManager.default.removeItem(at: macClaude) }
        let mac = try await MoveSide.connect(
            InProcessHost(claude: ClaudeFolders(root: macClaude)),
            claude: macClaude,
            keepsSessionsByID: false
        )
        let folder = try disk.makeFolder(named: "drakkar-live-places")
        defer { try? FileManager.default.removeItem(at: folder) }
        let repository = folder.appending(path: "sent", directoryHint: .isDirectory)
        try await mac.disk.write("one\n", to: repository.appending(path: "README.md"))
        try await mac.git(["init", "-q", "-b", "main"], in: repository)
        try await mac.git(["add", "README.md"], in: repository)
        try await mac.git(["commit", "-q", "-m", "first"], in: repository)
        let sent = try await PlaceSend(from: mac.client, to: server.client)
            .run(repository.path, as: ProjectID(), to: "~/projects/sent", origin: origin) { _ in }
        #expect(sent.path.path(percentEncoded: false) == "\(home)/projects/sent/")
        let head = try await mac.git(["rev-parse", "HEAD"], in: repository)
        #expect(try await server.git(["rev-parse", "HEAD"], in: sent.path) == head)
        #expect(try await places.list().count == 2)
    }
}
