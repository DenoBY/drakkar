#if canImport(DrakkarHostDarwin)
    import DrakkarHostDarwin
    import DrakkarModel
    import DrakkarTestSupport
    import Foundation
    import Testing

    @testable import DrakkarHost

    @Suite("Agent copies filled by the host", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
    struct AgentCopyFillerTests {
        /// The host's filler with `preferences` kept for the projects: `shell` runs its link script.
        private static func filler(
            shell: any ProcessRunner = TempRepository.runner,
            preferences: [ProjectPreferences] = []
        ) -> AgentCopyFiller {
            AgentCopyFiller(
                git: TempRepository.client,
                platform: DarwinPlatform(processes: shell),
                agents: AgentRegistry([ClaudeAgent.profile]),
                preferences: PreferencesStore(
                    backing: KeptPreferences(preferences),
                    replicas: ProjectFileStore(folder: nil, log: DrakkarLog.silent)
                )
            )
        }

        private let filler = Self.filler()

        /// Fills `copy` with `lists` from the workspace its marker names.
        private func fill(
            _ copy: URL,
            _ lists: AgentCopyFiller.Lists,
            reused: Bool = false,
            by filler: AgentCopyFiller? = nil
        ) async throws -> WorkspaceFileCopier.Result {
            let filler = filler ?? self.filler
            return try await filler.fill(copy, from: filler.origin(of: copy).parent, lists: lists, reused: reused)
        }

        /// Adds a linked worktree on a new branch next to the repository.
        private func worktree(_ name: String, of repo: TempRepository, from folder: URL? = nil) async throws -> URL {
            let path = repo.sibling(name)
            try await repo.git(
                "worktree",
                "add",
                "--quiet",
                "-b",
                "drakkar/\(name)",
                path.path(percentEncoded: false),
                "HEAD",
                in: folder
            )
            return path
        }

        /// Writes the marker the `worktree-create` hook leaves in a copy made from `parent`.
        private func markCopy(
            _ copy: URL,
            parent: URL,
            of repo: TempRepository,
            createdBy: WorkspaceCreator = .subagent
        ) async throws {
            let marker = DrakkarWorktreeMarker(
                id: UUID(),
                projectRoot: repo.url.path(percentEncoded: false),
                name: copy.lastPathComponent,
                branch: "drakkar/\(copy.lastPathComponent)",
                base: "HEAD",
                parent: parent.path(percentEncoded: false),
                createdBy: createdBy,
                agentName: copy.lastPathComponent
            )
            let file = try await TempRepository.client.gitPath(DrakkarWorktreeMarker.fileName, in: copy)
            try marker.encoded().write(to: file, options: .atomic)
        }

        @Test("An agent's copy gets the copy list from the workspace it was made from")
        func copyList() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            let workspace = try await worktree("ws-1", of: repo)
            try repo.write("Vendor/a.txt", "the workspace's", in: workspace)
            try repo.write(".env", "KEY=ws\n", in: workspace)
            let copy = try await worktree("agent-1", of: repo, from: workspace)
            try await markCopy(copy, parent: workspace, of: repo)

            let result = try await fill(copy, AgentCopyFiller.Lists(patterns: ["vendor/", ".env"]))
            #expect(result.failures.isEmpty)
            #expect(result.copied.files == 2)
            #expect(repo.read("Vendor/a.txt", in: copy) == "the workspace's")
            #expect(repo.read(".env", in: copy) == "KEY=ws\n")
            #expect(!repo.exists("node_modules", in: copy))
        }

        @Test("An agent's copy leaves out what its workspace's git sees of a copied line waiting for Allow")
        func markedLineIntoAgentCopy() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            let workspace = try await worktree("ws-1", of: repo)
            try repo.write(".env", "KEY=ws\n", in: workspace)
            try repo.write(".env.testing", "TEST=ws\n", in: workspace)
            let copy = try await worktree("agent-1", of: repo, from: workspace)
            try await markCopy(copy, parent: workspace, of: repo)

            let result = try await fill(copy, AgentCopyFiller.Lists(patterns: [".env*"], marked: [".env*"]))
            #expect(result.failures.isEmpty)
            #expect(repo.read(".env", in: copy) == "KEY=ws\n")
            #expect(!repo.exists(".env.testing", in: copy))

            // The workspace's own .gitignore decides, not the main checkout's.
            try repo.write(".gitignore", "vendor/\nnode_modules/\n.env\n.env.testing\n", in: workspace)
            let second = try await worktree("agent-2", of: repo, from: workspace)
            try await markCopy(second, parent: workspace, of: repo)
            _ = try await fill(second, AgentCopyFiller.Lists(patterns: [".env*"], marked: [".env*"]))
            #expect(repo.read(".env.testing", in: second) == "TEST=ws\n")
        }

        @Test(
            "An agent's copy gets its workspace's .drakkar/workspace/ that git does not track, even with an empty list"
        )
        func drakkarFolderIntoAgentCopy() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            let workspace = try await worktree("ws-1", of: repo)
            try repo.write(".drakkar/workspace/serve.sh", "serve ws\n", in: workspace)
            try repo.write(".drakkar/workspace/lib/x.sh", "lib\n", in: workspace)
            try repo.write(".drakkar/workspace/serve.sh", "serve main\n")
            let copy = try await worktree("agent-1", of: repo, from: workspace)
            try await markCopy(copy, parent: workspace, of: repo)

            // A `.drakkar/workspace/` pattern in the list changes nothing: the folder comes once, from the workspace.
            let result = try await fill(copy, AgentCopyFiller.Lists(patterns: [".drakkar/workspace/"]))
            #expect(result.failures.isEmpty)
            #expect(repo.read(".drakkar/workspace/serve.sh", in: copy) == "serve ws\n")
            #expect(repo.read(".drakkar/workspace/lib/x.sh", in: copy) == "lib\n")

            let second = try await worktree("agent-2", of: repo, from: workspace)
            try await markCopy(second, parent: workspace, of: repo)
            _ = try await fill(second, AgentCopyFiller.Lists(patterns: []))
            #expect(repo.read(".drakkar/workspace/serve.sh", in: second) == "serve ws\n")
        }

        @Test(
            "An agent's copy gets .drakkar/workspace/ and nothing else of .drakkar/, also when the branch has the rest"
        )
        func otherFilesStayOutOfAgentCopy() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            try repo.write(".drakkar/automations/tracked.md", "tracked\n")
            try await repo.commitAll("automations")
            let workspace = try await worktree("ws-1", of: repo)
            try repo.write(".drakkar/workspace/serve.sh", "serve\n", in: workspace)
            try repo.write(".drakkar/automations/PROMPT.md", "prompt\n", in: workspace)
            let copy = try await worktree("agent-1", of: repo, from: workspace)
            try await markCopy(copy, parent: workspace, of: repo)

            let result = try await fill(copy, AgentCopyFiller.Lists(patterns: []))
            #expect(result.failures.isEmpty)
            #expect(repo.read(".drakkar/workspace/serve.sh", in: copy) == "serve\n")
            #expect(repo.read(".drakkar/automations/tracked.md", in: copy) == "tracked\n")
            #expect(!repo.exists(".drakkar/automations/PROMPT.md", in: copy))
        }

        @Test("A .drakkar/workspace/ the branch tracks stays the branch's in an agent's copy")
        func trackedDrakkarFolderStays() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            try repo.write(".drakkar/workspace/setup.sh", "committed\n")
            try await repo.commitAll("scripts")
            let workspace = try await worktree("ws-1", of: repo)
            try repo.write(".drakkar/workspace/setup.sh", "edited in ws\n", in: workspace)
            try repo.write(".drakkar/workspace/new.sh", "new\n", in: workspace)
            let copy = try await worktree("agent-1", of: repo, from: workspace)
            try await markCopy(copy, parent: workspace, of: repo)

            _ = try await fill(copy, AgentCopyFiller.Lists(patterns: []))
            #expect(repo.read(".drakkar/workspace/setup.sh", in: copy) == "committed\n")
            #expect(!repo.exists(".drakkar/workspace/new.sh", in: copy))
        }

        @Test("A folder that is not the hook's copy in this project gets nothing")
        func refusesOtherFolders() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            let patterns = ["vendor/", ".env"]
            func refused(_ copy: URL) async -> Bool {
                do {
                    _ = try await fill(copy, AgentCopyFiller.Lists(patterns: patterns))
                    return false
                } catch let error as WorktreeError {
                    return error == .notAWorkspace(copy)
                } catch {
                    return false
                }
            }

            #expect(await refused(repo.url))
            let unmarked = try await worktree("agent-1", of: repo)
            #expect(await refused(unmarked))
            let workspace = try await worktree("ws-1", of: repo)
            try await markCopy(workspace, parent: repo.url, of: repo, createdBy: .user)
            #expect(await refused(workspace))

            // A marker naming another project.
            let copy = try await worktree("agent-2", of: repo)
            let other = try await TempRepository()
            try other.write("README.md", "other\n")
            try await other.commitAll("init")
            try await markCopy(copy, parent: repo.url, of: other)
            #expect(await refused(copy))

            let forged = repo.sibling("forged")
            try FileManager.default.createDirectory(at: forged, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: copy.appending(path: ".git"), to: forged.appending(path: ".git"))
            #expect(await refused(forged))

            let plain = repo.sibling("plain")
            try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
            #expect(await refused(plain))
            for folder in [unmarked, workspace, copy, forged, plain] {
                #expect(!repo.exists(".env", in: folder))
            }
        }

        @Test("When the synced files cannot be linked, the copy gets nothing and says so: the hook links them")
        func linksFailed() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            try repo.write(".gitignore", "vendor/\nnode_modules/\n.env\nCLAUDE.md\n.claude\n")
            try await repo.commitAll("ignore")
            try repo.write("CLAUDE.md", "rules\n")
            try repo.write(".claude/settings.local.json", "{}\n")
            let copy = try await worktree("agent-1", of: repo)
            try await markCopy(copy, parent: repo.url, of: repo)
            let filler = Self.filler(shell: NoShellRunner(TempRepository.runner))

            for reused in [false, true] {
                await #expect(throws: WorktreeError.syncedFilesNotLinked(copy)) {
                    try await fill(
                        copy,
                        AgentCopyFiller.Lists(
                            patterns: [".env", ".claude/settings.local.json"],
                            synced: ClaudeAgent.files.roots
                        ),
                        reused: reused,
                        by: filler
                    )
                }
            }
            // Room left for the hook's links: nothing at the roots, nothing copied.
            for path in ["CLAUDE.md", ".claude", ".env"] {
                #expect(!repo.exists(path, in: copy), "\(path)")
            }
        }

        @Test("A copy's lists are its project's: preferences under another path of it, a line waiting for Allow")
        func listsOfTheProject() async throws {
            let repo = try await TempRepository.withIgnoredFiles()
            let workspace = try await worktree("ws-1", of: repo)
            try repo.write("Vendor/a.txt", "the workspace's", in: workspace)
            try repo.write(".env", "KEY=ws\n", in: workspace)
            try repo.write("notes.md", "seen by git\n", in: workspace)
            let copy = try await worktree("agent-1", of: repo, from: workspace)
            try await markCopy(copy, parent: workspace, of: repo)
            let link = repo.sibling("project link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: repo.url)
            let kept = ProjectPreferences(
                root: link,
                copyPaths: ["vendor/", ".env", "notes.md"],
                syncPaths: [],
                pendingLines: ["notes.md"]
            )
            let filler = Self.filler(preferences: [kept])

            let result = try await filler.fill(copy, reused: false)
            #expect(result.failures.isEmpty)
            #expect(repo.read("Vendor/a.txt", in: copy) == "the workspace's")
            #expect(repo.read(".env", in: copy) == "KEY=ws\n")
            #expect(!repo.exists("notes.md", in: copy))

            let again = try await worktree("agent-2", of: repo, from: workspace)
            try await markCopy(again, parent: workspace, of: repo)
            #expect(try await filler.fill(again, reused: true) == WorkspaceFileCopier.Result())
            #expect(!repo.exists(".env", in: again))
        }
    }

    /// Preferences kept in memory, as a host's file would give them.
    private actor KeptPreferences: PreferencesBacking {
        private var entries: [ProjectPreferences]

        init(_ entries: [ProjectPreferences]) {
            self.entries = entries
        }

        func loadPreferences() -> [ProjectPreferences] { entries }

        func savePreferences(_ entries: [ProjectPreferences]) {
            self.entries = entries
        }
    }
#endif
