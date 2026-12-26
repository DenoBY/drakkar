import DrakkarHostDarwin
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The path as git prints it: not standardized, as Foundation drops `/private` only once the folder exists.
private func plainPath(_ url: URL) -> String {
    let path = url.path(percentEncoded: false)
    return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
}

/// The `WorktreeCreate` and `WorktreeRemove` scripts run against a repository on disk, with the hook
/// input Claude Code sends (claude 2.1.301).
@Suite("Worktree hooks", .hangGuard)
struct WorktreeHooksTests {
    private final class Setup: Sendable {
        let temp: TempFolder
        let repo: URL
        let scripts: WorktreeHooks.Paths
        let runner: SystemProcessRunner

        init() async throws {
            temp = try TempFolder()
            repo = try temp.folder("my repo")
            scripts = try WorktreeHooks.write(in: try temp.folder("support dir"))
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
        ///
        /// No time limit, here or in ``remove(_:)``: the script runs git and copies, which under load outlast
        /// any short limit; a hang is the suite's hang guard's to catch.
        func create(
            name: String,
            cwd: URL? = nil,
            agentWorktrees: URL? = nil,
            group: URL? = nil,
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
            if let group {
                environment[WorkspaceEnvironment.group] = plainPath(group)
            }
            if let pane {
                environment[DrakkarEnvironment.agentID] = pane
            }
            if let hook {
                environment[DrakkarEnvironment.hookURL] = hook.url.absoluteString
                environment[DrakkarEnvironment.token] = hook.token
            }
            return try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: ["-c", WorktreeHooks.command(scripts.create)],
                    environment: environment,
                    input: Data(input.utf8)
                )
            )
        }

        /// Runs `worktree-remove` for `path`, with `environment` over the runner's.
        func remove(_ path: String, environment: [String: String] = [:]) async throws -> ProcessResult {
            let input = TranscriptLines.json([
                "session_id": "s", "hook_event_name": "WorktreeRemove", "cwd": path, "worktree_path": path,
            ])
            return try await runner.run(
                ProcessRequest(
                    executable: "/bin/sh",
                    arguments: ["-c", WorktreeHooks.command(scripts.remove)],
                    environment: environment,
                    input: Data(input.utf8)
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
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: setup.runner,
            shell: "/bin/sh"
        )
        let layout = WorktreeLayout(
            root: setup.temp.url.appending(path: "root", directoryHint: .isDirectory),
            repoKey: "r-1"
        )
        #expect(
            try await manager.disk.usedNames(in: setup.repo, layout: layout).contains(WorktreeLocation.agentsFolder)
        )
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

    @Test("Remove keeps a copy whose HEAD got a commit while the script checked it")
    func keepsCopyMovedDuringCheck() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let path = Self.lastLine(try await setup.create(name: "moved", agentWorktrees: folder))
        let copy = URL(filePath: path)
        try await setup.git("checkout", "--quiet", "--detach", in: copy)
        // The first `symbolic-ref` comes after the check read HEAD: the agent commits right then.
        let wrapper = try setup.temp.writeProgram(
            """
            #!/bin/sh
            PATH=${PATH#*:}
            if [ "$3" = symbolic-ref ] && [ ! -e "$0.done" ]; then
              : > "$0.done"
              git "$@"
              status=$?
              git -C "$2" commit --quiet --allow-empty -m meanwhile >/dev/null 2>&1
              exit $status
            fi
            exec git "$@"
            """,
            to: "wrapped/git"
        )
        let searchPath = TestEnvironment.inherited["PATH"] ?? "/usr/bin:/bin"
        let result = try await setup.remove(
            path,
            environment: ["PATH": "\(wrapper.deletingLastPathComponent().path(percentEncoded: false)):\(searchPath)"]
        )
        #expect(result.succeeded)
        #expect(result.stderrText.contains("HEAD moved"))
        #expect(setup.exists(path))
        #expect(try await setup.git("log", "-1", "--format=%s", in: copy) == "meanwhile")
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

    /// Keeps `CLAUDE.md` and `.claude` out of git, as Drakkar's own repository does, with both on disk: without
    /// the folder-only slash, so the pattern hides a link too.
    private static func ignoreClaudeFiles(in setup: Setup, patterns: String = "CLAUDE.md\n.claude\n") async throws {
        try setup.temp.write(patterns, to: "my repo/.gitignore")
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

    /// Where the link at `path` points; `nil` when it is not a link.
    private static func target(_ path: String) -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    private static func isLink(_ path: String) -> Bool {
        target(path) != nil
    }

    /// The repository's `info/exclude` as it is on disk.
    private static func exclude(in setup: Setup) -> Data? {
        FileManager.default.contents(atPath: setup.repo.path(percentEncoded: false) + "/.git/info/exclude")
    }

    /// An agent copy as an earlier Drakkar made it: its own copy of the agent files, with a snapshot.
    private static func copiedAsBefore(_ name: String, in setup: Setup, folder: URL) async throws -> String {
        let path = Self.lastLine(try await setup.create(name: name, agentWorktrees: folder))
        for root in ClaudeAgent.files.roots where isLink(path + "/" + root) {
            try FileManager.default.removeItem(atPath: path + "/" + root)
        }
        await AgentFileCopies.provide(
            from: setup.repo,
            into: URL(filePath: path),
            roots: ClaudeAgent.files.roots,
            files: ClaudeAgent.files,
            platform: DarwinPlatform(processes: setup.runner)
        )
        #expect(await AgentFilesSync(git: CLIGitClient(runner: setup.runner)).record(of: URL(filePath: path)) != nil)
        return path
    }

    @Test("An agent copy links the parent's ignored files, has no record, stays clean and prints only its path")
    func linksClaudeFiles() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup, patterns: "CLAUDE.md\n.claude\nCLAUDE.local.md\nAGENTS.md\n")
        try setup.temp.write("Local rules\n", to: "my repo/CLAUDE.local.md")
        try setup.temp.write("Shared rules\n", to: "my repo/AGENTS.md")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-l1", agentWorktrees: folder)
        #expect(made.succeeded, "\(made.stderrText)")
        #expect(made.stdoutText == plainPath(folder) + "/agent-l1\n")
        let copy = URL(filePath: Self.lastLine(made), directoryHint: .isDirectory)
        let main = plainPath(setup.repo)
        for root in ClaudeAgent.files.roots {
            #expect(Self.target(plainPath(copy) + "/" + root) == main + "/" + root, "\(root)")
        }
        #expect(Self.read(".claude/settings.local.json", in: copy) == "{}\n")
        #expect(try await setup.git("status", "--porcelain", in: copy) == "")
        #expect(try await setup.git("status", "--porcelain") == "")
        let sync = AgentFilesSync(git: CLIGitClient(runner: setup.runner))
        #expect(await sync.record(of: copy) == nil)
        let base = AgentFilesBase(folder: setup.repo, ref: "main")
        #expect(await sync.check(copy, base: base, mergedTip: nil) == .notSynced)
        #expect(try await sync.copyChanges(of: copy) == nil)

        // An edit in the copy is the parent's at once.
        try setup.temp.write("skill\nfrom the agent\n", to: "agents/main/agent-l1/.claude/skills/build/SKILL.md")
        try setup.temp.write("skill\n", to: "agents/main/agent-l1/.claude/skills/new/SKILL.md")
        Self.expectMainIntact(setup, skill: "skill\nfrom the agent\n")
        #expect(Self.read(".claude/skills/new/SKILL.md", in: setup.repo) == "skill\n")
        #expect(Self.isLink(plainPath(copy) + "/.claude"))
    }

    @Test(
        "A root gets a link only where .gitignore hides the link itself: .claude and /.claude do, .claude/ does not",
        arguments: [(".claude\n", true), ("/.claude\n", true), (".claude/\n", false), ("/.claude/\n", false)]
    )
    func linksOnlyHiddenRoots(_ pattern: String, _ linked: Bool) async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup, patterns: "CLAUDE.md\n" + pattern)
        let before = Self.exclude(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-x1", agentWorktrees: folder)
        #expect(made.succeeded, "\(made.stderrText)")
        let copy = Self.lastLine(made)
        #expect(Self.isLink(copy + "/.claude") == linked)
        #expect(linked || !setup.exists(copy + "/.claude"))
        #expect(Self.isLink(copy + "/CLAUDE.md"))
        #expect(try await setup.git("status", "--porcelain", in: URL(filePath: copy)) == "")
        #expect(Self.exclude(in: setup) == before)
    }

    @Test("No link for a root git does not ignore, one the parent tracks, or one it lacks")
    func noLinkForVisibleRoots() async throws {
        let setup = try await Setup()
        try setup.temp.write("CLAUDE.md\n", to: "my repo/.gitignore")
        try setup.temp.write("committed\n", to: "my repo/CLAUDE.local.md")
        try await setup.git("add", ".gitignore", "CLAUDE.local.md")
        try await setup.git("commit", "--quiet", "-m", "ignore")
        try setup.temp.write("edited\n", to: "my repo/CLAUDE.local.md")
        // Untracked and not ignored: the parent shows it as new, and so would a link.
        try setup.temp.write("skill\n", to: "my repo/.claude/skills/build/SKILL.md")
        let before = Self.exclude(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-n1", agentWorktrees: folder)
        #expect(made.succeeded, "\(made.stderrText)")
        let copy = Self.lastLine(made)
        #expect(!setup.exists(copy + "/CLAUDE.md") && !Self.isLink(copy + "/CLAUDE.md"))
        #expect(!setup.exists(copy + "/.claude") && !Self.isLink(copy + "/.claude"))
        #expect(!Self.isLink(copy + "/CLAUDE.local.md"))
        #expect((try? String(contentsOfFile: copy + "/CLAUDE.local.md", encoding: .utf8)) == "committed\n")
        #expect(try await setup.git("status", "--porcelain", in: URL(filePath: copy)) == "")
        #expect(Self.exclude(in: setup) == before)
    }

    @Test(
        "A copy's commit of everything and its merge leave the parent's ignored .claude folder whole",
        arguments: [".claude\n", ".claude/\n"]
    )
    func commitAllKeepsParentFolder(_ pattern: String) async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup, patterns: "CLAUDE.md\n" + pattern)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let copy = URL(filePath: Self.lastLine(try await setup.create(name: "agent-m1", agentWorktrees: folder)))
        try setup.temp.write("two\n", to: "agents/main/agent-m1/file.txt")
        try await setup.git("add", "-A", in: copy)
        try await setup.git("commit", "--quiet", "-m", "work", in: copy)
        #expect(try await setup.git("show", "--name-only", "--format=", "HEAD", in: copy) == "file.txt")
        try await setup.git("merge", "--quiet", "--no-ff", "--no-edit", "drakkar/agent-m1")
        #expect(!Self.isLink(plainPath(setup.repo) + "/.claude"))
        Self.expectMainIntact(setup)
    }

    @Test("Remove takes a linked copy away with its links and leaves the parent's files")
    func removesLinkedCopy() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let path = Self.lastLine(try await setup.create(name: "agent-r1", agentWorktrees: folder))
        try setup.temp.write("skill\nfrom the agent\n", to: "agents/main/agent-r1/.claude/skills/build/SKILL.md")
        let result = try await setup.remove(path)
        #expect(result.succeeded)
        #expect(!setup.exists(path), "\(result.stderrText)")
        Self.expectMainIntact(setup, skill: "skill\nfrom the agent\n")

        let other = Self.lastLine(try await setup.create(name: "agent-r2", agentWorktrees: folder))
        let git = CLIGitClient(runner: setup.runner)
        try await git.removeWorktree(at: URL(filePath: other), force: .none, in: setup.repo)
        #expect(!setup.exists(other))
        Self.expectMainIntact(setup, skill: "skill\nfrom the agent\n")
    }

    @Test("Remove keeps a copy made with its own agent files whose only change is an edit, a new skill or a deletion")
    func removeKeepsAgentFileEdits() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        var paths: [String: String] = [:]
        for name in ["agent-e1", "agent-e2", "agent-e3"] {
            paths[name] = try await Self.copiedAsBefore(name, in: setup, folder: folder)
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

    @Test("Remove takes a copy with unedited own agent files; settings.local.json and worktrees do not count")
    func removeTakesUneditedAgentFiles() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let untouched = try await Self.copiedAsBefore("agent-u1", in: setup, folder: folder)
        #expect(try await setup.remove(untouched).succeeded)
        #expect(!setup.exists(untouched))
        #expect(try await setup.git("branch", "--list", "drakkar/agent-u1") == "")

        let local = try await Self.copiedAsBefore("agent-u2", in: setup, folder: folder)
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
            try await Self.copiedAsBefore("agent-k1", in: setup, folder: folder),
            try await Self.copiedAsBefore("agent-k2", in: setup, folder: folder),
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

    @Test("A reused copy with its own agent files and a snapshot gets no link, even for a root the parent added")
    func reusedCopyKeepsOwnFiles() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup, patterns: "CLAUDE.md\n.claude\nCLAUDE.local.md\n")
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let path = try await Self.copiedAsBefore("agent-o1", in: setup, folder: folder)
        try setup.temp.write("Local rules\n", to: "my repo/CLAUDE.local.md")
        let again = try await setup.create(name: "agent-o1", agentWorktrees: folder)
        #expect(again.succeeded, "\(again.stderrText)")
        #expect(Self.lastLine(again) == path)
        for root in ClaudeAgent.files.roots {
            #expect(!Self.isLink(path + "/" + root), "\(root)")
        }
        #expect(!setup.exists(path + "/CLAUDE.local.md"))
        let sync = AgentFilesSync(git: CLIGitClient(runner: setup.runner))
        #expect(try await sync.copyChanges(of: URL(filePath: path)) == [])
    }

    @Test("A copy from a workspace links the workspace's own files; one from a copy, where those links lead")
    func linksFromWorkspace() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let workspace = setup.temp.url.appending(path: "ws-1", directoryHint: .isDirectory)
        try await setup.git("worktree", "add", "--quiet", "-b", "feature/x", workspace.path(percentEncoded: false))
        await AgentFileCopies.provide(
            from: setup.repo,
            into: workspace,
            roots: ClaudeAgent.files.roots,
            files: ClaudeAgent.files,
            platform: DarwinPlatform(processes: setup.runner)
        )
        try setup.temp.write("skill\nin the workspace\n", to: "ws-1/.claude/skills/build/SKILL.md")

        let folder = setup.temp.url.appending(path: "agents/ws-1", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-l2", cwd: workspace, agentWorktrees: folder)
        let copy = URL(filePath: Self.lastLine(made), directoryHint: .isDirectory)
        #expect(Self.target(plainPath(copy) + "/.claude") == plainPath(workspace) + "/.claude")
        #expect(Self.target(plainPath(copy) + "/CLAUDE.md") == plainPath(workspace) + "/CLAUDE.md")

        // A subagent of that subagent: its links skip the copy's and lead to the workspace's files.
        let nested = Self.lastLine(try await setup.create(name: "agent-l3", cwd: copy, agentWorktrees: folder))
        #expect(Self.target(nested + "/.claude") == plainPath(workspace) + "/.claude")
        #expect(Self.read(".claude/skills/build/SKILL.md", in: URL(filePath: nested)) == "skill\nin the workspace\n")
        #expect(try await setup.git("status", "--porcelain", in: URL(filePath: nested)) == "")
        Self.expectMainIntact(setup)
    }

    @Test("A copy in Claude Code's place inside .claude links CLAUDE.md but gets no .claude that would loop")
    func fallbackSkipsLoop() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let copy = Self.lastLine(try await setup.create(name: "agent-l4"))
        #expect(copy == plainPath(setup.repo) + "/.claude/worktrees/agent-l4")
        #expect(Self.target(copy + "/CLAUDE.md") == plainPath(setup.repo) + "/CLAUDE.md")
        #expect(!FileManager.default.fileExists(atPath: copy + "/.claude"))
        #expect(!Self.isLink(copy + "/.claude"))
    }

    // MARK: - Copy list

    /// The host's filler of agents' copies, with no preferences: `shell` runs its link script.
    private static func filler(runner: any ProcessRunner, shell: (any ProcessRunner)? = nil) -> AgentCopyFiller {
        AgentCopyFiller(
            git: CLIGitClient(runner: runner),
            platform: DarwinPlatform(processes: shell ?? runner),
            agents: AgentDefinitions.known.registry,
            preferences: PreferencesStore(
                backing: PreferencesFile(folder: nil, log: DrakkarLog.silent),
                replicas: ProjectFileStore(folder: nil, log: DrakkarLog.silent)
            )
        )
    }

    @Test("Drakkar links a new copy's synced files, then copies the list, never through them; a reused copy gets links")
    func asksForCopyList() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        try setup.temp.write("lib\n", to: "my repo/vendor.txt")
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let asked = Mutex<[AgentCopyPost]>([])
        let filler = Self.filler(runner: setup.runner)
        receiver.fill.withLock {
            $0 = { post in
                asked.withLock { $0.append(post) }
                _ = try? await filler.fill(
                    post.copy,
                    from: filler.origin(of: post.copy).parent,
                    lists: AgentCopyFiller.Lists(
                        patterns: [".claude/settings.local.json", "vendor.txt"],
                        synced: ClaudeAgent.files.roots
                    ),
                    reused: post.reused
                )
                return true
            }
        }
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-p1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        #expect(made.stdoutText == path + "\n")
        #expect(asked.withLock { $0.map { plainPath($0.copy) } } == [path])
        #expect(asked.withLock { $0.map(\.reused) } == [false])

        let copy = URL(filePath: path, directoryHint: .isDirectory)
        #expect(Self.target(path + "/.claude") == plainPath(setup.repo) + "/.claude")
        #expect(Self.read("vendor.txt", in: copy) == "lib\n")
        // Through the link: the parent's own, never a copy written over it.
        #expect(Self.read(".claude/settings.local.json", in: copy) == "{}\n")
        Self.expectMainIntact(setup)

        try FileManager.default.removeItem(atPath: path + "/vendor.txt")
        let again = try await setup.create(name: "agent-p1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(Self.lastLine(again) == path)
        #expect(asked.withLock { $0.map(\.reused) } == [false, true])
        #expect(Self.read("vendor.txt", in: copy) == nil)
        await server.stop()
    }

    @Test("When Drakkar did nothing for the copy, the hook links the agent's own files itself")
    func linksWhenDrakkarDidNot() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-f1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        #expect(made.stdoutText == path + "\n")
        #expect(Self.target(path + "/.claude") == plainPath(setup.repo) + "/.claude")
        #expect(Self.target(path + "/CLAUDE.md") == plainPath(setup.repo) + "/CLAUDE.md")
        await server.stop()
    }

    @Test("When Drakkar cannot link the synced files, the hook links the agent's own files itself")
    func linksWhenDrakkarCouldNot() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let filler = Self.filler(runner: setup.runner, shell: NoShellRunner(setup.runner))
        // As the host: a copy that throws is one Drakkar did not do.
        receiver.fill.withLock {
            $0 = { post in
                do {
                    _ = try await filler.fill(
                        post.copy,
                        from: filler.origin(of: post.copy).parent,
                        lists: AgentCopyFiller.Lists(patterns: [], synced: ClaudeAgent.files.roots),
                        reused: post.reused
                    )
                    return true
                } catch {
                    return false
                }
            }
        }
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-e1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        #expect(made.stdoutText == path + "\n")
        #expect(Self.target(path + "/.claude") == plainPath(setup.repo) + "/.claude")
        #expect(Self.target(path + "/CLAUDE.md") == plainPath(setup.repo) + "/CLAUDE.md")
        await server.stop()
    }

    @Test("Drakkar answers a long copy at its own deadline, before curl's: the hook links nothing")
    func drakkarAnswersBeforeCurl() async throws {
        #expect(WorktreeHooks.copyTimeout >= HookLimits.standard.copy.components.seconds + 2)
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        // curl and the copy wait past the hang guard: only Drakkar's own deadline lets the hook end.
        let script = setup.scripts.create.path(percentEncoded: false)
        let text = try String(contentsOfFile: script, encoding: .utf8)
        let deadline = "-m \(WorktreeHooks.copyTimeout) "
        #expect(text.contains(deadline))
        try text.replacingOccurrences(of: deadline, with: "-m 3600 ")
            .write(toFile: script, atomically: true, encoding: .utf8)
        let receiver = RecordingHookReceiver(limits: HookLimits(copy: .seconds(1)))
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let stopped = Mutex(false)
        receiver.fill.withLock {
            $0 = { _ in
                do {
                    try await Task.sleep(for: .seconds(3600))
                } catch {
                    stopped.withLock { $0 = true }
                }
                return true
            }
        }
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-d1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        #expect(made.stdoutText == path + "\n")
        #expect(!Self.isLink(path + "/.claude") && !Self.isLink(path + "/CLAUDE.md"))
        #expect(await eventually { stopped.withLock { $0 } })
        await server.stop()
    }

    @Test("Past curl's own deadline the hook links nothing: Drakkar may still be linking")
    func noLinksPastDeadline() async throws {
        let setup = try await Setup()
        try await Self.ignoreClaudeFiles(in: setup)
        // The script as written, with a deadline a test can wait out.
        let script = setup.scripts.create.path(percentEncoded: false)
        let text = try String(contentsOfFile: script, encoding: .utf8)
        let deadline = "-m \(WorktreeHooks.copyTimeout) "
        #expect(text.contains(deadline))
        let short = text.replacingOccurrences(of: deadline, with: "-m 1 ")
        try short.write(toFile: script, atomically: true, encoding: .utf8)
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        receiver.fill.withLock {
            $0 = { _ in
                try? await Task.sleep(for: .seconds(3))
                return true
            }
        }
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-t1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        #expect(made.stdoutText == path + "\n")
        #expect(!Self.isLink(path + "/.claude") && !Self.isLink(path + "/CLAUDE.md"))
        await server.stop()
    }

    @Test("Drakkar links a synced folder inside a tracked one; a root whose link git would see is cloned instead")
    func linksSyncedRoots() async throws {
        let setup = try await Setup()
        try setup.temp.write("docs/private\nnotes/\n", to: "my repo/.gitignore")
        try setup.temp.write("readme\n", to: "my repo/docs/readme.md")
        try await setup.git("add", "--all")
        try await setup.git("commit", "--quiet", "-m", "ignore")
        try setup.temp.write("secret\n", to: "my repo/docs/private/plan.md")
        try setup.temp.write("todo\n", to: "my repo/notes/todo.md")
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let filler = Self.filler(runner: setup.runner)
        receiver.fill.withLock {
            $0 = { post in
                _ = try? await filler.fill(
                    post.copy,
                    from: filler.origin(of: post.copy).parent,
                    lists: AgentCopyFiller.Lists(patterns: [], synced: ["docs/private", "notes"]),
                    reused: post.reused
                )
                return true
            }
        }
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let made = try await setup.create(name: "agent-n1", agentWorktrees: folder, pane: "pane-1", hook: endpoint)
        #expect(made.succeeded, "\(made.stderrText)")
        let path = Self.lastLine(made)
        let copy = URL(filePath: path, directoryHint: .isDirectory)
        #expect(Self.target(path + "/docs/private") == plainPath(setup.repo) + "/docs/private")
        #expect(Self.read("docs/private/plan.md", in: copy) == "secret\n")
        #expect(!Self.isLink(path + "/notes"))
        #expect(Self.read("notes/todo.md", in: copy) == "todo\n")
        #expect(try await setup.git("status", "--porcelain", in: copy) == "")
        await server.stop()
    }

    @Test("Without Drakkar's address, or with nothing listening there, the copy is made and stdout is its path")
    func copyListWithoutDrakkar() async throws {
        let setup = try await Setup()
        let folder = setup.temp.url.appending(path: "agents/main", directoryHint: .isDirectory)
        let receiver = RecordingHookReceiver()
        let server = LocalHookServer(receiver: receiver, token: "t0k")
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
        #expect(!Self.isLink(copy + "/CLAUDE.md"))
        #expect(await AgentFilesSync(git: CLIGitClient(runner: setup.runner)).record(of: URL(filePath: copy)) == nil)
    }
}

// MARK: - A workspace of several repositories

extension WorktreeHooksTests {
    /// A workspace of a folder of several repositories on disk, as Drakkar makes one: `api` and `web` on
    /// `feature/x`, each worktree's marker naming the workspace.
    private struct Group {
        let id = UUID()
        let root: URL
        let folder: URL
        let agents: URL

        func project(_ name: String) -> URL {
            root.appending(path: name, directoryHint: .isDirectory)
        }

        func member(_ name: String) -> URL {
            folder.appending(path: name, directoryHint: .isDirectory)
        }
    }

    /// Makes the folder `root` holding `api` and `web`, itself a repository that ignores them or none, and its
    /// workspace `ws-1` with both projects, a link to the root's `compose.yml` and, without git, its own
    /// `CLAUDE.md`.
    private static func makeGroup(_ setup: Setup, rootIsRepository: Bool) async throws -> Group {
        let root = try setup.temp.folder(rootIsRepository ? "shop" : "ivroshe")
        let location = try setup.temp.folder("location/key-1")
        let group = Group(
            root: root,
            folder: location.appending(path: "ws-1", directoryHint: .isDirectory),
            agents: location.appending(path: "agents/ws-1", directoryHint: .isDirectory)
        )
        try Data("services: {}\n".utf8).write(to: root.appending(path: "compose.yml"))
        for name in ["api", "web"] {
            let project = try setup.temp.folder("\(root.lastPathComponent)/\(name)")
            try await setup.git("init", "--quiet", "--initial-branch=main", in: project)
            try Data("\(name)\n".utf8).write(to: project.appending(path: "file.txt"))
            try await setup.git("add", "--all", in: project)
            try await setup.git("commit", "--quiet", "-m", "initial", in: project)
        }
        if rootIsRepository {
            try Data("api/\nweb/\ncompose.yml\n".utf8).write(to: root.appending(path: ".gitignore"))
            try await setup.git("init", "--quiet", "--initial-branch=main", in: root)
            try await setup.git("add", ".gitignore", in: root)
            try await setup.git("commit", "--quiet", "-m", "initial", in: root)
            try await addMember(setup, from: root, at: group.folder, group: group)
        } else {
            try FileManager.default.createDirectory(at: group.folder, withIntermediateDirectories: true)
            try Data("notes\n".utf8).write(to: group.folder.appending(path: "CLAUDE.md"))
        }
        for name in ["api", "web"] {
            try await addMember(setup, from: group.project(name), at: group.member(name), group: group)
        }
        try FileManager.default.createSymbolicLink(
            at: group.folder.appending(path: "compose.yml"),
            withDestinationURL: root.appending(path: "compose.yml")
        )
        return group
    }

    private static func addMember(_ setup: Setup, from project: URL, at worktree: URL, group: Group) async throws {
        try await setup.git(
            "worktree",
            "add",
            "--quiet",
            "-b",
            "feature/x",
            worktree.path(percentEncoded: false),
            in: project
        )
        let gitdir = try await setup.git("rev-parse", "--absolute-git-dir", in: worktree)
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: plainPath(project),
            name: "ws-1",
            branch: "feature/x",
            base: "main",
            groupID: group.id
        )
        try marker.encoded().write(to: URL(filePath: gitdir).appending(path: DrakkarWorktreeMarker.fileName))
    }

    @Test(
        "A subagent in a workspace of several repositories without git gets a copy of each project, from anywhere in it"
    )
    func copiesEveryProject() async throws {
        let setup = try await Setup()
        let group = try await Self.makeGroup(setup, rootIsRepository: false)
        try FileManager.default.createDirectory(at: group.member("web/src"), withIntermediateDirectories: true)
        for (name, cwd) in [("agent-a1", group.folder), ("agent-a2", group.member("web/src"))] {
            let result = try await setup.create(name: name, cwd: cwd, agentWorktrees: group.agents, group: group.folder)
            #expect(result.succeeded, "\(result.stderrText)")
            let path = Self.lastLine(result)
            #expect(result.stdoutText == path + "\n")
            #expect(path == plainPath(group.agents) + "/" + name)
            for project in ["api", "web"] {
                let copy = URL(filePath: path).appending(path: project)
                #expect(try await setup.git("symbolic-ref", "--short", "HEAD", in: copy) == "drakkar/\(name)")
                let marker = try await setup.marker(of: copy.path(percentEncoded: false))
                #expect(marker.createdBy == .subagent)
                #expect(marker.groupID == group.id)
                #expect(marker.name == name)
                #expect(marker.parent == plainPath(group.member(project)))
                #expect(marker.parentBranch == "feature/x")
                #expect(marker.projectRoot == plainPath(group.project(project)))
            }
            #expect(Self.target(path + "/compose.yml") == plainPath(group.root) + "/compose.yml")
            #expect(Self.target(path + "/CLAUDE.md") == plainPath(group.folder) + "/CLAUDE.md")
        }
    }

    @Test("A subagent's copy of a workspace without git gets links to its own files but none to its .drakkar")
    func copyLinksNoDrakkarFolder() async throws {
        let setup = try await Setup()
        let group = try await Self.makeGroup(setup, rootIsRepository: false)
        let scripts = group.folder.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try Data("setup\n".utf8).write(to: scripts.appending(path: "setup.sh"))
        let result = try await setup.create(
            name: "agent-a3",
            cwd: group.folder,
            agentWorktrees: group.agents,
            group: group.folder
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let path = Self.lastLine(result)
        #expect(Self.target(path + "/CLAUDE.md") == plainPath(group.folder) + "/CLAUDE.md")
        #expect(!setup.exists(path + "/.drakkar"))
        #expect(!Self.isLink(path + "/.drakkar"))
    }

    @Test("With a root that is a repository the copy is the root's own copy, each project's inside it")
    func copiesRootRepository() async throws {
        let setup = try await Setup()
        let group = try await Self.makeGroup(setup, rootIsRepository: true)
        let result = try await setup.create(
            name: "agent-b1",
            cwd: group.folder,
            agentWorktrees: group.agents,
            group: group.folder
        )
        #expect(result.succeeded, "\(result.stderrText)")
        let path = Self.lastLine(result)
        #expect(path == plainPath(group.agents) + "/agent-b1")
        for (copy, project, parent) in [
            (path, group.root, group.folder), (path + "/api", group.project("api"), group.member("api")),
        ] {
            #expect(
                try await setup.git("symbolic-ref", "--short", "HEAD", in: URL(filePath: copy)) == "drakkar/agent-b1"
            )
            let marker = try await setup.marker(of: copy)
            #expect(marker.groupID == group.id)
            #expect(marker.parent == plainPath(parent))
            #expect(marker.projectRoot == plainPath(project))
        }
        #expect(setup.exists(path + "/web/file.txt"))
        // Git ignores the link there, so a commit of everything leaves it out.
        #expect(Self.target(path + "/compose.yml") == plainPath(group.root) + "/compose.yml")
        #expect(try await setup.git("status", "--porcelain", in: URL(filePath: path)) == "")
    }

    @Test(
        "Remove keeps the whole copy of a workspace while one project's copy has work; a clean one goes with its links"
    )
    func removesWholeGroupCopy() async throws {
        let setup = try await Setup()
        let group = try await Self.makeGroup(setup, rootIsRepository: false)
        let path = Self.lastLine(
            try await setup.create(
                name: "agent-c1",
                cwd: group.folder,
                agentWorktrees: group.agents,
                group: group.folder
            )
        )
        let web = URL(filePath: path).appending(path: "web")
        try Data("two\n".utf8).write(to: web.appending(path: "file.txt"))
        try await setup.git("commit", "--quiet", "-am", "work", in: web)
        let kept = try await setup.remove(path)
        #expect(kept.succeeded)
        #expect(kept.stderrText.contains("lacks"))
        #expect(setup.exists(path + "/api/file.txt"))
        #expect(setup.exists(path + "/web/file.txt"))

        try await setup.git("merge", "--quiet", "--no-ff", "-m", "merge", "drakkar/agent-c1", in: group.member("web"))
        let removed = try await setup.remove(path)
        #expect(removed.succeeded, "\(removed.stderrText)")
        #expect(!setup.exists(path))
        for project in ["api", "web"] {
            #expect(try await setup.git("branch", "--list", "drakkar/agent-c1", in: group.project(project)) == "")
        }
        #expect(setup.exists(plainPath(group.root) + "/compose.yml"))
        #expect(setup.exists(plainPath(group.folder) + "/CLAUDE.md"))
    }
}
