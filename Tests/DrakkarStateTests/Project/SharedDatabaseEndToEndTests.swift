import DrakkarHostDarwin
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The shared database warning on real repositories: the form's line, the strip under a claude
/// workspace whose `.env` git really copied, its promotion to Setup ready when a setup appears, and the
/// per-project Don't show again across a relaunch.
@Suite("Shared database warning end to end", .serialized)
@MainActor
struct SharedDatabaseEndToEndTests {
    /// Makes a claude workspace the way the form does and returns it.
    private func newClaudeWorkspace(in project: ProjectStore, disk: DiskWorkspaces) async throws -> WorkspaceModel {
        let before = Set(project.workspaces.map(\.path))
        await project.creations.newWorkspace(NewWorkspaceRequest(agent: .claude))
        if let error = project.creations.error {
            Issue.record("workspace not created: \(error.explanation) \(error.gitMessage ?? "")")
        }
        return try #require(project.workspaces.first { !before.contains($0.path) })
    }

    private func text(_ path: String, in folder: URL) -> String? {
        try? String(contentsOf: folder.appending(path: path), encoding: .utf8)
    }

    // MARK: Warning, copy and strip

    @Test("No setup and a database in .env: the form warns, git copies .env as is and the strip shows")
    func warnsAndCopies() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        let env = "APP_NAME=shop\nDB_CONNECTION=mysql\nDB_DATABASE=\"shop\"\n"
        try disk.write(".env", env, in: repo)
        let project = await disk.open(repo)
        #expect(project.settings.sharedDatabaseWarning)

        let workspace = try await newClaudeWorkspace(in: project, disk: disk)
        #expect(text(".env", in: workspace.path) == env)
        #expect(project.setups.status(at: workspace.path) == .sharedDatabase)

        // A shell workspace copies the same .env but its tab runs no app: no strip.
        await project.creations.newWorkspace(agent: .shell)
        let shell = try #require(project.workspaces.first { $0.path != workspace.path })
        #expect(text(".env", in: shell.path) == env)
        #expect(project.setups.status(at: shell.path) == nil)
    }

    @Test("A setup from the repository or Drakkar, or no database key, means no warning and no strip")
    func noWarning() async throws {
        let disk = try await DiskWorkspaces(repositories: ["plain", "drakkar", "file"])
        try disk.write(".env", "APP_NAME=shop\n# DB_HOST=127.0.0.1\nREDIS_HOST=r\n", in: disk.repo("plain"))
        let plain = await disk.open(disk.repo("plain"))
        #expect(!plain.settings.sharedDatabaseWarning)
        let plainWorkspace = try await newClaudeWorkspace(in: plain, disk: disk)
        #expect(plain.setups.status(at: plainWorkspace.path) == nil)

        try disk.write(".env", "DB_DATABASE=shop\n", in: disk.repo("drakkar"))
        let drakkar = await disk.open(disk.repo("drakkar"))
        #expect(
            drakkar.settings.saveWorkspaceSettings(
                setup: "touch ready",
                teardown: nil,
                copy: AgentDefinitions.known.registry.defaultCopy
            )
        )
        #expect(!drakkar.settings.sharedDatabaseWarning)
        let drakkarWorkspace = try await newClaudeWorkspace(in: drakkar, disk: disk)
        #expect(disk.exists(drakkarWorkspace.path.appending(path: "ready")))
        #expect(drakkar.setups.status(at: drakkarWorkspace.path) == nil)

        // An unapproved repository setup asks first; the question, not a warning strip, stands in.
        try disk.write(".env", "DB_DATABASE=shop\n", in: disk.repo("file"))
        try disk.write(".drakkar/workspace/workspace.json", #"{"setup": "touch ready"}"#, in: disk.repo("file"))
        let file = await disk.open(disk.repo("file"))
        #expect(!file.settings.sharedDatabaseWarning)
        let fileWorkspace = try await newClaudeWorkspace(in: file, disk: disk)
        #expect(file.setups.approval != nil)
        #expect(file.setups.status(at: fileWorkspace.path) == nil)
    }

    // MARK: Setup ready

    @Test("workspace.json appearing on disk turns the strip into Setup ready; Run setup now asks and runs it")
    func setupAppearsOnDisk() async throws {
        let disk = try await DiskWorkspaces(fileWatcher: SystemFileWatcher(folders: FSEventsWatcher.counted))
        let repo = disk.repo()
        try disk.write(".env", "DATABASE_URL=postgres://localhost/shop\n", in: repo)
        let project = await disk.open(repo)
        let workspace = try await newClaudeWorkspace(in: project, disk: disk)
        #expect(project.setups.status(at: workspace.path) == .sharedDatabase)
        let revision = project.settings.revision

        try disk.write(".drakkar/workspace/workspace.json", #"{"setup": "touch set-up"}"#, in: repo)
        #expect(await eventually { project.settings.revision > revision })
        #expect(await eventually { project.setups.status(at: workspace.path) != .sharedDatabase })
        guard case .setupReady(let ready) = project.setups.status(at: workspace.path) else {
            Issue.record("expected Setup ready, got \(String(describing: project.setups.status(at: workspace.path)))")
            return
        }
        #expect(ready.command == "touch set-up")
        // The form's line goes with the strip: a setup now exists.
        #expect(!project.settings.sharedDatabaseWarning)

        await project.setups.runSkippedSetup(in: workspace.path)
        let question = try #require(project.setups.approval)
        #expect(!question.startsAgent)
        #expect(!disk.exists(workspace.path.appending(path: "set-up")))
        await project.setups.approveSetup(hash: question.hash)
        #expect(disk.exists(workspace.path.appending(path: "set-up")))
        #expect(project.setups.status(at: workspace.path) == nil)
    }

    @Test("A setup saved in Drakkar turns the strip into Setup ready; Run setup now runs it without asking")
    func setupSavedInDrakkar() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".env", "DB_HOST=127.0.0.1\n", in: repo)
        let project = await disk.open(repo)
        let workspace = try await newClaudeWorkspace(in: project, disk: disk)
        #expect(project.setups.status(at: workspace.path) == .sharedDatabase)

        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "touch set-up",
                teardown: nil,
                copy: AgentDefinitions.known.registry.defaultCopy
            )
        )
        guard case .setupReady(let ready) = project.setups.status(at: workspace.path) else {
            Issue.record("expected Setup ready, got \(String(describing: project.setups.status(at: workspace.path)))")
            return
        }
        #expect(ready.command == "touch set-up")
        #expect(!project.settings.sharedDatabaseWarning)

        await project.setups.runSkippedSetup(in: workspace.path)
        #expect(project.setups.approval == nil)
        #expect(disk.exists(workspace.path.appending(path: "set-up")))
        #expect(project.setups.status(at: workspace.path) == nil)
    }

    @Test("A removed workspace's strip does not come back as Setup ready")
    func removedWorkspace() async throws {
        let disk = try await DiskWorkspaces()
        let repo = disk.repo()
        try disk.write(".env", "DB_HOST=127.0.0.1\n", in: repo)
        let project = await disk.open(repo)
        let workspace = try await newClaudeWorkspace(in: project, disk: disk)
        let review = disk.center.store(for: project)
        await review.finish.beginDelete(workspace)
        // The copied `.env` is untracked work in the folder: the user confirms losing it.
        var choice = try review.deleteDialog().defaultChoice
        choice.confirmedLosingWork = true
        await review.finish.runDelete(choice: choice)
        await project.refreshGit()
        #expect(!project.workspaces.contains { $0.path == workspace.path })
        #expect(project.setups.status(at: workspace.path) == nil)

        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "touch x",
                teardown: nil,
                copy: AgentDefinitions.known.registry.defaultCopy
            )
        )
        project.setups.promoteSharedDatabaseStrips()
        #expect(project.setups.status(at: workspace.path) == nil)
    }

    // MARK: Don't show again

    @Test("Don't show again hides the line and strips of one project only and survives a relaunch")
    func dontShowAgain() async throws {
        let disk = try await DiskWorkspaces(repositories: ["a", "b"])
        for name in ["a", "b"] { try disk.write(".env", "DB_DATABASE=\(name)\n", in: disk.repo(name)) }
        let first = await disk.open(disk.repo("a"))
        let second = await disk.open(disk.repo("b"))
        let firstWorkspace = try await newClaudeWorkspace(in: first, disk: disk)
        let secondWorkspace = try await newClaudeWorkspace(in: second, disk: disk)
        #expect(first.setups.status(at: firstWorkspace.path) == .sharedDatabase)

        first.setups.dismissSharedDatabaseWarning()
        #expect(!first.settings.sharedDatabaseWarning)
        #expect(first.setups.status(at: firstWorkspace.path) == nil)
        #expect(second.settings.sharedDatabaseWarning)
        #expect(second.setups.status(at: secondWorkspace.path) == .sharedDatabase)
        let another = try await newClaudeWorkspace(in: first, disk: disk)
        #expect(first.setups.status(at: another.path) == nil)

        await disk.relaunch()
        let reopenedFirst = await disk.open(disk.repo("a"))
        let reopenedSecond = await disk.open(disk.repo("b"))
        #expect(!reopenedFirst.settings.sharedDatabaseWarning)
        #expect(reopenedSecond.settings.sharedDatabaseWarning)
    }

    // MARK: .env variants

    /// One project per case: the form's answer must match what git really copies into a workspace.
    private struct EnvCase {
        var name: String
        var files: [String: String]
        var include: String?
        var warns: Bool
    }

    @Test("The warning follows the .env files a workspace really gets and what they set")
    func envVariants() async throws {
        let cases = [
            EnvCase(name: "quoted", files: [".env": "DB_DATABASE='shop'\n"], warns: true),
            EnvCase(name: "export", files: [".env": "export\tDATABASE_URL=postgres://x/shop\n"], warns: true),
            EnvCase(name: "spaced", files: [".env": "DB_HOST = 127.0.0.1\n"], warns: true),
            EnvCase(name: "crlf", files: [".env": "\u{FEFF}APP=1\r\nDB_DATABASE=shop\r\n"], warns: true),
            EnvCase(name: "latin1", files: [".env": "# caf\u{E9}\nDB_DATABASE=shop\n"], warns: true),
            EnvCase(
                name: "local",
                files: [".env": "APP=1\n", ".env.local": "DATABASE_URL=mysql://x/shop\n"],
                warns: true
            ),
            EnvCase(name: "only-local", files: [".env.local": "DB_DATABASE=shop\n"], warns: true),
            EnvCase(name: "comments", files: [".env": "# DB_HOST=x\n  #DATABASE_URL=y\nAPP_DB_HOST=z\n"], warns: false),
            EnvCase(name: "empty", files: [".env": "DB_HOST=\nDB_DATABASE=\"\"\n"], warns: false),
            EnvCase(name: "sqlite", files: [".env": "DB_CONNECTION=sqlite\n# DB_DATABASE=laravel\n"], warns: false),
            EnvCase(name: "example", files: [".env.example": "DB_DATABASE=shop\n"], warns: false),
            EnvCase(
                name: "not-copied",
                files: [".env": "DB_DATABASE=shop\n"],
                include: "node_modules/\n",
                warns: false
            ),
            EnvCase(name: "negated", files: [".env": "DB_DATABASE=shop\n"], include: ".env*\n!.env\n", warns: false),
            EnvCase(name: "any-depth", files: [".env": "DB_DATABASE=shop\n"], include: "**/.env\n", warns: true),
        ]
        let disk = try await DiskWorkspaces(repositories: cases.map(\.name))
        for envCase in cases {
            let repo = disk.repo(envCase.name)
            if let include = envCase.include {
                try disk.write(".worktreeinclude", include, in: repo)
                try await disk.commitAll("include", in: repo)
            }
            // Untracked, as a real `.env` is: only the copy list brings it into a workspace.
            for (name, body) in envCase.files {
                let data = try #require(envCase.name == "latin1" ? body.data(using: .isoLatin1) : Data(body.utf8))
                try data.write(to: repo.appending(path: name))
            }
            let project = await disk.open(repo)
            #expect(project.settings.sharedDatabaseWarning == envCase.warns, "\(envCase.name)")
            let workspace = try await newClaudeWorkspace(in: project, disk: disk)
            let strip = project.setups.status(at: workspace.path)
            #expect((strip == .sharedDatabase) == envCase.warns, "\(envCase.name): \(String(describing: strip))")
            // Every warning stands for a database file that really reached the workspace.
            if envCase.warns {
                let copied = envCase.files.keys.filter { disk.exists(workspace.path.appending(path: $0)) }
                #expect(!copied.isEmpty, "\(envCase.name)")
            }
            if envCase.name == "not-copied" || envCase.name == "negated" {
                #expect(!disk.exists(workspace.path.appending(path: ".env")), "\(envCase.name)")
            }
        }
    }
}
