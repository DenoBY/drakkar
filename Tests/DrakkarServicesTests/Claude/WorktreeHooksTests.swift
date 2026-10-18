import DrakkarCore
import Foundation
import Synchronization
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
            var environment = TestEnvironment.inherited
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
        func create(
            name: String,
            cwd: URL? = nil,
            agentWorktrees: URL? = nil,
            pane: String? = nil,
            hook: HookEndpoint? = nil
        ) async throws -> ProcessResult {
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
            if let pane {
                environment[ClaudeEnvironment.agentID] = pane
            }
            if let hook {
                environment[ClaudeEnvironment.hookURL] = hook.url.absoluteString
                environment[ClaudeEnvironment.token] = hook.token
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

    @Test("The marker names the pane from DRAKKAR_AGENT_ID; without one, or with an odd one, it has none")
    func recordsPane() async throws {
        let setup = try await Setup()
        let pane = "0f3c9e2a-7b41-4d6e-9a85-1c2d3e4f5a6b"
        let named = Self.lastLine(try await setup.create(name: "agent-a1", pane: pane))
        #expect(try await setup.marker(of: named).paneID == pane)
        #expect(try await setup.marker(of: named).sessionID == "3a651bcb-7015-4a40-884c-756d61ef59d2")
        let bare = Self.lastLine(try await setup.create(name: "agent-b2"))
        #expect(try await setup.marker(of: bare).paneID == nil)
        let odd = Self.lastLine(try await setup.create(name: "agent-c3", pane: #"x", "createdBy" : "user"#))
        let marker = try await setup.marker(of: odd)
        #expect(marker.paneID == nil)
        #expect(marker.createdBy == .subagent)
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

    private static func read(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    private static func expectMainIntact(_ setup: Setup, skill: String = "skill\n") {
        #expect(read("CLAUDE.md", in: setup.repo) == "Project rules\n")
        #expect(read(".claude/skills/build/SKILL.md", in: setup.repo) == skill)
        #expect(read(".claude/settings.local.json", in: setup.repo) == "{}\n")
    }

    private static func isLink(_ path: String) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil
    }

    @Test("An agent copy gets its own copy of the main checkout's ignored files and a record, and stays clean")
    func copiesClaudeFiles() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-l1", agentWorktrees: folder)
        #expect(made.succeeded, "\(made.stderrText)")
        let copy = URL(filePath: Self.lastLine(made), directoryHint: .isDirectory)
        #expect(Self.read("CLAUDE.md", in: copy) == "Project rules\n")
        #expect(Self.read(".claude/skills/build/SKILL.md", in: copy) == "skill\n")
        #expect(!Self.isLink(copy.path(percentEncoded: false) + "CLAUDE.md"))
        #expect(!Self.isLink(copy.path(percentEncoded: false) + ".claude/skills"))
        // Per workspace: the hook copies no settings.local.json.
        #expect(!setup.exists(copy.path(percentEncoded: false) + ".claude/settings.local.json"))
        #expect(try await setup.git("status", "--porcelain", in: copy) == "")
        let record = try #require(await AgentFilesSync(git: CLIGitClient(runner: setup.runner)).record(of: copy))
        #expect(AgentFilesSync.samePlace(record.base, setup.repo))
        #expect(record.roots == ["CLAUDE.md", ".claude"])
        #expect(record.copyTip == (try await setup.git("rev-parse", "HEAD", in: copy)))

        // An edit in the copy stays there until a merge.
        try setup.temp.write("skill\nfrom the agent\n", to: "agents/main/agent-l1/.claude/skills/build/SKILL.md")
        Self.expectMainIntact(setup)
    }

    @Test("A merged agent copy's skill edit reaches the main checkout, settings.local.json and worktrees never")
    func carriesMergedAgentCopy() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let copy = URL(filePath: Self.lastLine(try await setup.create(name: "agent-s1", agentWorktrees: folder)))
        try setup.temp.write("skill\nfrom the agent\n", to: "agents/main/agent-s1/.claude/skills/build/SKILL.md")
        try setup.temp.write(#"{"agent": true}"#, to: "agents/main/agent-s1/.claude/settings.local.json")
        try setup.temp.write("nested\n", to: "agents/main/agent-s1/.claude/worktrees/x/file.txt")
        try setup.temp.write("two\n", to: "agents/main/agent-s1/file.txt")
        try await setup.git("commit", "--quiet", "-am", "work", in: copy)
        try await setup.git("merge", "--quiet", "--no-edit", "drakkar/agent-s1")

        let sync = AgentFilesSync(git: CLIGitClient(runner: setup.runner))
        let check = await sync.check(copy, base: AgentFilesBase(folder: setup.repo, ref: "main"), mergedTip: nil)
        guard case .carried(let carry) = check else {
            Issue.record("not carried: \(check)")
            return
        }
        #expect(carry.carried == [AgentFileChange(path: ".claude/skills/build/SKILL.md", kind: .modified)])
        Self.expectMainIntact(setup, skill: "skill\nfrom the agent\n")
        #expect(!setup.exists(setup.repo.path(percentEncoded: false) + "/.claude/worktrees/x"))

        // Drakkar's cleanup then takes the copy; the main checkout keeps what was carried.
        try await CLIGitClient(runner: setup.runner).removeWorktree(at: copy, force: .none, in: setup.repo)
        Self.expectMainIntact(setup, skill: "skill\nfrom the agent\n")
    }

    @Test("Remove keeps a copy whose only change is an agent-file edit, a new skill or a deleted CLAUDE.md")
    func removeKeepsAgentFileEdits() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        var paths: [String: String] = [:]
        for name in ["agent-e1", "agent-e2", "agent-e3"] {
            paths[name] = Self.lastLine(try await setup.create(name: name, agentWorktrees: folder))
        }
        try setup.temp.write("skill\nedited\n", to: "agents/main/agent-e1/.claude/skills/build/SKILL.md")
        try setup.temp.write("new\n", to: "agents/main/agent-e2/.claude/skills/new/SKILL.md")
        try FileManager.default.removeItem(atPath: try #require(paths["agent-e3"]) + "/CLAUDE.md")
        for (name, path) in paths {
            #expect(try await setup.git("status", "--porcelain", in: URL(filePath: path)) == "")
            let result = try await setup.remove(path)
            #expect(result.succeeded)
            #expect(result.stderrText.contains("its agent files changed"), "\(name): \(result.stderrText)")
            #expect(setup.exists(path))
            #expect(try await setup.git("branch", "--list", "drakkar/\(name)") != "")
        }
        Self.expectMainIntact(setup)
    }

    @Test("Remove takes a copy with unedited agent files as before; settings.local.json and worktrees do not count")
    func removeTakesUneditedAgentFiles() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let untouched = Self.lastLine(try await setup.create(name: "agent-u1", agentWorktrees: folder))
        #expect(try await setup.remove(untouched).succeeded)
        #expect(!setup.exists(untouched))
        #expect(try await setup.git("branch", "--list", "drakkar/agent-u1") == "")

        let local = Self.lastLine(try await setup.create(name: "agent-u2", agentWorktrees: folder))
        try setup.temp.write(#"{"agent": true}"#, to: "agents/main/agent-u2/.claude/settings.local.json")
        try setup.temp.write("nested\n", to: "agents/main/agent-u2/.claude/worktrees/x/file.txt")
        try setup.temp.write("", to: "agents/main/agent-u2/.claude/skills/.DS_Store")
        // Claude Code's own runtime state, as `/loop` leaves it.
        try setup.temp.write("[]\n", to: "agents/main/agent-u2/.claude/scheduled_tasks.json")
        try setup.temp.write("{}\n", to: "agents/main/agent-u2/.claude/routines/.state/run.json")
        let result = try await setup.remove(local)
        #expect(result.succeeded, "\(result.stderrText)")
        #expect(!setup.exists(local), "\(result.stderrText)")
        Self.expectMainIntact(setup)
    }

    @Test("Remove keeps a copy whose nested link points elsewhere, even at the same bytes: links are not followed")
    func removeKeepsRetargetedLink() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        try setup.temp.write("skill\n", to: "my repo/.claude/skills/build/same.md")
        let link = setup.repo.appending(path: ".claude/skills/build/notes.md").path(percentEncoded: false)
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: "SKILL.md")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let paths = [
            Self.lastLine(try await setup.create(name: "agent-k1", agentWorktrees: folder)),
            Self.lastLine(try await setup.create(name: "agent-k2", agentWorktrees: folder)),
        ]
        for (path, target) in zip(paths, ["same.md", "../../../../outside.md"]) {
            let copied = path + "/.claude/skills/build/notes.md"
            #expect(Self.isLink(copied))
            try FileManager.default.removeItem(atPath: copied)
            try FileManager.default.createSymbolicLink(atPath: copied, withDestinationPath: target)
            let result = try await setup.remove(path)
            #expect(result.succeeded)
            #expect(result.stderrText.contains("its agent files changed"), "\(target): \(result.stderrText)")
            #expect(setup.exists(path))
        }
    }

    @Test("A copy from a workspace with a record takes the workspace's own files and goes back to it")
    func copiesFromWorkspace() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let workspace = setup.temp.url.appending(path: "ws-1", directoryHint: .isDirectory)
        try await setup.git("worktree", "add", "--quiet", "-b", "feature/x", workspace.path(percentEncoded: false))
        await AgentFileCopies.provide(from: setup.repo, into: workspace, runner: setup.runner)
        try setup.temp.write("skill\nin the workspace\n", to: "ws-1/.claude/skills/build/SKILL.md")

        let folder = setup.temp.url.appending(path: "agents/ws-1", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-l2", cwd: workspace, agentWorktrees: folder)
        let copy = URL(filePath: Self.lastLine(made), directoryHint: .isDirectory)
        #expect(Self.read(".claude/skills/build/SKILL.md", in: copy) == "skill\nin the workspace\n")
        let record = try #require(await AgentFilesSync(git: CLIGitClient(runner: setup.runner)).record(of: copy))
        #expect(AgentFilesSync.samePlace(record.base, workspace))
        Self.expectMainIntact(setup)
    }

    @Test("A copy from a workspace made with links copies the main checkout's files and is never synced")
    func linkedWorkspaceIsNotSynced() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let workspace = setup.temp.url.appending(path: "ws-old", directoryHint: .isDirectory)
        try await setup.git("worktree", "add", "--quiet", "-b", "feature/old", workspace.path(percentEncoded: false))
        // As the earlier Drakkar left it: links to the main checkout's entries.
        try FileManager.default.createDirectory(
            at: workspace.appending(path: ".claude"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(
            atPath: workspace.path(percentEncoded: false) + "/.claude/skills",
            withDestinationPath: setup.repo.path(percentEncoded: false) + "/.claude/skills"
        )
        let folder = setup.temp.url.appending(path: "agents/ws-old", directoryHint: .isDirectory)
        let copy = URL(
            filePath: Self.lastLine(try await setup.create(name: "agent-l3", cwd: workspace, agentWorktrees: folder))
        )
        #expect(!Self.isLink(copy.path(percentEncoded: false) + "/.claude/skills"))
        #expect(Self.read(".claude/skills/build/SKILL.md", in: copy) == "skill\n")
        let sync = AgentFilesSync(git: CLIGitClient(runner: setup.runner))
        #expect(await sync.record(of: copy) == nil)
        #expect(
            await sync.check(copy, base: AgentFilesBase(folder: workspace, ref: "feature/old"), mergedTip: nil)
                == .notSynced
        )

        // The old workspace's links are never followed: removing it leaves the main checkout's files.
        try await CLIGitClient(runner: setup.runner).removeWorktree(at: workspace, force: .dirty, in: setup.repo)
        Self.expectMainIntact(setup)
    }

    @Test("A copy in Claude Code's place inside .claude gets CLAUDE.md but no .claude that would loop")
    func fallbackSkipsLoop() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let copy = Self.lastLine(try await setup.create(name: "agent-l4"))
        #expect(copy == plainPath(setup.repo) + "/.claude/worktrees/agent-l4")
        #expect((try? String(contentsOfFile: copy + "/CLAUDE.md", encoding: .utf8)) == "Project rules\n")
        #expect(!Self.isLink(copy + "/CLAUDE.md"))
        #expect(!FileManager.default.fileExists(atPath: copy + "/.claude"))
    }

    // MARK: - Copy list

    @Test("A new copy gets the copy list from Drakkar before its agent files; a reused one is not asked again")
    func asksForCopyList() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let server = LocalHookServer(token: "t0k")
        let endpoint = try await server.start()
        let asked = Mutex<[AgentCopyRequest]>([])
        let agentFilesFirst = Mutex(false)
        await server.provideAgentCopyFiles { request in
            asked.withLock { $0.append(request) }
            let copy = request.copy.path(percentEncoded: false)
            agentFilesFirst.withLock { $0 = FileManager.default.fileExists(atPath: copy + "CLAUDE.md") }
            try? FileManager.default.createDirectory(
                at: request.copy.appending(path: ".claude"),
                withIntermediateDirectories: true
            )
            try? Data("copied\n".utf8).write(to: request.copy.appending(path: ".claude/settings.local.json"))
            try? Data("lib\n".utf8).write(to: request.copy.appending(path: "vendor.txt"))
        }
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-p1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        #expect(made.stdoutText == path + "\n")
        #expect(asked.withLock { $0.map(\.agentID) } == ["pane-1"])
        #expect(asked.withLock { $0.map { plainPath($0.copy) } } == [path])
        #expect(!agentFilesFirst.withLock { $0 })

        let copy = URL(filePath: path, directoryHint: .isDirectory)
        #expect(Self.read("vendor.txt", in: copy) == "lib\n")
        // The agent files came after and left the copied file alone.
        #expect(Self.read("CLAUDE.md", in: copy) == "Project rules\n")
        #expect(Self.read(".claude/skills/build/SKILL.md", in: copy) == "skill\n")
        #expect(Self.read(".claude/settings.local.json", in: copy) == "copied\n")
        Self.expectMainIntact(setup)

        let again = try await setup.create(name: "agent-p1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(Self.lastLine(again) == path)
        #expect(asked.withLock { $0.count } == 1)
        await server.stop()
    }

    @Test("Without Drakkar's address, or with nothing listening there, the copy is made and stdout is its path")
    func copyListWithoutDrakkar() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let server = LocalHookServer(token: "t0k")
        let gone = try await server.start()
        await server.stop()
        let hooks: [(String, HookEndpoint?)] = [("agent-q1", nil), ("agent-q2", gone)]
        for (name, hook) in hooks {
            let made = try await setup.create(name: name, agentWorktrees: folder, hook: hook)
            #expect(made.succeeded, "\(made.stderrText)")
            #expect(made.stdoutText == plainPath(folder) + "/\(name)\n")
            #expect(try await setup.marker(of: Self.lastLine(made)).createdBy == .subagent)
        }
    }

    @Test("A copy of a repository that tracks CLAUDE.md keeps the checked-out file")
    func trackedStays() async throws {
        let setup = try await Setup()
        try setup.temp.write("committed\n", to: "my repo/CLAUDE.md")
        try await setup.git("add", "CLAUDE.md")
        try await setup.git("commit", "--quiet", "-m", "rules")
        try setup.temp.write("edited\n", to: "my repo/CLAUDE.md")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let copy = Self.lastLine(try await setup.create(name: "agent-l5", agentWorktrees: folder))
        #expect((try? String(contentsOfFile: copy + "/CLAUDE.md", encoding: .utf8)) == "committed\n")
        #expect(await AgentFilesSync(git: CLIGitClient(runner: setup.runner)).record(of: URL(filePath: copy)) == nil)
    }
}
