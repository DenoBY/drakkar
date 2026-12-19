import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Repository made or removed outside Drakkar")
struct RepositoryOnDiskTests {
    @Test("A plain folder where git init runs outside becomes a repository: its branch, Git log and workspaces come on")
    func gitInitOutside() async throws {
        let watcher = FeedableWatcher()
        let disk = try await DiskWorkspaces(repositories: [], fileWatcher: watcher)
        let folder = disk.repo("xyz-lending-app")
        try disk.write("README.md", "x\n", in: folder)
        let project = await disk.open(folder)
        #expect(project.repository == .plainFolder)
        #expect(project.mainName == "xyz-lending-app")
        let root = project.project.root
        #expect(await eventually { watcher.watched.contains(root.path(percentEncoded: false)) })
        try await disk.git("init", "--quiet", "--initial-branch=main", in: folder)
        let gitFolder = folder.appending(path: ".git").path(percentEncoded: false)
        watcher.send([FileEvent(path: gitFolder, flags: [.created, .isDirectory])], under: root)
        #expect(await eventually { project.repository == .git(hasCommits: false) })
        #expect(await eventually { project.main.branch == "main" })
        #expect(project.mainName == "main")
        #expect(project.repository.hasRepositories)
        project.viewState.toggleGitLog()
        #expect(project.viewState.isGitLogOpen)
        try await disk.commitAll("initial", in: folder)
        let readme = folder.appending(path: "README.md").path(percentEncoded: false)
        watcher.send([FileEvent(path: readme, flags: .modified)], under: root)
        #expect(await eventually { project.repository == .git(hasCommits: true) })
    }

    @Test("A .git file that names a repository elsewhere makes the folder a repository too")
    func gitdirFile() async throws {
        let watcher = FeedableWatcher()
        let disk = try await DiskWorkspaces(repositories: [], fileWatcher: watcher)
        let folder = disk.repo("notes")
        try disk.write("todo.md", "x\n", in: folder)
        let project = await disk.open(folder)
        #expect(project.repository == .plainFolder)
        let root = project.project.root
        #expect(await eventually { watcher.watched.contains(root.path(percentEncoded: false)) })
        // Without the `/` at the end, which git refuses here.
        let gitDir = disk.base.appending(path: "notes.git").path(percentEncoded: false)
        try await disk.git("init", "--quiet", "--initial-branch=main", "--separate-git-dir", gitDir, in: folder)
        let gitFile = folder.appending(path: ".git").path(percentEncoded: false)
        watcher.send([FileEvent(path: gitFile, flags: .created)], under: root)
        #expect(await eventually { project.repository == .git(hasCommits: false) })
    }

    @Test("A repository whose .git is removed outside becomes a plain folder")
    func gitRemovedOutside() async throws {
        let watcher = FeedableWatcher()
        let disk = try await DiskWorkspaces(fileWatcher: watcher)
        let folder = disk.repo()
        let project = await disk.open(folder)
        #expect(project.repository == .git(hasCommits: true))
        let root = project.project.root
        #expect(await eventually { watcher.watched.contains(root.path(percentEncoded: false)) })
        let gitFolder = folder.appending(path: ".git")
        try FileManager.default.removeItem(at: gitFolder)
        let removed = FileEvent(path: gitFolder.path(percentEncoded: false), flags: [.removed, .isDirectory])
        watcher.send([removed], under: root)
        #expect(await eventually { project.repository == .plainFolder })
        #expect(project.mainName == "repo")
    }
}
