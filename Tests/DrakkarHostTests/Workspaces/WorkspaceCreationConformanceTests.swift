import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Foundation
import Synchronization
import Testing

/// `workspace.*` creations: what every host does the same when a client makes workspaces on it.
extension HostSuites.HostConformanceTests {
    @Test(arguments: HostKind.allCases)
    func workspacesAreMadeOnTheHost(kind: HostKind) async throws {
        // Claude's agent files, as a server's host has them.
        let host = kind == .inProcess ? InProcessHost(agents: AgentRegistry([ClaudeAgent.profile])) : try kind.start()
        let client = client(of: host)
        try await client.connect(over: try await host.connect())
        let git = HostGitClient(client: client)
        let fixture = try await repository(with: git, on: host)
        let project = fixture.repository
        try await fixture.write([
            (".gitignore", ".env\ntools/\nCLAUDE.md\n.claude/\n"), (".worktreeinclude", ".env\ntools/\n"),
        ])
        try await fixture.git("add", ".gitignore", ".worktreeinclude")
        try await fixture.git("commit", "-q", "-m", "Ignored files")
        // Larger than a read of the plain copy, so a copy of its bytes takes more than one step.
        let env = String(repeating: "KEY=value-of-the-environment\n", count: 100_000)
        try await fixture.write([
            (".env", env), ("tools/run.sh", "echo run\n"), ("CLAUDE.md", "instructions\n"),
            (".claude/skills/review/SKILL.md", "skill\n"),
        ])
        try await fixture.disk.makeExecutable(project.appending(path: "tools/run.sh"))
        let maker = HostWorkspaceMaker(client: client)
        let location = fixture.root.appending(path: "location", directoryHint: .isDirectory)

        let layout = try await maker.layout(
            for: project,
            root: location,
            legacyFolder: ".worktrees",
            isRepository: true
        )
        #expect(layout.root == location)
        #expect(layout.repoKey.hasPrefix("repo-"))
        #expect(try await maker.nextFreeName(in: project, layout: layout, excluding: ["ws-1"]) == "ws-2")

        let events = Mutex<[WorkspaceCreationEvent]>([])
        let made = try await maker.create(
            WorkspaceOptions(base: "main"),
            in: project,
            layout: layout,
            preferences: ProjectPreferences(root: project),
            events: { event in events.withLock { $0.append(event) } }
        )
        let workspace = made.workspace.path
        #expect(made.workspace.name == "ws-1")
        #expect(
            workspace == layout.workspacesFolder(project: project).appending(path: "ws-1", directoryHint: .isDirectory)
        )
        #expect(made.ports != nil)
        #expect(events.withLock { $0.first } == .added(made.workspace))
        let disk = fixture.disk
        #expect(try await text(of: workspace.appending(path: "README.md"), on: disk) == "hello\n")
        // The copy list's files, by the platform's copy, and Claude's files git ignores, by the agent files' copy.
        #expect(try await text(of: workspace.appending(path: ".env"), on: disk) == env)
        let tool = workspace.appending(path: "tools/run.sh").path(percentEncoded: false)
        #expect(try await disk.run(["test", "-x", tool], in: workspace).status == 0)
        #expect(try await text(of: workspace.appending(path: "CLAUDE.md"), on: disk) == "instructions\n")
        #expect(try await text(of: workspace.appending(path: ".claude/skills/review/SKILL.md"), on: disk) == "skill\n")

        try await maker.changeMarker(of: workspace, .branch(from: "ws-1", to: "feature/one"))
        let markerPath = try await disk.run(
            ["git", "rev-parse", "--git-path", DrakkarWorktreeMarker.fileName],
            in: workspace
        )
        .output.trimmingCharacters(in: .whitespacesAndNewlines)
        let markerFile = markerPath.hasPrefix("/") ? URL(filePath: markerPath) : workspace.appending(path: markerPath)
        let marker = try #require(DrakkarWorktreeMarker.decode(try await disk.read(markerFile)))
        #expect(marker.branch == "feature/one")
        #expect(marker.ports == made.ports)
        #expect(await maker.assignPorts(to: [workspace], in: project, layout: layout).isEmpty)

        // What the host refuses comes back as it threw it.
        await #expect(throws: WorktreeError.nameTaken("ws-1")) {
            try await maker.create(
                WorkspaceOptions(name: "ws-1", base: "main"),
                in: project,
                layout: layout,
                preferences: ProjectPreferences(root: project),
                events: { _ in }
            )
        }
        await #expect(throws: WorktreeError.self) {
            try await maker.layout(
                for: fixture.root.appending(path: "nowhere"),
                root: location,
                legacyFolder: ".worktrees",
                isRepository: true
            )
        }
    }

    @Test("A workspace whose host was not reached is no git refusal: nothing was made, and the card says not connected")
    func unreachedCreation() async throws {
        let maker = HostWorkspaceMaker(client: client(of: try HostKind.inProcess.start()))
        let project = URL(filePath: "/tmp/repo", directoryHint: .isDirectory)
        await #expect(throws: WorktreeError.unanswered(mayHaveRun: false)) {
            try await maker.create(
                WorkspaceOptions(base: "main"),
                in: project,
                layout: WorktreeLayout(root: nil, repoKey: "repo", legacyFolder: ".worktrees"),
                preferences: ProjectPreferences(root: project),
                events: { _ in }
            )
        }
    }

    private func text(of file: URL, on disk: any TestDisk) async throws -> String {
        String(bytes: try await disk.read(file), encoding: .utf8) ?? ""
    }
}
