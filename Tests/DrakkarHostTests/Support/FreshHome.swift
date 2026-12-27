import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation

/// A home folder of a test's own on a Linux machine, so its host, daemon and sessions are the test's alone.
///
/// The path stays short: the daemon's sockets live under it only while their paths fit a socket address.
struct FreshHome: Sendable {
    let machine: LinuxMachine
    let path: String
    /// A folder of programs that come first on `PATH`, standing in for the machine's.
    private(set) var programs: String?
    /// Variables of what runs in the home, the daemon a proxy starts among them.
    ///
    /// Its disk is never low: the homes are on the disk of Docker's machine, which other containers fill, and the
    /// machine's notice of it would come among the ones a test expects.
    private(set) var environment: [String: String] = ["DRAKKAR_HOST_LOW_DISK_MIB": "0"]

    init(on machine: LinuxMachine) {
        self.machine = machine
        path = "/tmp/dh-" + UUID().uuidString.prefix(8).lowercased()
    }

    /// The home at `path`, which already exists.
    init(machine: LinuxMachine, path: String) {
        self.machine = machine
        self.path = path
    }

    /// The same home, where the programs in `folder` come first on `PATH`.
    func withPrograms(in folder: String) -> FreshHome {
        var home = self
        home.programs = folder
        return home
    }

    /// The same home, where what runs has `variables` too.
    func with(environment variables: [String: String]) -> FreshHome {
        var home = self
        home.environment.merge(variables) { _, new in new }
        return home
    }

    /// The shell commands that run what follows in this home.
    var prefix: String {
        "export HOME=\(path); mkdir -p \"$HOME\"; " + (programs.map { "export PATH='\($0)':\"$PATH\"; " } ?? "")
            + environment.sorted { $0.key < $1.key }.map { "export \($0.key)=\(MachineDisk.quoted($0.value)); " }
            .joined()
    }
    /// The host's folder.
    var hostFolder: String { path + "/.drakkar-host" }
    /// This machine's folder, as a shell word: its name is the machine's key, which only the host knows.
    var machineFolder: String { "\"$(echo '\(hostFolder)'/machines/*)\"" }
    /// This machine's run folder, as a shell word.
    var runFolder: String { "\"$(echo '\(hostFolder)'/machines/*)/run\"" }
    /// The hook endpoint, as a shell word.
    var hooksFile: String { "\"$(echo '\(hostFolder)'/machines/*)/state/hooks.json\"" }

    /// Runs a shell command line in this home.
    func run(_ line: String) async throws -> ProgramResult {
        try await machine.run(prefix + line)
    }

    /// Opens `proxy --stdio` of `program`, the machine's installed one by default.
    func proxy(program: String? = nil) throws -> ProcessTransport {
        try ProcessTransport(
            machine.shell + [prefix + "exec '\(program ?? machine.hostProgram)' proxy --stdio"],
            environment: machine.environment
        )
    }

    /// A client of the machine's build.
    func client() -> HostClient {
        HostClient(
            identity: HostClient.Identity(
                build: machine.identity.build,
                client: ClientInfo(kind: .mac, id: "host-tests", name: "Host tests"),
                requiresExactBuild: true
            ),
            configuration: .linuxTests
        )
    }

    /// Makes the handshake through a proxy of `program`, and hangs up.
    func handshake(program: String? = nil) async throws -> InitializeResult {
        let client = client()
        let result = try await client.connect(over: try proxy(program: program))
        await client.disconnect()
        return result
    }

    /// Calls `host.shutdown` through a proxy, with its sessions when `endingSessions`.
    func shutDown(endingSessions: Bool = false) async throws(HostError) {
        let client = client()
        defer { Task { await client.disconnect() } }
        let transport: ProcessTransport
        do {
            transport = try proxy()
        } catch {
            throw .offline
        }
        try await client.connect(over: transport)
        _ = try await client.call(.shutdown, HostShutdownParams(endingSessions: endingSessions))
    }

    /// A copy of the machine's `drakkar-host` at `bin/<folder>/drakkar-host`, as a Mac installs a build there.
    ///
    /// - Parameters:
    ///   - folder: The folder under `bin/`, which a Mac names by the build.
    ///   - old: Whether the copy's folder looks installed long ago, past the cleanup's grace.
    /// - Returns: The copy's path.
    /// - Throws: `FixtureError` when the copy cannot be made.
    func install(as folder: String, old: Bool = false) async throws -> String {
        let bin = "\(hostFolder)/bin/\(folder)"
        let line =
            "mkdir -p '\(bin)' && cp '\(machine.hostProgram)' '\(bin)/drakkar-host'"
            + (old ? " && touch -t 200001010000 '\(bin)'" : "")
        let result = try await run(line)
        guard result.status == 0 else { throw FixtureError(description: "install failed: \(result.errors)") }
        return bin + "/drakkar-host"
    }

    func install(version: String) async throws -> (build: String, program: String) {
        let own = machine.identity.build
        let build = version + own.drop { $0 != "+" }
        guard build.utf8.count == own.utf8.count else {
            throw FixtureError(description: "\(version) is not as long as the version of \(own)")
        }
        let program = try await install(as: build)
        let pattern = own.replacing(".", with: "[.]")
        let result = try await run(
            "LC_ALL=C sed 's/\(pattern)/\(build)/g' '\(machine.hostProgram)' >'\(program).new' && chmod 755 '\(program).new' "
                + "&& mv -f '\(program).new' '\(program)' && '\(program)' version"
        )
        guard result.status == 0, result.output.contains("\"\(build)\"") else {
            throw FixtureError(description: "\(build) was not made: \(result.output) \(result.errors)")
        }
        return (build, program)
    }

    /// The pids of this home's processes whose program is `program`, any when `nil`, and whose first argument is
    /// `command`.
    func processes(of program: String?, running command: String) async throws -> [Int32] {
        let line = """
            for p in /proc/[0-9]*; do \
            [ -z '\(program ?? "")' ] || [ "$(readlink "$p/exe")" = '\(program ?? "")' ] || continue; \
            [ "$(tr '\\000' '\\n' <"$p/cmdline" | sed -n 2p)" = '\(command)' ] || continue; \
            tr '\\000' '\\n' <"$p/environ" | grep -qx 'HOME=\(path)' && echo "${p#/proc/}"; \
            done; true
            """
        return try await run(line).output.split(separator: "\n").compactMap { Int32($0) }
    }

    /// Sends `signal` to each of `pids` that is still a process of this home when the signal goes.
    ///
    /// The check and the signal are one shell line: a pid found earlier that now names another process, such as the
    /// machine's shared daemon or another test's, is left alone.
    func signal(_ signal: String, to pids: [Int32]) async throws {
        let line =
            "for pid in \(pids.map(String.init).joined(separator: " ")); do "
            + "tr '\\000' '\\n' </proc/$pid/environ 2>/dev/null | grep -qx 'HOME=\(path)' && kill -\(signal) $pid; "
            + "done; true"
        _ = try await run(line)
    }

    /// Starts `session <id> -- sleep 600` of `program` with `--detach`, as the daemon starts its sessions.
    ///
    /// - Returns: The session's pid, once its socket is there.
    func startSession(_ id: String, program: String) async throws -> Int32 {
        let started = try await run("'\(program)' session \(id) --detach -- sleep 600")
        guard started.status == 0 else { throw FixtureError(description: "No session \(id): \(started.errors)") }
        let socket = "\(runFolder)/sessions/\(id).sock"
        let listening = await eventually { (try? await run("test -S \(socket)"))?.status == 0 }
        guard listening, let pid = try await processes(of: program, running: "session").first else {
            throw FixtureError(description: "The session \(id) does not listen.")
        }
        return pid
    }

    /// Whether the process `pid` runs, and has not ended unreaped.
    func isRunning(_ pid: Int32) async throws -> Bool {
        let state = try await run("sed 's/.*) //' /proc/\(pid)/stat 2>/dev/null | cut -c1").output
        return !state.isEmpty && !state.hasPrefix("Z")
    }

    /// Stops the home's daemon, and any other the test left, and removes the home.
    func remove() async {
        try? await shutDown()
        let left = (try? await processes(of: nil, running: "daemon")) ?? []
        if !left.isEmpty { try? await signal("TERM", to: left) }
        _ = try? await machine.run("rm -rf '\(path)'")
    }
}
