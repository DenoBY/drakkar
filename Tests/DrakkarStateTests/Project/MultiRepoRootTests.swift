import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Folder of several repositories")
struct MultiRepoRootTests {
    @Test("A folder without git holding three repositories is one project of three, each read by a hidden member")
    func plainFolderOfThree() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/web", "ivroshe/api", "ivroshe/infra"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        let state = project.repository
        #expect(state.projects.map(\.name) == ["api", "infra", "web"])
        #expect(state.projects.allSatisfy { !$0.isRoot })
        #expect(state.rootHasCommits == nil)
        #expect(state.hasRepositories)
        #expect(!state.isGit)
        #expect(project.members.map(\.project.name) == ["api", "infra", "web"])
        #expect(project.members.allSatisfy { $0.repository == .git(hasCommits: true) && $0.owner === project })
        #expect(project.members.map(\.main.branch) == ["main", "main", "main"])
        #expect(project.branchSummary == "main")
        #expect(disk.app.appWindows.projects.count == 1)
        #expect(disk.app.appWindows.allStores.count == 4)
        #expect(disk.app.appWindows.project(at: disk.repo("ivroshe/api")) == nil)
        #expect(disk.app.appWindows.stores(at: disk.repo("ivroshe/api")).first === project.members.first)
        try await disk.git("switch", "--quiet", "-c", "feature", in: disk.repo("ivroshe/web"))
        await project.members[2].refreshGit()
        #expect(project.branchSummary == "main +1")
        disk.app.appWindows.closeProject(project)
        #expect(project.members.isEmpty)
    }

    @Test("A repository holding one that its .gitignore leaves out is a project of two, the root first")
    func repositoryWithIgnoredRepository() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/vendor"])
        let root = disk.repo("shop")
        try disk.write(".gitignore", "vendor/\n", in: root)
        try await disk.commitAll("Ignore vendor", in: root)
        let project = await disk.open(root)
        let state = project.repository
        #expect(state.projects.map(\.name) == ["shop", "vendor"])
        #expect(state.projects.map(\.isRoot) == [true, false])
        #expect(state.rootHasCommits == true)
        #expect(state.isGit)
        #expect(project.mainName == "main")
        #expect(project.members.map(\.project.name) == ["vendor"])
        #expect(project.members.first?.repository == .git(hasCommits: true))
    }

    @Test("A submodule is not a project: its repository stays a project of one")
    func submoduleIsNoProject() async throws {
        let disk = try await DiskWorkspaces(repositories: ["app", "lib"])
        let root = disk.repo("app")
        try await disk.git(
            "-c",
            "protocol.file.allow=always",
            "submodule",
            "add",
            "--quiet",
            disk.repo("lib").path(percentEncoded: false),
            "lib",
            in: root
        )
        try await disk.commitAll("Add lib", in: root)
        let project = await disk.open(root)
        #expect(project.repository == .git(hasCommits: true))
        #expect(project.members.isEmpty)
    }

    @Test("A plain folder without repositories stays a plain folder")
    func plainFolderStaysPlain() async throws {
        let disk = try await DiskWorkspaces(repositories: [])
        let folder = disk.repo("notes")
        try disk.write("todo.md", "x\n", in: folder)
        let project = await disk.open(folder)
        #expect(project.repository == .plainFolder)
        #expect(!project.repository.hasRepositories)
        #expect(project.members.isEmpty)
        #expect(disk.app.appWindows.allStores.count == 1)
    }

    @Test(
        "A repository that appears on the first level becomes a project, one that goes leaves; events go to their member"
    )
    func projectsFollowTheDisk() async throws {
        let watcher = FeedableWatcher()
        let disk = try await DiskWorkspaces(repositories: [], fileWatcher: watcher)
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        #expect(project.repository == .plainFolder)
        let api = disk.repo("ivroshe/api")
        try await disk.git("init", "--quiet", "--initial-branch=main", api.path(percentEncoded: false), in: root)
        try disk.write("a.txt", "a\n", in: api)
        try await disk.commitAll("initial", in: api)
        let rootPath = project.project.root.path(percentEncoded: false)
        #expect(await eventually { watcher.watched.contains(rootPath) })
        watcher.send(
            [FileEvent(path: api.path(percentEncoded: false), flags: [.created, .isDirectory])],
            under: project.project.root
        )
        #expect(await eventually { project.members.count == 1 })
        #expect(project.repository.projects.map(\.name) == ["api"])
        let member = try #require(project.members.first)
        #expect(await eventually { member.repository == .git(hasCommits: true) })
        try disk.write("a.txt", "changed\n", in: api)
        let file = api.appending(path: "a.txt").path(percentEncoded: false)
        watcher.send([FileEvent(path: file, flags: .modified)], under: project.project.root)
        #expect(await eventually { member.gitState.uncommittedCount == 1 })
        try FileManager.default.removeItem(at: api)
        watcher.send(
            [FileEvent(path: api.path(percentEncoded: false), flags: [.removed, .isDirectory])],
            under: project.project.root
        )
        #expect(await eventually { project.repository == .plainFolder })
        #expect(project.members.isEmpty)
    }

    @Test(
        "Workspace settings of a folder without git offer the folder first, then its projects, each with or without setup"
    )
    func settingsChoicesOfPlainFolder() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/web", "ivroshe/api", "ivroshe/infra"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        let api = try #require(project.members.first { $0.project.name == "api" })
        api.settings.saveWorkspaceSettings(setup: "npm ci", teardown: nil, copy: [], shown: api.settings.snapshot())
        #expect(project.isPlainRoot)
        let choices = project.workspaceSettingsChoices
        #expect(choices.map(\.name) == ["ivroshe", "api", "infra", "web"])
        #expect(
            choices.map(\.kind) == [
                .folder, .project(hasSetup: true), .project(hasSetup: false), .project(hasSetup: false),
            ]
        )
        #expect(choices[0].store === project)
        #expect(choices[1].store === api)
        #expect(!api.isPlainRoot)
        #expect(api.workspaceSettingsChoices.isEmpty)
    }

    @Test("Workspace settings of a repository holding one offer the root as a project, first, and no folder")
    func settingsChoicesOfRepository() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/vendor"])
        let root = disk.repo("shop")
        try disk.write(".gitignore", "vendor/\n", in: root)
        try await disk.commitAll("Ignore vendor", in: root)
        let project = await disk.open(root)
        #expect(!project.isPlainRoot)
        let choices = project.workspaceSettingsChoices
        #expect(choices.map(\.name) == ["shop", "vendor"])
        #expect(choices.map(\.kind) == [.project(hasSetup: false), .project(hasSetup: false)])
        #expect(choices[0].store === project)
    }

    @Test("A project of one repository offers no list in Workspace settings")
    func noChoicesForOneRepository() async throws {
        let disk = try await DiskWorkspaces(repositories: ["app"])
        let project = await disk.open(disk.repo("app"))
        #expect(project.workspaceSettingsChoices.isEmpty)
        #expect(!project.isPlainRoot)
    }

    @Test("In a folder without git any line naming one path may be synced and no line is visible to git")
    func plainFolderLinesMaySync() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api"])
        let root = disk.repo("ivroshe")
        try disk.write("notes/todo.md", "x\n", in: root)
        let project = await disk.open(root)
        let facts = await project.settings.copyListFacts(for: ["notes", ".idea/", "*.log"])
        #expect(facts.syncable == ["notes", ".idea/"])
        #expect(facts.visibleToGit.isEmpty)
        #expect(facts.presets.allSatisfy { $0.isIgnored })
        let member = try #require(project.members.first)
        #expect(await member.settings.copyListFacts(for: ["notes"]).syncable.isEmpty)
    }

    @Test("Opening Workspace settings from a notice finds a repository of an open folder of several")
    func memberFoundByPath() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "x\n", in: root)
        let project = await disk.open(root)
        let api = try #require(project.members.first)
        #expect(disk.app.appWindows.project(at: disk.repo("ivroshe/api")) == nil)
        #expect(disk.app.appWindows.projectOrMember(at: disk.repo("ivroshe/api")) === api)
        #expect(disk.app.appWindows.projectOrMember(at: root) === project)
    }
}
