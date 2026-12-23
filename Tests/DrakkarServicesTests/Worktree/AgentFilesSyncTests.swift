import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// A workspace's own agent files go into the main checkout when git says its branch was merged there,
/// and the main checkout's come into the workspace when the workspace took the main branch in.
@Suite("Agent files sync", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct AgentFilesSyncTests {
    static let skill = ".claude/skills/build/SKILL.md"
    static let lines = "one\ntwo\nthree\nfour\nfive\nsix\nseven\n"

    /// A repository that keeps `CLAUDE.md` and `.claude/` out of git, with a skill, an agent, local
    /// settings and an old Claude Code copy on disk, and the manager that makes its workspaces.
    final class Project {
        let repo: TempRepository
        let manager = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: TempRepository.appRunner,
            shell: "/bin/sh"
        )
        /// Counts the processes the sync starts.
        let counter = CountingRunner(TempRepository.appRunner)
        let sync: AgentFilesSync
        let layout: WorktreeLayout
        var base: AgentFilesBase { AgentFilesBase(folder: repo.url, ref: "main") }

        init() async throws {
            repo = try await TempRepository()
            sync = AgentFilesSync(git: CLIGitClient(runner: counter))
            try repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
            try repo.write("README.md", "readme\n")
            try await repo.commitAll("init")
            try repo.write("CLAUDE.md", "Project rules\n")
            try repo.write(AgentFilesSyncTests.skill, AgentFilesSyncTests.lines)
            try repo.write(".claude/agents/reviewer.md", "reviewer\n")
            try repo.write(".claude/settings.local.json", "{}\n")
            try repo.write(".claude/worktrees/agent-old/file.txt", "old copy\n")
            var settings = Settings()
            settings.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
            layout = try await manager.layout(for: repo.url, settings: settings)
        }

        func workspace() async throws -> Workspace {
            try await manager.create(
                WorkspaceOptions(),
                in: repo.url,
                layout: layout,
                preferences: ProjectPreferences(root: repo.url),
                progress: nil
            ).workspace
        }

        func check(_ workspace: Workspace, mergedTip: String? = nil) async -> AgentFilesCheck {
            await sync.check(workspace.path, base: base, mergedTip: mergedTip)
        }

        /// Commits a file of its own in `workspace`, so its branch has work to merge.
        func commitWork(in workspace: Workspace) async throws {
            try repo.write("work-\(workspace.name).txt", "work\n", in: workspace.path)
            try await repo.commitAll("work in \(workspace.name)", in: workspace.path)
        }

        /// Merges the branch of `workspace` into main in the main checkout, as git in a terminal would.
        func mergeIntoMain(_ workspace: Workspace) async throws {
            try await repo.git("merge", "--quiet", "--no-edit", workspace.branch ?? "HEAD")
        }

        func read(_ path: String, in folder: URL? = nil) -> String? {
            repo.read(path, in: folder)
        }
    }

    private static func edited(_ line: String, to text: String) -> String {
        lines.replacingOccurrences(of: line + "\n", with: text + "\n")
    }

    private static func carry(of check: AgentFilesCheck) -> AgentFilesCarry? {
        if case .carried(let carry) = check { return carry }
        return nil
    }

    private static func summary(of reading: AgentFilesReading) -> AgentFilesSummary? {
        if case .read(let summary) = reading { return summary }
        return nil
    }

    /// The folder of the agent files `workspace` and its base last agreed on.
    private static func snapshot(of workspace: Workspace) throws -> URL {
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: workspace.path))
        return gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.snapshotFolder)")
    }

    /// A file or folder given other permissions until ``open()``, which gives back the ones it had.
    final class LockedPath {
        private let full: String
        private let original: mode_t

        init(_ path: String, in folder: URL, mode: mode_t) throws {
            full = folder.appending(path: path).path(percentEncoded: false)
            var info = stat()
            try #require(lstat(full, &info) == 0)
            original = info.st_mode & 0o7777
            try #require(chmod(full, mode) == 0)
        }

        func open() {
            chmod(full, original)
        }
    }

    // MARK: - Into the base

    @Test("Two workspaces that edit different parts of one skill both reach the main checkout once merged")
    func differentPartsBothCarried() async throws {
        let project = try await Project()
        let first = try await project.workspace()
        let second = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("one", to: "ONE"), in: first.path)
        try project.repo.write(Self.skill, Self.edited("seven", to: "SEVEN"), in: second.path)

        try await project.commitWork(in: first)
        #expect(await project.check(first) == .unchanged([]))
        #expect(project.read(Self.skill) == Self.lines)
        try await project.mergeIntoMain(first)
        let carried = try #require(Self.carry(of: await project.check(first)))
        #expect(carried.direction == .toBase)
        #expect(carried.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(project.read(Self.skill) == Self.edited("one", to: "ONE"))

        try await project.commitWork(in: second)
        _ = await project.check(second)
        try await project.mergeIntoMain(second)
        let joined = try #require(Self.carry(of: await project.check(second)))
        #expect(joined.merged == [Self.skill])
        #expect(joined.conflicts.isEmpty)
        #expect(project.read(Self.skill) == "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n")
        #expect(await project.check(second) == .unchanged([]))
        #expect(await project.check(first) == .unchanged([]))
    }

    @Test("The second workspace that edits the same lines is a conflict and the main checkout keeps the first")
    func sameLinesConflict() async throws {
        let project = try await Project()
        let first = try await project.workspace()
        let second = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("four", to: "first's"), in: first.path)
        try project.repo.write(Self.skill, Self.edited("four", to: "second's"), in: second.path)
        for workspace in [first, second] {
            try await project.commitWork(in: workspace)
            _ = await project.check(workspace)
            try await project.mergeIntoMain(workspace)
            _ = await project.check(workspace)
        }
        #expect(project.read(Self.skill) == Self.edited("four", to: "first's"))
        let conflict = AgentFileConflict(path: Self.skill, direction: .toBase, reason: .bothChanged)
        #expect(await project.sync.record(of: second.path)?.conflicts == [conflict])
        #expect(Self.summary(of: await project.sync.summary(of: second.path))?.conflicts == [conflict])
        let versions = try #require(await project.sync.versions(of: Self.skill, copy: second.path))
        #expect(versions.snapshot == Data(Self.lines.utf8))
        #expect(versions.copy == Data(Self.edited("four", to: "second's").utf8))
        #expect(versions.base == Data(Self.edited("four", to: "first's").utf8))

        // Joining the base's lines into the workspace settles it there; main stays as it is.
        let joined = try await project.sync.resolve(conflict, copy: second.path, base: project.base)
        #expect(joined.conflicts.isEmpty)
        #expect(project.read(Self.skill) == Self.edited("four", to: "first's"))
        await #expect(throws: AgentFilesError.noConflict) {
            try await project.sync.resolve(conflict, copy: second.path, base: project.base)
        }
    }

    @Test("Joining into the workspace takes only agent files: a project file or a path out of it is left alone")
    func joinOnlyAgentFiles() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write("README.md", "readme of main\n")
        try project.repo.write("README.md", "readme of the workspace\n", in: workspace.path)
        let paths = ["README.md", "../README.md", ".claude/settings.local.json"]
        let joined = try await project.sync.joinIntoCopy(paths, copy: workspace.path, base: project.base)
        #expect(joined.merged.isEmpty && joined.conflicts.isEmpty)
        #expect(project.read("README.md", in: workspace.path) == "readme of the workspace\n")
        #expect(await project.sync.record(of: workspace.path)?.marked == [])
    }

    @Test("A choice for a merge goes into the workspace with main's version agreed; the merge then carries it")
    func resolveForMergeCarries() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("four", to: "workspace's"), in: workspace.path)
        try project.repo.write(Self.skill, Self.edited("four", to: "main's"))
        let versions = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path))
        let chosen = Self.edited("four", to: "both")
        let resolution = AgentFileResolution(
            path: Self.skill,
            contents: Data(chosen.utf8),
            copy: versions.copy,
            base: versions.base
        )
        #expect(try await project.sync.resolveForMerge([resolution], copy: workspace.path, base: project.base).isEmpty)
        #expect(project.read(Self.skill, in: workspace.path) == chosen)
        #expect(project.read(Self.skill) == Self.edited("four", to: "main's"))
        let agreed = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path))
        #expect(agreed.snapshot == Data(Self.edited("four", to: "main's").utf8))

        try await project.commitWork(in: workspace)
        try await project.mergeIntoMain(workspace)
        _ = await project.check(workspace)
        #expect(project.read(Self.skill) == chosen)
    }

    @Test("A choice made before the workspace's file changed again writes nothing")
    func resolveForMergeRefusesChanged() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("four", to: "workspace's"), in: workspace.path)
        try project.repo.write(Self.skill, Self.edited("four", to: "main's"))
        try project.repo.write("CLAUDE.md", "Workspace rules\n", in: workspace.path)
        let skill = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path))
        let rules = try #require(await project.sync.versions(of: "CLAUDE.md", copy: workspace.path))
        try project.repo.write(Self.skill, Self.edited("four", to: "edited again"), in: workspace.path)
        let resolutions = [
            AgentFileResolution(path: "CLAUDE.md", contents: rules.base, copy: rules.copy, base: rules.base),
            AgentFileResolution(path: Self.skill, contents: skill.base, copy: skill.copy, base: skill.base),
        ]
        let changed = try await project.sync.resolveForMerge(resolutions, copy: workspace.path, base: project.base)
        #expect(changed == [Self.skill])
        #expect(project.read(Self.skill, in: workspace.path) == Self.edited("four", to: "edited again"))
        #expect(project.read("CLAUDE.md", in: workspace.path) == "Workspace rules\n")
        let snapshot = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path)).snapshot
        #expect(snapshot == Data(Self.lines.utf8))
    }

    @Test("A choice that cannot be written, behind a linked folder in the workspace, stops all before any is written")
    func resolveForMergeChecksAllFirst() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write("CLAUDE.md", "Workspace rules\n", in: workspace.path)
        let rules = try #require(await project.sync.versions(of: "CLAUDE.md", copy: workspace.path))
        let agents = workspace.path.appending(path: ".claude/agents")
        try FileManager.default.removeItem(at: agents)
        try FileManager.default.createSymbolicLink(at: agents, withDestinationURL: project.repo.sibling("elsewhere"))
        let resolutions = [
            AgentFileResolution(path: "CLAUDE.md", contents: rules.base, copy: rules.copy, base: rules.base),
            AgentFileResolution(
                path: ".claude/agents/reviewer.md",
                contents: Data("chosen\n".utf8),
                copy: nil,
                base: Data("reviewer\n".utf8)
            ),
        ]
        await #expect(throws: AgentFilesError.self) {
            try await project.sync.resolveForMerge(resolutions, copy: workspace.path, base: project.base)
        }
        #expect(project.read("CLAUDE.md", in: workspace.path) == "Workspace rules\n")
    }

    @Test("A write cut short keeps the files before it written and recorded; the same choices then go through")
    func resolveForMergeCutShort() async throws {
        let project = try await Project()
        let workspace = try await Self.joinedWorkspace(project)
        let notes = ".claude/notes/plan.md"
        try project.repo.write(notes, "main's plan\n")
        try project.repo.write(notes, "workspace's plan\n", in: workspace.path)
        let skill = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path))
        let plan = try #require(await project.sync.versions(of: notes, copy: workspace.path))
        let chosen = Data(Self.edited("four", to: "both").utf8)
        let resolutions = [
            AgentFileResolution(path: Self.skill, contents: chosen, copy: skill.copy, base: skill.base),
            AgentFileResolution(path: notes, contents: plan.base, copy: plan.copy, base: plan.base),
        ]
        // The plan's folder in the snapshot is a link: its write stops after the skill's.
        let gitdir = URL(filePath: try await project.repo.git("rev-parse", "--absolute-git-dir", in: workspace.path))
        let snapshot = gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.snapshotFolder)")
        let linked = snapshot.appending(path: ".claude/notes")
        let parent = linked.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: project.repo.sibling("elsewhere"))
        await #expect(throws: AgentFilesError.self) {
            try await project.sync.resolveForMerge(resolutions, copy: workspace.path, base: project.base)
        }
        #expect(project.read(Self.skill, in: workspace.path).map { Data($0.utf8) } == chosen)
        #expect(await project.sync.record(of: workspace.path)?.marked == [])

        try FileManager.default.removeItem(at: linked)
        #expect(try await project.sync.resolveForMerge(resolutions, copy: workspace.path, base: project.base).isEmpty)
        #expect(project.read(notes, in: workspace.path) == "main's plan\n")
        #expect(try #require(await project.sync.versions(of: notes, copy: workspace.path)).snapshot == plan.base)
    }

    /// A workspace whose skill and main's changed line four, after main was merged into it and main's
    /// lines were joined into its skill between conflict markers, as the app does; the skill starts with
    /// `lead` on both sides, such as a quoted conflict.
    private static func joinedWorkspace(_ project: Project, lead: String = "") async throws -> Workspace {
        try project.repo.write(Self.skill, lead + Self.lines)
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, lead + Self.edited("four", to: "main's"))
        try project.repo.write(Self.skill, lead + Self.edited("four", to: "workspace's"), in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try project.repo.write("main.txt", "main\n")
        try await project.repo.commitAll("main moves on")
        try await project.repo.git("merge", "--quiet", "--no-edit", "main", in: workspace.path)
        let brought = try #require(Self.carry(of: await project.check(workspace)))
        let open = AgentFileConflict(path: Self.skill, direction: .fromBase, reason: .bothChanged)
        #expect(brought.conflicts == [open])
        _ = try await project.sync.resolve(open, copy: workspace.path, base: project.base)
        let joined = try #require(project.read(Self.skill, in: workspace.path))
        let (ours, theirs) = (workspace.path.lastPathComponent, project.repo.url.lastPathComponent)
        #expect(ConflictMarkers.wholeConflict(in: joined, ours: ours, theirs: theirs))
        #expect(await project.sync.record(of: workspace.path)?.marked == [Self.skill])
        return workspace
    }

    @Test("A conflict closes by itself once both sides hold the same file")
    func sameFileClosesConflict() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("four", to: "main's"))
        try project.repo.write(Self.skill, Self.edited("four", to: "workspace's"), in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let carry = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carry.conflicts == [AgentFileConflict(path: Self.skill, direction: .toBase, reason: .bothChanged)])

        let both = Self.edited("four", to: "both")
        try project.repo.write(Self.skill, both)
        #expect(await project.check(workspace) == .unchanged(carry.conflicts))
        try project.repo.write(Self.skill, both, in: workspace.path)
        #expect(await project.check(workspace) == .unchanged([]))
        #expect(await project.sync.record(of: workspace.path)?.conflicts == [])
        let versions = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path))
        #expect(versions.snapshot == Data(both.utf8))
    }

    static let quoted = "Git writes:\n```\n<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> topic\n```\n"

    @Test("Markers Drakkar joined in stay out of main even when main's skill quotes a conflict of its own")
    func joinMarkersBesideQuotedConflict() async throws {
        let project = try await Project()
        let workspace = try await Self.joinedWorkspace(project, lead: Self.quoted)
        try await project.mergeIntoMain(workspace)
        let carry = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carry.conflicts == [AgentFileConflict(path: Self.skill, direction: .toBase, reason: .markers)])
        #expect(project.read(Self.skill) == Self.quoted + Self.edited("four", to: "main's"))

        try project.repo.write(Self.skill, Self.quoted + Self.edited("four", to: "both"), in: workspace.path)
        let settled = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(settled.conflicts.isEmpty)
        #expect(project.read(Self.skill) == Self.quoted + Self.edited("four", to: "both"))
    }

    @Test("Main's other lines merged into a skill that keeps the join's markers leave it marked: main stays clean")
    func baseLinesKeepMarks() async throws {
        let project = try await Project()
        let workspace = try await Self.joinedWorkspace(project)
        let mains = Self.edited("four", to: "main's").replacingOccurrences(of: "one\n", with: "ONE\n")
        try project.repo.write(Self.skill, mains)
        try project.repo.write("main.txt", "main again\n")
        try await project.repo.commitAll("main moves on again")
        try await project.repo.git("merge", "--quiet", "--no-edit", "main", in: workspace.path)
        let brought = try #require(Self.carry(of: await project.check(workspace)))
        #expect(brought.direction == .fromBase)
        #expect(brought.merged == [Self.skill])
        let joined = try #require(project.read(Self.skill, in: workspace.path))
        #expect(joined.hasPrefix("ONE\n") && joined.contains("<<<<<<< "))
        #expect(await project.sync.record(of: workspace.path)?.marked == [Self.skill])

        try project.repo.write("more.txt", "more\n", in: workspace.path)
        try await project.repo.commitAll("more work", in: workspace.path)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let carry = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carry.conflicts == [AgentFileConflict(path: Self.skill, direction: .toBase, reason: .markers)])
        #expect(project.read(Self.skill)?.contains("<<<<<<<") == false)
    }

    @Test("A marked skill grown past the text limit with the join's markers still in stays out of main")
    func largeMarkedFileStays() async throws {
        let project = try await Project()
        let workspace = try await Self.joinedWorkspace(project)
        let joined = try #require(project.read(Self.skill, in: workspace.path))
        let padding = String(repeating: "x", count: AgentFileSet.textLimit) + "\n"
        try project.repo.write(Self.skill, joined + padding, in: workspace.path)
        let now = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(now.conflicts == [AgentFileConflict(path: Self.skill, direction: .toBase, reason: .markers)])
        #expect(project.read(Self.skill) == Self.edited("four", to: "main's"))
    }

    @Test("A new skill quoting a conflict in a code block is carried like any other")
    func newSkillQuotingConflictCarries() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let merges = ".claude/skills/merges/SKILL.md"
        try project.repo.write(merges, Self.quoted, in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.conflicts.isEmpty)
        #expect(carried.carried == [AgentFileChange(path: merges, kind: .added)])
        #expect(project.read(merges) == Self.quoted)
    }

    @Test("A record that does not decode, such as one a newer Drakkar wrote, leaves the copy's edits unread")
    func undecodableRecordIsUnread() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("five", to: "kept"), in: workspace.path)
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: workspace.path))
        let file = gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        try Data(#"{"agent": "claude", "base": "/r", "version": 9}"#.utf8).write(to: file)
        await #expect(throws: AgentFilesError.self) { try await project.sync.copyChanges(of: workspace.path) }
        try FileManager.default.removeItem(at: file)
        #expect(try await project.sync.copyChanges(of: workspace.path) == nil)
    }

    @Test("A workspace merged in a terminal with markers left in its skill leaves main's as it is; settled, it goes")
    func markersStayOutOfBase() async throws {
        let project = try await Project()
        let workspace = try await Self.joinedWorkspace(project)
        let joined = try #require(project.read(Self.skill, in: workspace.path))

        try await project.mergeIntoMain(workspace)
        let carry = try #require(Self.carry(of: await project.check(workspace)))
        let conflict = AgentFileConflict(path: Self.skill, direction: .toBase, reason: .markers)
        #expect(carry.carried.isEmpty)
        #expect(carry.conflicts == [conflict])
        #expect(project.read(Self.skill) == Self.edited("four", to: "main's"))
        let record = try #require(await project.sync.record(of: workspace.path))
        #expect(record.conflicts == [conflict])
        #expect(record.marked == [Self.skill])
        let versions = try #require(await project.sync.versions(of: Self.skill, copy: workspace.path))
        #expect(versions.snapshot == Data(Self.edited("four", to: "main's").utf8))
        #expect(versions.copy == Data(joined.utf8))

        // Carrying now writes nothing while the markers are in.
        let now = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(now.carried.isEmpty)
        #expect(now.conflicts == [conflict])
        #expect(project.read(Self.skill) == Self.edited("four", to: "main's"))

        try project.repo.write(Self.skill, Self.edited("four", to: "both"), in: workspace.path)
        let settled = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(settled.conflicts.isEmpty)
        #expect(settled.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(project.read(Self.skill) == Self.edited("four", to: "both"))
        #expect(await project.sync.record(of: workspace.path)?.marked == [])
    }

    @Test("Markers left in a skill are not merged into main's edit of other lines; settled, both edits join")
    func markersNotMergedIntoBase() async throws {
        let project = try await Project()
        let workspace = try await Self.joinedWorkspace(project)
        let mains = Self.edited("four", to: "main's").replacingOccurrences(of: "one\n", with: "ONE\n")
        try project.repo.write(Self.skill, mains)

        let now = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(now.conflicts == [AgentFileConflict(path: Self.skill, direction: .toBase, reason: .markers)])
        #expect(project.read(Self.skill) == mains)

        try project.repo.write(Self.skill, Self.edited("four", to: "both"), in: workspace.path)
        let settled = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(settled.conflicts.isEmpty)
        #expect(settled.merged == [Self.skill])
        let both = Self.edited("four", to: "both").replacingOccurrences(of: "one\n", with: "ONE\n")
        #expect(project.read(Self.skill) == both)
    }

    @Test("A document whose agreed version quotes a whole conflict still carries")
    func quotedConflictCarries() async throws {
        let quoted = "# Merges\n<<<<<<< HEAD\nours\n=======\ntheirs\n>>>>>>> branch\nEnd\n"
        let project = try await Project()
        try project.repo.write("CLAUDE.md", quoted)
        let workspace = try await project.workspace()
        let edited = quoted.replacingOccurrences(of: "End\n", with: "The end\n")
        try project.repo.write("CLAUDE.md", edited, in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.conflicts.isEmpty)
        #expect(carried.carried == [AgentFileChange(path: "CLAUDE.md", kind: .modified)])
        #expect(project.read("CLAUDE.md") == edited)
    }

    @Test("A fast-forward merge in a terminal that Drakkar never saw coming is still detected")
    func fastForwardFromTerminal() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write("CLAUDE.md", "Project rules\nFrom the agent\n", in: workspace.path)
        try await project.commitWork(in: workspace)
        try await project.repo.git("merge", "--quiet", "--ff-only", workspace.branch ?? "HEAD")
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.carried == [AgentFileChange(path: "CLAUDE.md", kind: .modified)])
        #expect(project.read("CLAUDE.md") == "Project rules\nFrom the agent\n")
    }

    @Test("A squash counts for the tip Drakkar saw merged; one in a terminal waits for Carry now")
    func squashMerge() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("two", to: "squashed"), in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.repo.git("merge", "--quiet", "--squash", workspace.branch ?? "HEAD")
        try await project.repo.git("commit", "--quiet", "-m", "squash")
        #expect(Self.carry(of: await project.check(workspace)) == nil)
        #expect(project.read(Self.skill) == Self.lines)
        let tip = try await project.repo.git("rev-parse", "HEAD", in: workspace.path)
        #expect(Self.carry(of: await project.check(workspace, mergedTip: tip)) != nil)
        #expect(project.read(Self.skill) == Self.edited("two", to: "squashed"))
    }

    @Test("A cherry-pick of main's commit, a commit and its revert, or a merge of main are not merged work")
    func changesOnlyAreNotMerges() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("two", to: "not merged"), in: workspace.path)
        try project.repo.write("main.txt", "main\n")
        let picked = try await project.repo.commitAll("main's fix")
        // -x: the same commit made again within a second would be main's very commit.
        try await project.repo.git("cherry-pick", "-x", picked, in: workspace.path)
        #expect(Self.carry(of: await project.check(workspace))?.direction != .toBase)
        try project.repo.write("undone.txt", "undone\n", in: workspace.path)
        try await project.repo.commitAll("undone", in: workspace.path)
        try await project.repo.git("revert", "--no-edit", "HEAD", in: workspace.path)
        #expect(Self.carry(of: await project.check(workspace))?.direction != .toBase)
        try await project.repo.git("merge", "--quiet", "--no-edit", "main", in: workspace.path)
        #expect(Self.carry(of: await project.check(workspace))?.direction != .toBase)
        #expect(project.read(Self.skill) == Self.lines)
    }

    @Test("An agent file the copy cannot read stays in the base and the snapshot; the one beside it goes")
    func unreadableStops() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("two", to: "carried"), in: workspace.path)
        let locked = try LockedPath(Self.reviewer, in: workspace.path, mode: 0)
        defer { locked.open() }
        let carried = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(carried.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(carried.conflicts.isEmpty)
        #expect(await project.sync.record(of: workspace.path)?.skipped == ["toBase": [Self.reviewer]])
        locked.open()
        #expect(project.read(Self.reviewer) == "reviewer\n")
        #expect(project.read(Self.reviewer, in: try Self.snapshot(of: workspace)) == "reviewer\n")
        #expect(project.read(Self.skill) == Self.edited("two", to: "carried"))
    }

    @Test("A merged file keeps the permissions of the file it replaces")
    func mergedKeepsMode() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let file = project.repo.url.appending(path: Self.skill).path(percentEncoded: false)
        try project.repo.write(Self.skill, Self.edited("one", to: "main's"))
        chmod(file, 0o600)
        try project.repo.write(Self.skill, Self.edited("seven", to: "workspace's"), in: workspace.path)
        let carried = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(carried.merged == [Self.skill])
        var info = stat()
        #expect(lstat(file, &info) == 0)
        #expect(info.st_mode & 0o777 == 0o600)
    }

    @Test("Carry now takes the workspace's edits without a merge")
    func carryNow() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("six", to: "now"), in: workspace.path)
        let carried = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(carried.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(project.read(Self.skill) == Self.edited("six", to: "now"))
        await #expect(throws: AgentFilesError.elsewhere(base: PathKey.real(standardizing: project.repo.url))) {
            try await project.sync.carry(
                .toBase,
                copy: workspace.path,
                base: AgentFilesBase(folder: project.repo.sibling("other"), ref: "main")
            )
        }
    }

    @Test("New and deleted agent files are carried; a folder left empty goes too")
    func newAndDeleted() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(".claude/skills/new/SKILL.md", "new skill\n", in: workspace.path)
        try FileManager.default.removeItem(at: workspace.path.appending(path: ".claude/agents/reviewer.md"))
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(
            carried.carried == [
                AgentFileChange(path: ".claude/agents/reviewer.md", kind: .deleted),
                AgentFileChange(path: ".claude/skills/new/SKILL.md", kind: .added),
            ]
        )
        #expect(project.read(".claude/skills/new/SKILL.md") == "new skill\n")
        #expect(!project.repo.exists(".claude/agents/reviewer.md"))
        #expect(!project.repo.exists(".claude/agents"))
        #expect(project.repo.exists(".claude/skills/build/SKILL.md"))
    }

    @Test("settings.local.json, Claude Code's worktrees and .DS_Store are never carried")
    func neverCarried() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(".claude/settings.local.json", #"{"env": {"PORT": "41000"}}"#, in: workspace.path)
        try project.repo.write(".claude/worktrees/agent-new/file.txt", "new copy\n", in: workspace.path)
        try project.repo.write(".claude/skills/.DS_Store", "finder\n", in: workspace.path)
        try project.repo.write(Self.skill, Self.edited("three", to: "carried"), in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.carried.map(\.path) == [Self.skill])
        #expect(project.read(".claude/settings.local.json") == "{}\n")
        #expect(!project.repo.exists(".claude/worktrees/agent-new"))
        #expect(project.read(".claude/worktrees/agent-old/file.txt") == "old copy\n")
        #expect(!project.repo.exists(".claude/skills/.DS_Store"))
    }

    @Test("A binary file goes whole; changed on both sides it is a conflict and the base keeps its own")
    func binaryWhole() async throws {
        let project = try await Project()
        try Data([0, 1, 2, 3]).write(to: project.repo.url.appending(path: ".claude/skills/build/icon.png"))
        let first = try await project.workspace()
        let second = try await project.workspace()
        try Data([0, 9, 9, 9]).write(to: first.path.appending(path: ".claude/skills/build/icon.png"))
        try Data([0, 7, 7, 7]).write(to: second.path.appending(path: ".claude/skills/build/icon.png"))
        for workspace in [first, second] {
            try await project.commitWork(in: workspace)
            _ = await project.check(workspace)
            try await project.mergeIntoMain(workspace)
            _ = await project.check(workspace)
        }
        let icon = project.repo.url.appending(path: ".claude/skills/build/icon.png")
        #expect(try Data(contentsOf: icon) == Data([0, 9, 9, 9]))
        #expect(
            await project.sync.record(of: second.path)?.conflicts == [
                AgentFileConflict(path: ".claude/skills/build/icon.png", direction: .toBase, reason: .wholeFile)
            ]
        )
    }

    @Test("A carry never writes through a link in the base; the folder it points to is untouched")
    func neverThroughLink() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let outside = project.repo.sibling("shared agents")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: project.repo.url.appending(path: ".claude/agents"))
        try FileManager.default.createSymbolicLink(
            atPath: project.repo.url.path(percentEncoded: false) + "/.claude/agents",
            withDestinationPath: outside.path(percentEncoded: false)
        )
        try project.repo.write(".claude/agents/new.md", "new agent\n", in: workspace.path)
        let carried = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(
            carried.conflicts.contains(
                AgentFileConflict(path: ".claude/agents/new.md", direction: .toBase, reason: .throughLink)
            )
        )
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path(percentEncoded: false)).isEmpty)
    }

    @Test("Two merged workspaces checked at once carry one after the other; both edits arrive")
    func concurrentCarries() async throws {
        let project = try await Project()
        let first = try await project.workspace()
        let second = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("one", to: "ONE"), in: first.path)
        try project.repo.write(Self.skill, Self.edited("seven", to: "SEVEN"), in: second.path)
        for workspace in [first, second] {
            try await project.commitWork(in: workspace)
            _ = await project.check(workspace)
        }
        try await project.mergeIntoMain(first)
        try await project.mergeIntoMain(second)
        let sync = project.sync
        let base = project.base
        async let one = sync.check(first.path, base: base, mergedTip: nil)
        async let two = sync.check(second.path, base: base, mergedTip: nil)
        let results = await [one, two]
        #expect(results.allSatisfy { Self.carry(of: $0)?.conflicts.isEmpty == true })
        #expect(project.read(Self.skill) == "ONE\ntwo\nthree\nfour\nfive\nsix\nSEVEN\n")
    }

    // MARK: - From the base

    @Test("Taking the main branch in brings the main checkout's agent-file edits into the workspace")
    func updateBringsBase() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("seven", to: "workspace's"), in: workspace.path)
        try project.repo.write(Self.skill, Self.edited("one", to: "main's"))
        try project.repo.write(".claude/skills/lint/SKILL.md", "lint\n")
        // An edit in the main checkout alone is not merged code: it stays there.
        #expect(await project.check(workspace) == .unchanged([]))
        #expect(project.read(Self.skill, in: workspace.path) == Self.edited("seven", to: "workspace's"))

        try project.repo.write("main.txt", "main\n")
        try await project.repo.commitAll("main moves on")
        try await project.repo.git("merge", "--quiet", "--no-edit", "main", in: workspace.path)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.direction == .fromBase)
        #expect(project.read(Self.skill, in: workspace.path) == "main's\ntwo\nthree\nfour\nfive\nsix\nworkspace's\n")
        #expect(project.read(".claude/skills/lint/SKILL.md", in: workspace.path) == "lint\n")
        #expect(project.read(Self.skill) == Self.edited("one", to: "main's"))

        // Merged back later, only the workspace's own change goes in.
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        let back = try #require(Self.carry(of: await project.check(workspace)))
        #expect(back.conflicts.isEmpty)
        #expect(project.read(Self.skill) == "main's\ntwo\nthree\nfour\nfive\nsix\nworkspace's\n")
    }

    // MARK: - Not merged

    @Test("A workspace deleted unmerged takes its agent files with it; the main checkout is untouched")
    func deletedUnmerged() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("five", to: "lost"), in: workspace.path)
        try project.repo.write("CLAUDE.md", "lost\n", in: workspace.path)
        try await project.commitWork(in: workspace)
        #expect(await project.check(workspace) == .unchanged([]))
        try await TempRepository.client.removeWorktree(at: workspace.path, force: .dirty, in: project.repo.url)
        #expect(!FileManager.default.fileExists(atPath: workspace.path.path(percentEncoded: false)))
        #expect(project.read(Self.skill) == Self.lines)
        #expect(project.read("CLAUDE.md") == "Project rules\n")
    }

    @Test("A commit reset away is not merged work: the workspace's agent files stay out of main")
    func resetAwayIsNotMerged() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("five", to: "abandoned"), in: workspace.path)
        try await project.commitWork(in: workspace)
        #expect(await project.check(workspace) == .unchanged([]))
        try project.repo.write("main.txt", "main\n")
        try await project.repo.commitAll("main moves on")
        try await project.repo.git("reset", "--quiet", "--hard", "main", in: workspace.path)
        let check = await project.check(workspace)
        #expect(Self.carry(of: check)?.direction != .toBase)
        #expect(project.read(Self.skill) == Self.lines)
        #expect(await project.sync.record(of: workspace.path)?.aheadTip == nil)
    }

    @Test("A workspace without own commits that took a fast-forward of main carries nothing into main")
    func fastForwardIntoCopyIsNotAMerge() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("five", to: "not merged"), in: workspace.path)
        try project.repo.write("main.txt", "main\n")
        try await project.repo.commitAll("main moves on")
        try await project.repo.git("merge", "--quiet", "--ff-only", "main", in: workspace.path)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.direction == .fromBase)
        #expect(project.read(Self.skill) == Self.lines)
        #expect(project.read(Self.skill, in: workspace.path) == Self.edited("five", to: "not merged"))
    }

    @Test("Summary lists what the workspace and the main checkout changed since they agreed")
    func summary() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("one", to: "x"), in: workspace.path)
        try project.repo.write(".claude/agents/reviewer.md", "main's\n")
        let summary = try #require(Self.summary(of: await project.sync.summary(of: workspace.path)))
        #expect(summary.copyChanges == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(summary.baseChanges == [AgentFileChange(path: ".claude/agents/reviewer.md", kind: .modified)])
        #expect(summary.roots == ["CLAUDE.md", ".claude"])
    }

    // MARK: - What worked before stays

    @Test("A check where nothing moved starts no process; a commit in main makes the next one ask git")
    func quietCheckSpawnsNothing() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        _ = await project.check(workspace)
        let before = project.counter.processes
        #expect(await project.check(workspace) == .unchanged([]))
        #expect(project.counter.processes == before)
        try project.repo.write("main.txt", "main\n")
        try await project.repo.commitAll("main moves on")
        _ = await project.check(workspace)
        #expect(project.counter.processes > before)
    }

    @Test("A failed check is not tried again until a commit moves, and says failed at once")
    func failedCheckIsKept() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("three", to: "merged"), in: workspace.path)
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        // A HEAD git cannot read fails every git call in the copy.
        let head = try #require(AgentFilesSync.linkedGitdir(of: workspace.path)).appending(path: "HEAD")
        let original = try Data(contentsOf: head)
        try Data("not a commit\n".utf8).write(to: head)
        #expect(await project.check(workspace) == .failed)
        let before = project.counter.processes
        #expect(await project.check(workspace) == .failed)
        #expect(project.counter.processes == before)
        #expect(project.read(Self.skill) == Self.lines)
        try original.write(to: head)
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
    }

    @Test("A base without agent files gives the copy nothing: no record, no folder, no process later")
    func baseWithoutAgentFiles() async throws {
        let repo = try await TempRepository()
        try repo.write(".gitignore", "CLAUDE.md\n.claude/\n")
        try await repo.commitAll("init")
        let manager = GitWorktreeManager(
            git: TempRepository.client,
            workspaceSettings: WorkspaceSettingsDisk(log: DrakkarLog.silent),
            runner: TempRepository.appRunner,
            shell: "/bin/sh"
        )
        var settings = Settings()
        settings.worktreesFolder = repo.sibling("root").path(percentEncoded: false)
        let layout = try await manager.layout(for: repo.url, settings: settings)
        let workspace = try await manager.create(
            WorkspaceOptions(),
            in: repo.url,
            layout: layout,
            preferences: ProjectPreferences(root: repo.url),
            progress: nil
        ).workspace
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: workspace.path))
        #expect(
            !FileManager.default.fileExists(
                atPath: gitdir.appending(path: AgentFilesRecord.folderName).path(percentEncoded: false)
            )
        )
        #expect(!repo.exists("CLAUDE.md", in: workspace.path))
        #expect(!repo.exists(".claude", in: workspace.path))
        let counter = CountingRunner(TempRepository.appRunner)
        let sync = AgentFilesSync(git: CLIGitClient(runner: counter))
        #expect(
            await sync.check(workspace.path, base: AgentFilesBase(folder: repo.url, ref: "main"), mergedTip: nil)
                == .notSynced
        )
        #expect(counter.processes == 0)
    }

    @Test("A repository nested in .claude is not copied into a workspace or its snapshot")
    func nestedRepositoryLeftOut() async throws {
        let project = try await Project()
        try project.repo.write(".claude/skills/vendored/SKILL.md", "vendored\n")
        try project.repo.write(".claude/skills/vendored/.git/HEAD", "ref: refs/heads/main\n")
        try project.repo.write(".claude/agents/deep/repo/.git", "gitdir: /elsewhere\n")
        let workspace = try await project.workspace()
        #expect(project.read(Self.skill, in: workspace.path) == Self.lines)
        #expect(!project.repo.exists(".claude/skills/vendored", in: workspace.path))
        #expect(!project.repo.exists(".claude/agents/deep/repo", in: workspace.path))
        #expect(project.read(".claude/agents/reviewer.md", in: workspace.path) == "reviewer\n")
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: workspace.path))
        let snapshot = gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.snapshotFolder)")
        #expect(!project.repo.exists(".claude/skills/vendored", in: snapshot))
        #expect(project.read(Self.skill, in: snapshot) == Self.lines)
    }

    // MARK: - Without a record

    @Test("Without a record, only the copy's own untracked synced files that the base lacks or has otherwise differ")
    func unrecordedDifferences() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let roots = ["CLAUDE.md", ".claude", "CLAUDE.local.md"]
        let differences = { () async throws -> [String] in
            try await project.sync.unrecordedDifferences(of: workspace.path, from: project.repo.url, roots: roots)
        }
        let before = project.counter.processes
        #expect(try await differences() == [])
        #expect(project.counter.processes == before, "files that agree ask git nothing")

        try project.repo.write(Self.skill, Self.edited("three", to: "the copy's"), in: workspace.path)
        try project.repo.write(".claude/skills/new/SKILL.md", "new\n", in: workspace.path)
        try project.repo.write(".claude/settings.local.json", #"{"env": {"PORT": "41000"}}"#, in: workspace.path)
        try project.repo.write(".claude/agents/main-only.md", "main's\n")
        // A file the copy's history holds.
        try project.repo.write(Self.reviewer, "tracked\n", in: workspace.path)
        try await project.repo.git("add", "-f", Self.reviewer, in: workspace.path)
        try await project.repo.git("commit", "--quiet", "-m", "track reviewer", in: workspace.path)

        #expect(try await differences() == [Self.skill, ".claude/skills/new/SKILL.md"])
    }

    @Test("Without a record, a link on either side, to a folder root or a file, is compared by what it leads to")
    func unrecordedDifferencesThroughLinks() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let differences = { () async throws -> [String] in
            try await project.sync.unrecordedDifferences(
                of: workspace.path,
                from: project.repo.url,
                roots: ["CLAUDE.md", ".claude", "CLAUDE.local.md"]
            )
        }
        let shared = project.repo.sibling("shared")
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        // The base's own `.claude` and `CLAUDE.md` kept elsewhere behind links, the copy's files copies of theirs.
        try Self.moveBehindLink(".claude", of: project.repo.url, to: shared.appending(path: "claude"))
        try Self.moveBehindLink("CLAUDE.md", of: project.repo.url, to: shared.appending(path: "rules.md"))
        #expect(try await differences() == [])
        try project.repo.write(Self.skill, Self.edited("three", to: "the copy's"), in: workspace.path)
        #expect(try await differences() == [Self.skill])

        // The copy's own links to the base's files, as an agent's copy gets them: its edits are already there.
        let baseClaude = PathKey.real(project.repo.url.appending(path: ".claude"))
        try Self.replaceWithLink(".claude", in: workspace.path, to: baseClaude)
        try Self.replaceWithLink("CLAUDE.md", in: workspace.path, to: PathKey.real(shared.appending(path: "rules.md")))
        #expect(try await differences() == [])

        // A link to other files that hold an edit.
        let other = project.repo.sibling("other-claude")
        try FileManager.default.copyItem(atPath: baseClaude, toPath: other.path(percentEncoded: false))
        try project.repo.write(Self.skill.replacingOccurrences(of: ".claude/", with: ""), "other\n", in: other)
        try Self.replaceWithLink(".claude", in: workspace.path, to: other.path(percentEncoded: false))
        #expect(try await differences() == [Self.skill])
    }

    /// Moves `name` of `folder` to `place`, leaving an absolute link to it in its stead.
    private static func moveBehindLink(_ name: String, of folder: URL, to place: URL) throws {
        try FileManager.default.moveItem(at: folder.appending(path: name), to: place)
        try replaceWithLink(name, in: folder, to: place.path(percentEncoded: false))
    }

    /// Puts a link to `destination` in place of `name` in `folder`.
    private static func replaceWithLink(_ name: String, in folder: URL, to destination: String) throws {
        let path = folder.appending(path: name).path(percentEncoded: false)
        try? FileManager.default.removeItem(atPath: path)
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    // MARK: - Unreadable agent files

    static let reviewer = ".claude/agents/reviewer.md"

    @Test("A folder the base cannot read keeps its files: the copy's edits of them are not written")
    func unreadableBaseFolder() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.reviewer, "workspace's reviewer\n", in: workspace.path)
        try project.repo.write(Self.skill, Self.edited("two", to: "carried"), in: workspace.path)
        let locked = try LockedPath(".claude/agents", in: project.repo.url, mode: 0)
        defer { locked.open() }
        let carried = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(carried.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(await project.sync.record(of: workspace.path)?.skipped == ["toBase": [Self.reviewer]])
        locked.open()
        #expect(project.read(Self.reviewer) == "reviewer\n")
        #expect(project.read(Self.reviewer, in: try Self.snapshot(of: workspace)) == "reviewer\n")
        #expect(project.read(Self.skill) == Self.edited("two", to: "carried"))
    }

    @Test("Files in a copy's folder that lists but cannot be entered stay in the base and the snapshot")
    func unenterableCopyFolder() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let locked = try LockedPath(".claude/agents", in: workspace.path, mode: 0o644)
        defer { locked.open() }
        let carried = try await project.sync.carry(.toBase, copy: workspace.path, base: project.base)
        #expect(carried.isEmpty)
        let skipped = try #require(await project.sync.record(of: workspace.path)?.skipped["toBase"])
        #expect(skipped.contains(Self.reviewer))
        locked.open()
        #expect(project.read(Self.reviewer) == "reviewer\n")
        #expect(project.read(Self.reviewer, in: try Self.snapshot(of: workspace)) == "reviewer\n")
    }

    @Test("A file Drakkar's snapshot cannot read is left alone on every side, either way")
    func unreadableSnapshot() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.reviewer, "workspace's reviewer\n", in: workspace.path)
        try project.repo.write(Self.reviewer, "main's reviewer\n")
        let snapshot = try Self.snapshot(of: workspace)
        let locked = try LockedPath(Self.reviewer, in: snapshot, mode: 0)
        defer { locked.open() }
        #expect(try await project.sync.carry(.toBase, copy: workspace.path, base: project.base).isEmpty)
        #expect(try await project.sync.carry(.fromBase, copy: workspace.path, base: project.base).isEmpty)
        let record = try #require(await project.sync.record(of: workspace.path))
        #expect(record.skipped == ["toBase": [Self.reviewer], "fromBase": [Self.reviewer]])
        locked.open()
        #expect(project.read(Self.reviewer) == "main's reviewer\n")
        #expect(project.read(Self.reviewer, in: workspace.path) == "workspace's reviewer\n")
        #expect(project.read(Self.reviewer, in: snapshot) == "reviewer\n")
    }

    /// A workspace that edited its skill and its reviewer, the reviewer made unreadable, merged into main
    /// and checked.
    private struct PartlyCarried {
        let workspace: Workspace
        /// What the check after the merge carried.
        let carry: AgentFilesCarry
        /// The reviewer's lock.
        let locked: LockedPath
    }

    private static func partlyCarried(_ project: Project) async throws -> PartlyCarried {
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("one", to: "merged"), in: workspace.path)
        try project.repo.write(Self.reviewer, "workspace's reviewer\n", in: workspace.path)
        let locked = try LockedPath(Self.reviewer, in: workspace.path, mode: 0)
        do {
            try await project.commitWork(in: workspace)
            _ = await project.check(workspace)
            try await project.mergeIntoMain(workspace)
            let carried = try #require(Self.carry(of: await project.check(workspace)))
            return PartlyCarried(workspace: workspace, carry: carried, locked: locked)
        } catch {
            locked.open()
            throw error
        }
    }

    @Test("A merged copy carries what it reads, moves its tip and keeps the unreadable file for later")
    func partialCarryAdvances() async throws {
        let project = try await Project()
        let partly = try await Self.partlyCarried(project)
        let (workspace, carried, locked) = (partly.workspace, partly.carry, partly.locked)
        defer { locked.open() }
        #expect(carried.direction == .toBase)
        #expect(carried.carried == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(project.read(Self.skill) == Self.edited("one", to: "merged"))
        let head = try await project.repo.git("rev-parse", "HEAD", in: workspace.path)
        let record = try #require(await project.sync.record(of: workspace.path))
        #expect(record.copyTip == head)
        #expect(record.skipped == ["toBase": [Self.reviewer]])
        locked.open()
        #expect(project.read(Self.reviewer) == "reviewer\n")
    }

    @Test("Readable again, a file set aside goes on the next check without any commit moving")
    func skippedCaughtUp() async throws {
        let project = try await Project()
        let partly = try await Self.partlyCarried(project)
        let (workspace, locked) = (partly.workspace, partly.locked)
        defer { locked.open() }
        #expect(await project.check(workspace) == .unchanged([]))
        locked.open()
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.direction == .toBase)
        #expect(carried.carried == [AgentFileChange(path: Self.reviewer, kind: .modified)])
        #expect(project.read(Self.reviewer) == "workspace's reviewer\n")
        #expect(await project.sync.record(of: workspace.path)?.skipped == [:])
        #expect(await project.check(workspace) == .unchanged([]))
    }

    @Test("A copy's folder set aside at the merge takes the files in it once readable, a new one too")
    func skippedFolderCaughtUp() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let added = ".claude/agents/added.md"
        try project.repo.write(added, "added\n", in: workspace.path)
        let locked = try LockedPath(".claude/agents", in: workspace.path, mode: 0)
        defer { locked.open() }
        try await project.commitWork(in: workspace)
        _ = await project.check(workspace)
        try await project.mergeIntoMain(workspace)
        _ = await project.check(workspace)
        let skipped = try #require(await project.sync.record(of: workspace.path)?.skipped["toBase"])
        #expect(skipped.contains(".claude/agents"))
        #expect(project.read(added) == nil)
        locked.open()
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.carried == [AgentFileChange(path: added, kind: .added)])
        #expect(project.read(added) == "added\n")
        #expect(project.read(Self.reviewer) == "reviewer\n")
        #expect(await project.sync.record(of: workspace.path)?.skipped == [:])
    }

    @Test("After a partial carry an edit made in the copy stays out of main, when main moves and when the rest goes")
    func laterEditStaysAfterPartialCarry() async throws {
        let project = try await Project()
        let partly = try await Self.partlyCarried(project)
        let (workspace, locked) = (partly.workspace, partly.locked)
        defer { locked.open() }
        try project.repo.write(Self.skill, Self.edited("one", to: "after the merge"), in: workspace.path)
        try project.repo.write("CLAUDE.md", "After the merge\n", in: workspace.path)
        try project.repo.write("main.txt", "main\n")
        try await project.repo.commitAll("main moves on")
        _ = await project.check(workspace)
        #expect(project.read(Self.skill) == Self.edited("one", to: "merged"))
        #expect(project.read("CLAUDE.md") == "Project rules\n")

        locked.open()
        let carried = try #require(Self.carry(of: await project.check(workspace)))
        #expect(carried.carried == [AgentFileChange(path: Self.reviewer, kind: .modified)])
        #expect(project.read(Self.reviewer) == "workspace's reviewer\n")
        #expect(project.read(Self.skill) == Self.edited("one", to: "merged"))
        #expect(project.read("CLAUDE.md") == "Project rules\n")
    }

    @Test("Summary leaves out what a side cannot read and names it with its side and folder")
    func summaryNamesUnreadable() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        try project.repo.write(Self.skill, Self.edited("one", to: "x"), in: workspace.path)
        let locked = try LockedPath(Self.reviewer, in: workspace.path, mode: 0)
        defer { locked.open() }
        let summary = try #require(Self.summary(of: await project.sync.summary(of: workspace.path)))
        #expect(summary.copyChanges == [AgentFileChange(path: Self.skill, kind: .modified)])
        #expect(summary.baseChanges.isEmpty)
        let unreadable = try #require(summary.unreadable.first)
        #expect(summary.unreadable.count == 1)
        #expect(unreadable.path == Self.reviewer)
        #expect(unreadable.side == .workspace)
        #expect(unreadable.folder == workspace.path)
        #expect(!unreadable.reason.isEmpty)
    }

    @Test("Summary tells a copy without a record from one whose record cannot be read")
    func summaryNotSyncedOrFailed() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: workspace.path))
        let file = gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        try Data("not a record".utf8).write(to: file)
        let reading = await project.sync.summary(of: workspace.path)
        #expect(reading == .failed(reason: "its synced files record could not be read"))
        try FileManager.default.removeItem(at: file)
        #expect(await project.sync.summary(of: workspace.path) == .notSynced)
    }

    @Test("A check tells a copy without a record from one whose record cannot be read")
    func checkNotSyncedOrUnread() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: workspace.path))
        let file = gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        try Data("not a record".utf8).write(to: file)
        #expect(await project.check(workspace) == .unreadRecord)
        try FileManager.default.removeItem(at: file)
        #expect(await project.check(workspace) == .notSynced)
    }

    @Test("A carry asked for on a copy whose record cannot be read says so, not that the copy has none")
    func carryWithUnreadRecord() async throws {
        let project = try await Project()
        let workspace = try await project.workspace()
        let (copy, base) = (workspace.path, project.base)
        let gitdir = try #require(AgentFilesSync.linkedGitdir(of: copy))
        let file = gitdir.appending(path: "\(AgentFilesRecord.folderName)/\(AgentFilesRecord.fileName)")
        try Data("not a record".utf8).write(to: file)
        let unread = AgentFilesError.failed("its synced files record could not be read")
        let conflict = AgentFileConflict(path: Self.skill, direction: .toBase, reason: .bothChanged)
        await #expect(throws: unread) { try await project.sync.carry(.toBase, copy: copy, base: base) }
        await #expect(throws: unread) { try await project.sync.resolve(conflict, copy: copy, base: base) }
        await #expect(throws: unread) { try await project.sync.joinIntoCopy([Self.skill], copy: copy, base: base) }
        try FileManager.default.removeItem(at: file)
        await #expect(throws: AgentFilesError.notSynced) {
            try await project.sync.carry(.toBase, copy: copy, base: base)
        }
    }
}

/// A process runner that counts what it starts.
final class CountingRunner: ProcessRunner {
    private let inner: any ProcessRunner
    private let started = Mutex(0)

    init(_ inner: any ProcessRunner) {
        self.inner = inner
    }

    var processes: Int { started.withLock { $0 } }

    func run(_ request: ProcessRequest) async throws -> ProcessResult {
        started.withLock { $0 += 1 }
        return try await inner.run(request)
    }

    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        started.withLock { $0 += 1 }
        return inner.stream(request)
    }
}
