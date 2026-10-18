import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

/// The path as git prints it: not standardized, as Foundation drops `/private` only once the folder exists.
private func plainPath(_ url: URL) -> String {
    let path = url.path(percentEncoded: false)
    return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
}

/// The `WorktreeCreate` and `WorktreeRemove` scripts run against a repository on disk, with the hook
/// input Claude Code sends (claude 2.1.301).
@Suite("Worktree hooks")
struct WorktreeHooksTests {
    private final class Setup: Sendable {
        let temp: TempFolder
        let repo: URL
        let scripts: WorktreeHooks.Paths
        let runner: SystemProcessRunner

        init() async throws {
            temp = try TempFolder()
            repo = try temp.folder("my repo")
            scripts = try WorktreeHooks.write(in: AppSupportFolder(url: try temp.folder("support dir")))
            var environment = ProcessInfo.processInfo.environment
            // The tests may run inside a Drakkar pane.
            environment[WorkspaceEnvironment.agentWorktrees] = nil
            environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
            environment["GIT_AUTHOR_NAME"] = "Test"
            environment["GIT_AUTHOR_EMAIL"] = "test@example.com"
            environment["GIT_COMMITTER_NAME"] = "Test"
            environment["GIT_COMMITTER_EMAIL"] = "test@example.com"
            runner = SystemProcessRunner(environment: environment)
            try await git("init", "--quiet", "--initial-branch=main")
            try temp.write("one\n", to: "my repo/file.txt")
            try await git("add", "--all")
            try await git("commit", "--quiet", "-m", "initial")
        }

        @discardableResult
        func git(_ arguments: String..., in folder: URL? = nil) async throws -> String {
            let result = try await runner.run(
                ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder ?? repo)
            )
            guard result.succeeded else {
                throw GitError.commandFailed(
                    command: arguments.joined(separator: " "),
                    status: result.status,
                    message: result.stderrText
                )
            }
            return result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// Runs `worktree-create` with the input Claude Code sends.
        func create(name: String, cwd: URL? = nil, agentWorktrees: URL? = nil) async throws -> ProcessResult {
            let input = TranscriptLines.json([
                "session_id": "3a651bcb-7015-4a40-884c-756d61ef59d2",
                "transcript_path": "/tmp/t.jsonl",
                "cwd": (cwd ?? repo).path(percentEncoded: false),
                "hook_event_name": "WorktreeCreate",
                "name": name,
            ])
            var environment: [String: String] = [:]
            if let agentWorktrees {
                environment[WorkspaceEnvironment.agentWorktrees] = plainPath(agentWorktrees)
            }
            return try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: ["-c", WorktreeHooks.command(scripts.create)],
                    environment: environment,
                    input: Data(input.utf8),
                    timeout: .seconds(30)
                )
            )
        }

        /// Runs `worktree-remove` for `path`.
        func remove(_ path: String) async throws -> ProcessResult {
            let input = TranscriptLines.json([
                "session_id": "s", "hook_event_name": "WorktreeRemove", "cwd": path, "worktree_path": path,
            ])
            return try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: ["-c", WorktreeHooks.command(scripts.remove)],
                    input: Data(input.utf8),
                    timeout: .seconds(30)
                )
            )
        }

        func marker(of copy: String) async throws -> DrakkarWorktreeMarker {
            let gitdir = try await git("rev-parse", "--absolute-git-dir", in: URL(filePath: copy))
            let data = try Data(contentsOf: URL(filePath: gitdir).appending(path: DrakkarWorktreeMarker.fileName))
            return try #require(DrakkarWorktreeMarker.decode(data))
        }

        func exists(_ path: String) -> Bool {
            FileManager.default.fileExists(atPath: path)
        }
    }

    private static func lastLine(_ result: ProcessResult) -> String {
        result.stdoutText.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
    }

    // MARK: - Settings

    @Test("The hook command quotes the script path for the shell")
    func commandQuoting() {
        let script = URL(filePath: "/Users/me/Library/Application Support/it's/worktree-create")
        #expect(WorktreeHooks.command(script) == #"'/Users/me/Library/Application Support/it'\''s/worktree-create'"#)
    }

    @Test("The scripts are written owner-only")
    func ownerOnly() async throws {
        let setup = try await Setup()
        for script in [setup.scripts.create, setup.scripts.remove] {
            let attributes = try FileManager.default.attributesOfItem(atPath: script.path(percentEncoded: false))
            #expect(attributes[.posixPermissions] as? Int == 0o700)
        }
    }

    // MARK: - Create

    @Test("With DRAKKAR_AGENT_WORKTREES the copy goes there on drakkar/<name>, with a subagent marker")
    func createsInAgentsFolder() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "root/repo-1234/agents/ws 3", directoryHint: .isDirectory)
        let head = try await setup.git("rev-parse", "HEAD")
        let result = try await setup.create(name: "agent-a69a147c9ee25803e", agentWorktrees: folder)
        #expect(result.succeeded, "\(result.stderrText)")
        let path = Self.lastLine(result)
        #expect(path == plainPath(folder) + "/agent-a69a147c9ee25803e")
        // Only the path reaches stdout; git's own messages go to stderr.
        #expect(result.stdoutText == path + "\n")
        #expect(
            try await setup.git("symbolic-ref", "--short", "HEAD", in: URL(filePath: path))
                == "drakkar/agent-a69a147c9ee25803e"
        )
        let marker = try await setup.marker(of: path)
        #expect(marker.createdBy == .subagent)
        #expect(marker.agentName == "agent-a69a147c9ee25803e")
        #expect(marker.name == "agent-a69a147c9ee25803e")
        #expect(marker.branch == "drakkar/agent-a69a147c9ee25803e")
        #expect(marker.base == head)
        #expect(marker.parent == plainPath(setup.repo))
        #expect(marker.parentBranch == "main")
        #expect(marker.projectRoot == plainPath(setup.repo))
        #expect(marker.sessionID == "3a651bcb-7015-4a40-884c-756d61ef59d2")
        #expect(
            setup.exists(
                folder.deletingLastPathComponent().appending(path: ".metadata_never_index").path(percentEncoded: false)
            )
        )
    }

    @Test("A copy made from a workspace names the workspace as its parent and starts at its HEAD")
    func createsFromWorkspace() async throws {
        let setup = try await Setup()
        let workspace = setup.temp.url.appending(path: "ws-1", directoryHint: .isDirectory)
        try await setup.git("worktree", "add", "--quiet", "-b", "feature/x", workspace.path(percentEncoded: false))
        try setup.temp.write("two\n", to: "ws-1/file.txt")
        try await setup.git("commit", "--quiet", "-am", "work", in: workspace)
        let head = try await setup.git("rev-parse", "HEAD", in: workspace)
        let folder = setup.temp.url.appending(path: "agents/ws-1", directoryHint: .isDirectory)
        let result = try await setup.create(
            name: "agent-1",
            cwd: workspace.appending(path: "sub"),
            agentWorktrees: folder
        )
        #expect(!result.succeeded, "a missing cwd fails")
        let made = try await setup.create(name: "agent-1", cwd: workspace, agentWorktrees: folder)
        #expect(made.succeeded, "\(made.stderrText)")
        let marker = try await setup.marker(of: Self.lastLine(made))
        #expect(marker.parent == plainPath(workspace))
        #expect(marker.parentBranch == "feature/x")
        #expect(marker.base == head)
        #expect(marker.projectRoot == plainPath(setup.repo))
    }

    @Test("Without DRAKKAR_AGENT_WORKTREES the copy goes to Claude Code's own place on worktree-<name>")
    func fallsBackWithoutVariable() async throws {
        let setup = try await Setup()
        let result = try await setup.create(name: "agent-b1")
        #expect(result.succeeded, "\(result.stderrText)")
        let path = Self.lastLine(result)
        #expect(path == plainPath(setup.repo) + "/.claude/worktrees/agent-b1")
        #expect(try await setup.git("symbolic-ref", "--short", "HEAD", in: URL(filePath: path)) == "worktree-agent-b1")
        #expect(try await setup.marker(of: path).createdBy == .subagent)
    }

    @Test("When the add under DRAKKAR_AGENT_WORKTREES fails, the copy still goes to Claude Code's place")
    func fallsBackWhenAddFails() async throws {
        let setup = try await Setup()
        // A branch `drakkar` makes `drakkar/<name>` impossible.
        try await setup.git("branch", "drakkar")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let result = try await setup.create(name: "agent-c1", agentWorktrees: folder)
        #expect(result.succeeded, "\(result.stderrText)")
        #expect(Self.lastLine(result) == plainPath(setup.repo) + "/.claude/worktrees/agent-c1")
    }

    @Test(
        "Any name makes a copy: the folder and branch get a safe name, the marker keeps the original",
        arguments: [
            ("feature/x", "feature-x"),
            ("my  new tree", "my-new-tree"),
            ("фича-é", "wt"),
            ("naïve", "na-ve"),
            ("../escape", "escape"),
            ("$(touch pwned)", "touch-pwned"),
            (".hidden", "hidden"),
            ("a..b", "a.b"),
            ("x.lock", "x-lock"),
            ("-rf", "rf"),
            ("name\nother", "name-other"),
            ("", "wt"),
            (String(repeating: "a", count: 120), String(repeating: "a", count: 80)),
        ]
    )
    func sanitizesNames(_ name: String, _ expected: String) async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let result = try await setup.create(name: name, agentWorktrees: folder)
        #expect(result.succeeded, "\(result.stderrText)")
        let path = Self.lastLine(result)
        let made = URL(filePath: path).lastPathComponent
        if expected == "wt" {
            #expect(made.hasPrefix("wt-") || made == "wt", "\(made)")
        } else {
            #expect(made == expected)
        }
        #expect(path == plainPath(folder) + "/" + made)
        let branch = try await setup.git("symbolic-ref", "--short", "HEAD", in: URL(filePath: path))
        #expect(branch == "drakkar/" + made)
        let marker = try await setup.marker(of: path)
        #expect(marker.name == made)
        #expect(marker.agentName == (name.isEmpty ? made : name.replacingOccurrences(of: "\n", with: "")))
        #expect(!setup.exists(setup.repo.appending(path: "pwned").path(percentEncoded: false)))
    }

    @Test("Names that meet in one safe name, or a folder in the way, get -2 and -3")
    func collisions() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: folder.appending(path: "a-b", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        let first = try await setup.create(name: "a/b", agentWorktrees: folder)
        let second = try await setup.create(name: "a b", agentWorktrees: folder)
        #expect(Self.lastLine(first) == plainPath(folder) + "/a-b-2")
        #expect(Self.lastLine(second) == plainPath(folder) + "/a-b-3")
        #expect(try await setup.marker(of: Self.lastLine(second)).agentName == "a b")
        #expect(try await setup.git("branch", "--list", "drakkar/a-b-3") != "")
    }

    @Test("The copy of the same original name is reused, as for claude -w <name> again")
    func reusesExistingCopy() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let first = try await setup.create(name: "feature/x", agentWorktrees: folder)
        let second = try await setup.create(name: "feature/x", agentWorktrees: folder)
        #expect(second.succeeded, "\(second.stderrText)")
        #expect(Self.lastLine(first) == Self.lastLine(second))
    }

    @Test("No workspace may take the name of the folder that holds the subagents' copies")
    func agentsNameTaken() async throws {
        let setup = try await Setup()
        let manager = GitWorktreeManager(
            git: CLIGitClient(runner: setup.runner),
            runner: setup.runner,
            shell: "/bin/sh"
        )
        let layout = WorktreeLayout(
            root: setup.temp.url.appending(path: "root", directoryHint: .isDirectory),
            repoKey: "r-1"
        )
        #expect(try await manager.usedNames(in: setup.repo, layout: layout).contains(WorktreeLocation.agentsFolder))
    }

    // MARK: - Remove

    @Test("Remove takes a clean copy and its merged branch away and exits 0")
    func removesCleanCopy() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let path = Self.lastLine(try await setup.create(name: "entered", agentWorktrees: folder))
        let result = try await setup.remove(path)
        #expect(result.succeeded)
        #expect(result.stdoutText.isEmpty)
        #expect(!setup.exists(path))
        #expect(try await setup.git("branch", "--list", "drakkar/entered") == "")
    }

    @Test("Remove keeps a dirty copy and one with commits the parent lacks, branch and all, still exiting 0")
    func keepsWork() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let dirty = Self.lastLine(try await setup.create(name: "dirty", agentWorktrees: folder))
        try Data("wip\n".utf8).write(to: URL(filePath: dirty).appending(path: "new.txt"))
        let dirtyResult = try await setup.remove(dirty)
        #expect(dirtyResult.succeeded)
        #expect(setup.exists(dirty))

        let committed = Self.lastLine(try await setup.create(name: "committed", agentWorktrees: folder))
        try Data("two\n".utf8).write(to: URL(filePath: committed).appending(path: "file.txt"))
        try await setup.git("commit", "--quiet", "-am", "work", in: URL(filePath: committed))
        let committedResult = try await setup.remove(committed)
        #expect(committedResult.succeeded)
        #expect(committedResult.stderrText.contains("lacks"))
        #expect(setup.exists(committed))
        #expect(try await setup.git("branch", "--list", "drakkar/committed") != "")
    }

    @Test("Remove takes a copy whose commits the parent merged, with its branch")
    func removesMergedCopy() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let path = Self.lastLine(try await setup.create(name: "merged", agentWorktrees: folder))
        try Data("two\n".utf8).write(to: URL(filePath: path).appending(path: "file.txt"))
        try await setup.git("commit", "--quiet", "-am", "work", in: URL(filePath: path))
        try await setup.git("merge", "--quiet", "--no-ff", "-m", "merge", "drakkar/merged")
        let result = try await setup.remove(path)
        #expect(result.succeeded)
        #expect(!setup.exists(path))
        #expect(try await setup.git("branch", "--list", "drakkar/merged") == "")
    }

    @Test("Remove keeps a copy whose detached HEAD got commits; one detached at its base goes")
    func keepsDetachedCommits() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let detached = Self.lastLine(try await setup.create(name: "detached", agentWorktrees: folder))
        let copy = URL(filePath: detached)
        try await setup.git("checkout", "--quiet", "--detach", in: copy)
        try Data("two\n".utf8).write(to: copy.appending(path: "file.txt"))
        try await setup.git("commit", "--quiet", "-am", "detached work", in: copy)
        let tip = try await setup.git("rev-parse", "HEAD", in: copy)
        let result = try await setup.remove(detached)
        #expect(result.succeeded)
        #expect(result.stderrText.contains("detached"))
        #expect(setup.exists(detached))
        #expect(try await setup.git("rev-parse", "HEAD", in: copy) == tip)

        let atBase = Self.lastLine(try await setup.create(name: "at-base", agentWorktrees: folder))
        try await setup.git("checkout", "--quiet", "--detach", in: URL(filePath: atBase))
        #expect(try await setup.remove(atBase).succeeded)
        #expect(!setup.exists(atBase))
        #expect(try await setup.git("branch", "--list", "drakkar/at-base") == "")
    }

    @Test("Remove keeps a copy on a branch the hook did not make, and never deletes that branch")
    func keepsOtherBranch() async throws {
        let setup = try await Setup()
        // An ancestor of main checked out nowhere else: `branch -d` from main would take it.
        try await setup.git("branch", "develop")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let path = Self.lastLine(try await setup.create(name: "switched", agentWorktrees: folder))
        try await setup.git("checkout", "--quiet", "develop", in: URL(filePath: path))
        let result = try await setup.remove(path)
        #expect(result.succeeded)
        #expect(result.stderrText.contains("not on its own branch"))
        #expect(setup.exists(path))
        #expect(try await setup.git("branch", "--list", "develop") != "")
        #expect(try await setup.git("branch", "--list", "drakkar/switched") != "")
    }

    @Test("Remove leaves alone a worktree the hook did not make")
    func leavesOtherWorktrees() async throws {
        let setup = try await Setup()
        let other = setup.temp.url.appending(path: "other", directoryHint: .isDirectory)
        try await setup.git("worktree", "add", "--quiet", "-b", "other", other.path(percentEncoded: false))
        let result = try await setup.remove(other.path(percentEncoded: false))
        #expect(result.succeeded)
        #expect(setup.exists(other.path(percentEncoded: false)))
        let main = try await setup.remove(setup.repo.path(percentEncoded: false))
        #expect(main.succeeded)
        #expect(setup.exists(setup.repo.path(percentEncoded: false)))
    }

    // MARK: - CLAUDE.md and .claude

    /// Keeps `CLAUDE.md` and `.claude/` out of git, as Drakkar's own repository does, with both on disk.
    private static func ignoreClaudeFiles(in setup: Setup) async throws {
        try setup.temp.write("CLAUDE.md\n.claude/\n", to: "my repo/.gitignore")
        try await setup.git("add", ".gitignore")
        try await setup.git("commit", "--quiet", "-m", "ignore")
        try setup.temp.write("Project rules\n", to: "my repo/CLAUDE.md")
        try setup.temp.write("skill\n", to: "my repo/.claude/skills/build/SKILL.md")
        try setup.temp.write("{}\n", to: "my repo/.claude/settings.local.json")
    }

    private static func expectMainIntact(_ setup: Setup) {
        let main = setup.repo
        let read = { (path: String) in try? String(contentsOf: main.appending(path: path), encoding: .utf8) }
        #expect(read("CLAUDE.md") == "Project rules\n")
        #expect(read(".claude/skills/build/SKILL.md") == "skill\n")
        #expect(read(".claude/settings.local.json") == "{}\n")
    }

    private static func linkTarget(_ name: String, in folder: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + name)
    }

    @Test("A copy from a workspace links the main checkout's ignored files, not the workspace's links, and stays clean")
    func linksMainClaudeFiles() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let workspace = setup.temp.url.appending(path: "ws-1", directoryHint: .isDirectory)
        try await setup.git("worktree", "add", "--quiet", "-b", "feature/x", workspace.path(percentEncoded: false))
        await ClaudeFileLinks.link(from: setup.repo, into: workspace, runner: setup.runner)
        let skills = plainPath(setup.repo) + "/.claude/skills"
        #expect(Self.linkTarget(".claude/skills", in: plainPath(workspace)) == skills)

        let folder = setup.temp.url.appending(path: "agents/ws-1", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-l1", cwd: workspace, agentWorktrees: folder)
        #expect(made.succeeded, "\(made.stderrText)")
        let copy = Self.lastLine(made)
        #expect(copy == plainPath(folder) + "/agent-l1")
        #expect(Self.linkTarget("CLAUDE.md", in: copy) == plainPath(setup.repo) + "/CLAUDE.md")
        #expect(Self.linkTarget(".claude", in: copy) == nil)
        #expect(Self.linkTarget(".claude/skills", in: copy) == skills)
        // Per workspace: never a link to the main checkout's.
        #expect(!setup.exists(copy + "/.claude/settings.local.json"))
        #expect(try await setup.git("status", "--porcelain", in: URL(filePath: copy)) == "")
        let exclude = try await setup.git("rev-parse", "--path-format=absolute", "--git-path", "info/exclude")
        #expect((try? String(contentsOfFile: exclude, encoding: .utf8))?.contains("/.claude\n") != true)

        // ExitWorktree's hook, as for any clean copy, takes it with only the links.
        let removed = try await setup.remove(copy)
        #expect(removed.succeeded)
        #expect(!setup.exists(copy))
        Self.expectMainIntact(setup)
    }

    @Test("Drakkar's cleanup of a linked agent copy, git worktree remove without force, takes only the links")
    func cleanupKeepsMain() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let copy = Self.lastLine(try await setup.create(name: "agent-l2", agentWorktrees: folder))
        #expect(Self.linkTarget(".claude/skills", in: copy) != nil)
        let client = CLIGitClient(runner: setup.runner)
        try await client.removeWorktree(at: URL(filePath: copy), force: .none, in: setup.repo)
        #expect(!setup.exists(copy))
        Self.expectMainIntact(setup)
    }

    @Test("A copy in Claude Code's place inside .claude gets CLAUDE.md but no .claude that would loop")
    func fallbackSkipsLoop() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let copy = Self.lastLine(try await setup.create(name: "agent-l3"))
        #expect(copy == plainPath(setup.repo) + "/.claude/worktrees/agent-l3")
        #expect(Self.linkTarget("CLAUDE.md", in: copy) == plainPath(setup.repo) + "/CLAUDE.md")
        #expect(!FileManager.default.fileExists(atPath: copy + "/.claude"))
    }

    @Test("A copy of a repository that tracks CLAUDE.md keeps the checked-out file")
    func trackedStays() async throws {
        let setup = try await Setup()
        try setup.temp.write("committed\n", to: "my repo/CLAUDE.md")
        try await setup.git("add", "CLAUDE.md")
        try await setup.git("commit", "--quiet", "-m", "rules")
        try setup.temp.write("edited\n", to: "my repo/CLAUDE.md")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let copy = Self.lastLine(try await setup.create(name: "agent-l4", agentWorktrees: folder))
        #expect(Self.linkTarget("CLAUDE.md", in: copy) == nil)
        #expect((try? String(contentsOfFile: copy + "/CLAUDE.md", encoding: .utf8)) == "committed\n")
    }
}
