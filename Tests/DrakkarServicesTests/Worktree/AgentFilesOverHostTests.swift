import DrakkarHost
import DrakkarHostDarwin
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

/// `workspace.agentFiles.*`: a client carries a workspace's synced files on this Mac's host, which writes them as the
/// app did (``AgentFilesSamples``).
@Suite("Synced files over the host", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct AgentFilesOverHostTests {
    @Test("Synced files are carried on the host as the app carried them, and their versions and choices go whole")
    func syncedFilesAreCarriedOnTheHost() async throws {
        let engine = HostEngine(
            identity: HostEngine.Identity(hostId: HostID(rawValue: "mac"), build: "test"),
            platform: DarwinPlatform(processes: TempRepository.appRunner),
            storage: .inMemory,
            adapters: HostAgentAdapters([
                ClaudeHostAdapter(
                    folders: ClaudeFolders(
                        root: FileManager.default.temporaryDirectory.appending(path: "no-claude-\(UUID())")
                    )
                )
            ])
        )
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        try await client.connect(over: await engine.connectInMemory())
        let maker = HostWorkspaceMaker(client: client)
        let sync = HostAgentFiles(client: client)
        let skill = AgentFilesSamples.skill
        let lines = AgentFilesSamples.lines

        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try repo.write("README.md", "readme\n")
        try await repo.commitAll("init")
        try repo.write("CLAUDE.md", "Project rules\n")
        try repo.write(skill, lines)
        try repo.write(".claude/agents/reviewer.md", "reviewer\n")
        try repo.write(".claude/settings.local.json", "{}\n")
        let layout = try await maker.layout(
            for: repo.url,
            root: repo.sibling("root"),
            inRepositoryFolder: ".worktrees",
            isRepository: true
        )
        let workspace = try await maker.create(
            WorkspaceOptions(),
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            events: { _ in }
        ).workspace
        let base = AgentFilesBase(folder: repo.url, ref: "main")

        try repo.write(skill, lines.replacingOccurrences(of: "one\n", with: "ONE\n"), in: workspace.path)
        try repo.write(skill, lines.replacingOccurrences(of: "seven\n", with: "SEVEN\n"))
        try repo.write("CLAUDE.md", "Copy rules\n", in: workspace.path)
        try repo.write("CLAUDE.md", "Base rules\n")
        try repo.write(".claude/agents/new.md", "new agent\n", in: workspace.path)
        try repo.write(".claude/agents/reviewer.md", "reviewer v2\n")
        try repo.write("work-ws-1.txt", "work\n", in: workspace.path)
        try await repo.commitAll("work in ws-1", in: workspace.path)
        #expect(await sync.check(workspace.path, base: base, mergedTip: nil) == .unchanged([]))
        try await repo.git("merge", "--quiet", "--no-edit", workspace.branch ?? "HEAD")
        guard case .carried(let carry) = await sync.check(workspace.path, base: base, mergedTip: nil) else {
            Issue.record("Nothing was carried")
            return
        }
        #expect(carry.merged == [skill])
        #expect(carry.conflicts.map(\.path) == ["CLAUDE.md"])

        let gitdir = URL(
            filePath: try await repo.git("rev-parse", "--absolute-git-dir", in: workspace.path)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            directoryHint: .isDirectory
        )
        let store = gitdir.appending(path: AgentFilesRecord.folderName, directoryHint: .isDirectory)
        let main = try await repo.git("rev-parse", "main").trimmingCharacters(in: .whitespacesAndNewlines)
        let realBase = try #require(realpath(repo.url.path(percentEncoded: false), nil))
        defer { free(realBase) }
        let escapedBase = String(cString: realBase).replacingOccurrences(of: "/", with: "\\/")
        let state = try String(contentsOf: store.appending(path: AgentFilesRecord.fileName), encoding: .utf8)
            .replacingOccurrences(of: main, with: "$MAIN")
            .replacingOccurrences(of: escapedBase, with: "$BASE")
        #expect(state == AgentFilesSamples.state)
        for (path, text) in AgentFilesSamples.base {
            #expect(repo.read(path) == text, "\(path)")
        }
        let snapshot = store.appending(path: AgentFilesRecord.snapshotFolder, directoryHint: .isDirectory)
        for (path, text) in AgentFilesSamples.snapshot {
            #expect(repo.read(path, in: snapshot) == text, "\(path)")
        }

        // The versions come down whole, and a choice goes up with its bytes.
        let versions = try #require(await sync.versions(of: "CLAUDE.md", copy: workspace.path))
        #expect(versions.snapshot == Data("Project rules\n".utf8))
        #expect(versions.copy == Data("Copy rules\n".utf8))
        #expect(versions.base == Data("Base rules\n".utf8))
        let choice = AgentFileResolution(
            path: "CLAUDE.md",
            contents: Data("Both rules\n".utf8),
            copy: versions.copy,
            base: versions.base
        )
        #expect(try await sync.resolveForMerge([choice], copy: workspace.path, base: base).isEmpty)
        #expect(repo.read("CLAUDE.md", in: workspace.path) == "Both rules\n")
        #expect(await sync.record(of: workspace.path)?.conflicts == [])
        await #expect(throws: AgentFilesError.notSynced) {
            try await sync.carry(.toBase, copy: repo.url, base: base)
        }
    }
}
