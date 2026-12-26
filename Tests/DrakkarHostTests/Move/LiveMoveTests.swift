import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

/// A workspace with a real Claude Code session moves from this Mac's host to a live server, whose Claude Code then
/// resumes the conversation and edits by the new path, and back to this Mac with what it said there; by hand only.
///
/// `DRAKKAR_LIVE_MOVE` is the docker container; `DRAKKAR_LIVE_MOVE_CONFIG` a Claude Code config folder there whose
/// user `dev` signed in to it himself (`CLAUDE_CONFIG_DIR=<folder> claude`), with a proxy in its `settings.json`;
/// `DRAKKAR_LIVE_MOVE_HOST` the Linux `drakkar-host` of this checkout; `DRAKKAR_LIVE_MOVE_CLAUDE` the version of Claude
/// Code the server's host is brought to; `DRAKKAR_LIVE_MOVE_BACKUP`, when set, a folder of this Mac outside Claude
/// Code's projects that keeps a copy of the session's transcript before the move. Everything else goes in a home of the
/// test's own there, removed after it. The test reaches that config only through a link in its home, its host's config,
/// and never reads or copies its sign-in: a copy that refreshes the sign-in ends the original's. What the test's
/// sessions leave in the config's `projects/` goes with the home.
@Suite(
    "A workspace with a live session moves to a live server",
    .enabled(
        if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_MOVE"] != nil
            && ProcessInfo.processInfo.environment["DRAKKAR_LIVE_MOVE_CONFIG"] != nil
    )
)
struct LiveMoveTests {
    private let environment = ProcessInfo.processInfo.environment
    private var container: String { environment["DRAKKAR_LIVE_MOVE"] ?? "" }
    /// The signed-in config the test links, never copies.
    private var signedIn: String { environment["DRAKKAR_LIVE_MOVE_CONFIG"] ?? "" }
    private let docker = "/usr/local/bin/docker"

    /// Runs `script` in the container as `dev`.
    @discardableResult
    private func run(_ script: String, user: String = "dev") async throws -> String {
        let result = try await runToEnd([docker, "exec", "-i", "-u", user, container, "bash", "-c", script])
        guard result.status == 0 else {
            // `claude -p` tells why it failed on stdout.
            throw FixtureError(
                description:
                    "\(script.prefix(160)) exited \(result.status): \(result.errors) \(result.output.suffix(400))"
            )
        }
        return result.output
    }

    @Test("Claude Code is brought to the Mac's version; the agent reads the note, edits by the new path, resumes")
    func move() async throws {
        let version = try #require(environment["DRAKKAR_LIVE_MOVE_CLAUDE"].flatMap(AgentVersion.init))
        let binary = try #require(environment["DRAKKAR_LIVE_MOVE_HOST"])
        let home = "/tmp/dmove-" + UUID().uuidString.prefix(8).lowercased()
        let config = "\(home)/.drakkar-host/claude/config"
        let workspace = Mutex<UUID?>(nil)
        do {
            try await prepare(home: home, config: config, binary: binary)
            try await move(home: home, config: config, version: version) { id in workspace.withLock { $0 = id } }
        } catch {
            try? await tearDown(home: home, workspace: workspace.withLock { $0 })
            throw error
        }
        try await tearDown(home: home, workspace: workspace.withLock { $0 })
    }

    /// Makes the home of the test's own and its host; the agents' Claude Code folder is a link to the signed-in one.
    private func prepare(home: String, config: String, binary: String) async throws {
        try await run(
            "install -d -m 700 '\(home)' '\(home)/bin' '\(home)/.drakkar-host' '\(home)/.drakkar-host/claude' "
                + "&& ln -s '\(signedIn)' '\(config)'"
        )
        let staged = "/var/tmp/" + URL(filePath: home).lastPathComponent + "-host"
        _ = try await runToEnd([docker, "cp", binary, "\(container):\(staged)"])
        try await run(
            "install -o dev -g dev -m 755 '\(staged)' '\(home)/bin/drakkar-host' && rm '\(staged)'",
            user: "root"
        )
    }

    /// Moves a workspace with a real session there; `made` is told the workspace's id, whose folder of sessions
    /// the move makes in the signed-in config.
    private func move(home: String, config: String, version: AgentVersion, made: (UUID) -> Void) async throws {
        // This Mac's host, its Claude Code folder one of the test's own.
        let disk = LocalDisk()
        let macClaude = try disk.makeFolder(named: "drakkar-live-move-claude")
        defer { try? FileManager.default.removeItem(at: macClaude) }
        let mac = try await MoveSide.connect(
            InProcessHost(claude: ClaudeFolders(root: macClaude)),
            claude: macClaude,
            keepsSessionsByID: false
        )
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
            claude: URL(filePath: config),
            keepsSessionsByID: true
        )

        let moving = try await MoveWorkspace.make(on: mac, bigBytes: 100_000)
        made(moving.id)
        // The session that moves is a real one: Claude Code on the server talks it, in a folder of its own.
        try disk.remove(mac.sessionsFolder(of: moving.workspace, id: moving.id))
        let session = UUID().uuidString.lowercased()
        let word = "lighthouse-\(Int.random(in: 1000...9999))"
        let talk = "\(home)/talk"
        try await run(
            "mkdir -p '\(talk)' && cd '\(talk)' && HOME='\(home)' CLAUDE_CONFIG_DIR='\(config)' "
                + "DISABLE_AUTOUPDATER=1 timeout 180 /home/dev/.local/bin/claude -p --session-id \(session) "
                + "'Remember the code word \(word). Reply with just: noted.'"
        )
        let talked = "'\(config)'/projects/\(ProjectFolderName.encode(talk))"
        let transcript = try await run("cat \(talked)/\(session).jsonl")
        if let backup = environment["DRAKKAR_LIVE_MOVE_BACKUP"] {
            try await disk.write(transcript, to: URL(filePath: backup).appending(path: "\(session).jsonl"))
        }
        try await disk.write(
            transcript,
            to: mac.sessionsFolder(of: moving.workspace, id: moving.id).appending(path: "\(session).jsonl")
        )
        // One copy of a session on a machine: the server's goes.
        try await run("rm -rf \(talked) '\(talk)'")

        let place = try await moving.place(on: server, in: URL(filePath: "\(home)/place", directoryHint: .isDirectory))
        let steps = Mutex<[MoveProgress]>([])
        let result = try await WorkspaceMove(
            source: mac.client,
            target: server.client,
            agents: [
                .claude: MoveAgentPair(
                    source: FakeClaude(version.description),
                    target: HostAgentSetupClient(client: server.client, kind: .claude)
                )
            ],
            reconnectWait: .seconds(120)
        )
        .run(
            MovePlan(
                id: UUID(),
                workspace: moving.workspace,
                copy: MoveWorkspace.copy,
                project: place.project,
                layout: place.layout,
                from: "This Mac",
                to: "dev-server"
            )
        ) { step in
            steps.withLock { $0.append(step) }
        }
        print("live move: \(steps.withLock { $0.filter { if case .sending = $0 { false } else { true } } })")
        #expect(steps.withLock { $0.contains(.updatingAgent(.claude, version)) })
        let arrived = result.arrival.workspace.path.path(percentEncoded: false)
        let moved = try #require(result.transcripts[session])
        #expect(
            moved.path(percentEncoded: false)
                == "\(config)/projects/\(ProjectFolderName.workspace(moving.id))/\(session).jsonl"
        )
        #expect(try await !mac.disk.exists(moving.workspace))

        let claude = "\(home)/.drakkar-host/claude/versions/\(version)/linux-arm64/claude"
        let variables =
            "HOME='\(home)' CLAUDE_CONFIG_DIR='\(config)' CLAUDE_CODE_PROJECT_DIR_NAME=\(ProjectFolderName.workspace(moving.id)) "
            + "DISABLE_AUTOUPDATER=1"
        // The first prompt goes as an agent of the host sends it, its hooks to the daemon's listener: the host
        // answers it with the note of the move, and the agent edits where the workspace is now.
        let endpoint = try JSONDecoder().decode(
            HostSuites.HostDaemonTests.Endpoint.self,
            from: Data(try await run("cat '\(home)'/.drakkar-host/machines/*/state/hooks.json").utf8)
        )
        let hooks = try await run("echo '\(home)'/.drakkar-host/machines/*/support/claude-hooks.json")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hooked =
            "DRAKKAR_HOOK_URL=http://127.0.0.1:\(endpoint.port)/hook DRAKKAR_TOKEN=\(endpoint.token) "
            + "DRAKKAR_AGENT_ID=pane-live NO_PROXY=127.0.0.1,localhost no_proxy=127.0.0.1,localhost"
        let noted = try await run(
            "cd '\(arrived)' && \(variables) \(hooked) timeout 240 '\(claude)' -p --resume \(session) "
                + "--settings '\(hooks)' --permission-mode acceptEdits "
                + "'Write a file named moved.txt holding just the word \(word) into the folder of this project. "
                + "Then reply with just the absolute path of that folder.'"
        )
        print("live note: \(noted.trimmingCharacters(in: .whitespacesAndNewlines))")
        let folder = arrived.hasSuffix("/") ? String(arrived.dropLast()) : arrived
        #expect(noted.contains(folder))
        #expect(try await run("cat '\(folder)/moved.txt'").contains(word))
        let byID = try await run(
            "cd '\(arrived)' && \(variables) timeout 180 '\(claude)' -p --resume \(session) "
                + "'What code word did I ask you to remember? Reply with just the word.'"
        )
        print("live resume by id: \(byID.trimmingCharacters(in: .whitespacesAndNewlines))")
        #expect(byID.contains(word))
        let byPath = try await run(
            "cd '\(arrived)' && \(variables) timeout 180 '\(claude)' -p --resume '\(moved.path(percentEncoded: false))' "
                + "'Say the code word once more. Reply with just the word.'"
        )
        print("live resume by path: \(byPath.trimmingCharacters(in: .whitespacesAndNewlines))")
        #expect(byPath.contains(word))

        // Back to this Mac with what the agent did and said there: the server keeps nothing of it.
        let said = try await run("cat '\(moved.path(percentEncoded: false))'")
        let back = try await WorkspaceMove(
            source: server.client,
            target: mac.client,
            agents: [
                .claude: MoveAgentPair(
                    source: HostAgentSetupClient(client: server.client, kind: .claude),
                    target: FakeClaude(version.description)
                )
            ],
            reconnectWait: .seconds(120)
        )
        .run(
            MovePlan(
                id: UUID(),
                workspace: result.arrival.workspace.path,
                copy: MoveWorkspace.copy,
                project: moving.project,
                layout: moving.layout,
                from: "dev-server",
                to: "This Mac"
            )
        ) { _ in }
        #expect(back.arrival.workspace.path == moving.workspace)
        #expect(try await mac.disk.text(of: moving.workspace.appending(path: "moved.txt")).contains(word))
        let returned = try #require(back.transcripts[session])
        #expect(try await mac.disk.text(of: returned) == said)
        let left = try await run(
            "test -e '\(folder)' && echo folder; test -e '\(moved.path(percentEncoded: false))' && echo session; true"
        )
        let kept = left.trimmingCharacters(in: .whitespacesAndNewlines)
        print("live back: \(returned.lastPathComponent), left on the server: \(kept.isEmpty ? "nothing" : kept)")
        #expect(kept.isEmpty)
        await mac.client.disconnect()
        _ = try? await server.client.call(.shutdown, HostShutdownParams())
        await server.client.disconnect()
    }

    /// Stops the test's daemon, whatever became of the test, and removes its home and the folders its sessions made
    /// in the signed-in config: the talk's, and the moved workspace's, named by `workspace`.
    private func tearDown(home: String, workspace: UUID?) async throws {
        // Through the link, which goes with the home after them.
        let config = "\(home)/.drakkar-host/claude/config"
        var folders = ["'\(config)'/projects/\(ProjectFolderName.encode(home + "/talk"))"]
        if let workspace { folders.append("'\(config)'/projects/\(ProjectFolderName.workspace(workspace))") }
        try await run(
            "pkill -f '^\(home)/bin/drakkar-host' || true; rm -rf \(folders.joined(separator: " ")) '\(home)'"
        )
    }
}
