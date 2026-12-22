import DrakkarHost
import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Files of a folder of several repositories on the real loader: git of each project and the disk of the root.
@MainActor
@Suite("Files of a folder of several repositories", .hangGuard)
struct MultiRepoFilesTests {
    /// A folder without git holding `api` and `web`, a file of its own and a change in `web`.
    private func openRoot() async throws -> (disk: DiskWorkspaces, files: FilesStore) {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "needle at the root\n", in: root)
        try disk.write("shared.txt", "needle in web\n", in: disk.repo("ivroshe/web"))
        try disk.write("new.txt", "new\n", in: disk.repo("ivroshe/api"))
        let project = await disk.open(root)
        let services = FilesServices(
            files: DiskFiles(runner: disk.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let files = FilesStore(project: project, services: services)
        await files.refresh(project.main.path)
        return (disk, files)
    }

    @Test("Each project is listed behind its folder with its git marks; the root's own file has none")
    func listingAndMarks() async throws {
        let (disk, files) = try await openRoot()
        let listing = try #require(files.listings[files.copyPath])
        #expect(listing.files == ["README.md", "api/new.txt", "api/shared.txt", "web/shared.txt"])
        #expect(listing.marks["web/shared.txt"] == .modified)
        #expect(listing.marks["api/new.txt"] == .untracked)
        #expect(listing.marks["README.md"] == nil)
        #expect(listing.projectHeads.keys.sorted() == ["api/", "web/"])
        #expect(listing.head == nil)
        #expect(files.isRepository)
        #expect(files.isInRepository("web/shared.txt", in: files.copyPath))
        #expect(!files.isInRepository("README.md", in: files.copyPath))
        withExtendedLifetime(disk) {}
    }

    @Test("A file of a project is compared with its project's commit")
    func changeBaseOfProject() async throws {
        let (disk, files) = try await openRoot()
        let document = files.open("web/shared.txt", in: files.copyPath)
        #expect(
            await eventually {
                document.gitChanges.summary?.additions == 1 && document.gitChanges.summary?.deletions == 1
            }
        )
        let readme = files.open("README.md", in: files.copyPath)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(readme.gitChanges.summary == nil)
        withExtendedLifetime(disk) {}
    }

    @Test("Find in files searches each project with its index and the root's files without one")
    func searchAcrossProjects() async throws {
        let (disk, files) = try await openRoot()
        let lines = try await files.search.searchProjects(
            TextSearchRequest(pattern: "needle"),
            in: files.copyPath,
            limit: 100
        )
        #expect(lines.map(\.path) == ["README.md", "web/shared.txt"])
        let inWeb = try await files.search.searchProjects(
            TextSearchRequest(pattern: "needle", folder: "web"),
            in: files.copyPath,
            limit: 100
        )
        #expect(inWeb.map(\.path) == ["web/shared.txt"])
        withExtendedLifetime(disk) {}
    }

    @Test("A folder excluded within its project is searched as the scope without the box, else skipped")
    func excludedFolderOfProject() async throws {
        let (disk, files) = try await openRoot()
        try disk.write("build/out.txt", "needle in the build\n", in: disk.repo("ivroshe/web"))
        let search = files.search
        search.timeLimit = .seconds(600)
        search.query = TextQuery("needle")
        await search.run()
        #expect(search.hits.map(\.path) == ["README.md", "web/shared.txt"])
        search.scope = .folder("web/build")
        #expect(search.searchesExcluded)
        await search.run()
        #expect(search.hits.map(\.path) == ["web/build/out.txt"])
        search.scope = .folder("web")
        #expect(!search.searchesExcluded)
        withExtendedLifetime(disk) {}
    }

    @Test("A project's root-only excluded folders (`web/vendor`) hide, stay closed and out of Open file until asked")
    func excludedFoldersOfProjectInTree() async throws {
        let (disk, files) = try await openRoot()
        let web = disk.repo("ivroshe/web")
        try disk.write(".gitignore", "/vendor/\n", in: web)
        try disk.write("vendor/lib/a.php", "<?php\n", in: web)
        try disk.write("build/out.js", "out\n", in: web)
        try disk.write("resources/views/vendor/mail.php", "mail\n", in: web)
        // Committed: git lists `build/out.js` file by file, though its folder is excluded.
        _ = try await disk.commitAll("Build and views", in: web)
        let copy = files.copyPath
        await files.refresh(copy)
        // The walk of ignored files leaves `web/vendor` out without Include excluded.
        #expect(await eventually { files.ignoredFiles[copy] == [] })
        func candidates() -> Set<String> {
            let listing = files.listings[copy]
            let current = QuickOpenCandidate.Copy(
                root: copy,
                name: "ivroshe",
                files: listing?.files ?? [],
                marks: listing?.marks ?? [:],
                ignoredFiles: files.ignoredFiles[copy] ?? [],
                includesExcluded: files.quickOpenIncludesExcluded,
                roots: files.nestedRoots(of: copy)
            )
            return Set(QuickOpen.candidates(active: current, others: []).map(\.path))
        }
        #expect(!candidates().contains { $0.hasPrefix("web/vendor/") || $0.hasPrefix("web/build/") })
        #expect(candidates().contains("web/resources/views/vendor/mail.php"))

        files.expandAll()
        #expect(await eventually { files.rows.contains { $0.id == "web/resources/views/vendor/" } })
        let opened = files.expanded[copy] ?? []
        #expect(!opened.contains("web/vendor") && !opened.contains("web/build"))
        #expect(!files.rows.contains { $0.id == "web/vendor/" || $0.id == "web/build/" })

        files.toggleExcludedShown()
        #expect(await eventually { files.rows.first { $0.id == "web/vendor/" }?.showsIgnored == true })
        #expect(files.rows.first { $0.id == "web/build/" }?.word == "excluded")

        files.setQuickOpenIncludesExcluded(true, in: copy)
        #expect(await eventually { files.ignoredFiles[copy] == ["web/vendor/lib/a.php"] })
        #expect(candidates().isSuperset(of: ["web/vendor/lib/a.php", "web/build/out.js"]))
        withExtendedLifetime(disk) {}
    }

    @Test("A root that is a repository itself is one of the projects: its files without a prefix, the other's behind")
    func repositoryRoot() async throws {
        let disk = try await DiskWorkspaces(repositories: ["shop", "shop/vendor"])
        let root = disk.repo("shop")
        try disk.write(".gitignore", "vendor/\n", in: root)
        try await disk.commitAll("Ignore vendor", in: root)
        try disk.write("shared.txt", "changed\n", in: disk.repo("shop/vendor"))
        let project = await disk.open(root)
        let services = FilesServices(
            files: DiskFiles(runner: disk.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let files = FilesStore(project: project, services: services)
        await files.refresh(project.main.path)
        let listing = try #require(files.listings[files.copyPath])
        #expect(listing.files == [".gitignore", "shared.txt", "vendor/shared.txt"])
        #expect(!listing.ignored.contains("vendor/"))
        #expect(listing.marks == ["vendor/shared.txt": .modified])
        #expect(listing.head != nil)
        #expect(listing.projectHeads.keys.sorted() == ["vendor/"])
        withExtendedLifetime(disk) {}
    }

    @Test("A workspace of the folder lists, colours and searches each of its projects behind its folder")
    func groupWorkspace() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"])
        try disk.write("README.md", "needle at the root\n", in: disk.repo("ivroshe"))
        let project = await disk.open(disk.repo("ivroshe"))
        await project.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        let folder = try #require(disk.app.workspaceGroups.all.first?.folder)
        try disk.write("shared.txt", "needle in web\n", in: folder.appending(path: "web"))
        let services = FilesServices(
            files: DiskFiles(runner: disk.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let files = FilesStore(project: project, services: services)
        await files.refresh(folder)
        let listing = try #require(files.listings[folder])
        #expect(listing.files == ["README.md", "api/shared.txt", "web/shared.txt"])
        #expect(listing.marks == ["web/shared.txt": .modified])
        #expect(listing.projectHeads.keys.sorted() == ["api/", "web/"])
        #expect(files.isInRepository("web/shared.txt", in: folder))
        let lines = try await files.search.searchProjects(TextSearchRequest(pattern: "needle"), in: folder, limit: 100)
        // The root's files are links to the root's own, read there.
        #expect(lines.map(\.path) == ["web/shared.txt", "README.md"])
        let document = files.open("web/shared.txt", in: folder)
        #expect(
            await eventually {
                document.gitChanges.summary?.additions == 1 && document.gitChanges.summary?.deletions == 1
            }
        )
        withExtendedLifetime(disk) {}
    }

    @Test("Find in files of a workspace reads the root's files and folders its folder links to, once, and no project")
    func searchThroughRootLinks() async throws {
        let disk = try await DiskWorkspaces(repositories: ["ivroshe/api", "ivroshe/web", "ivroshe/docs"])
        let root = disk.repo("ivroshe")
        try disk.write("README.md", "needle at the root\n", in: root)
        try disk.write("notes/plan.md", "needle in the notes\n", in: root)
        // The workspace gets a copy of it, no link: found there, not again in the root.
        try disk.write("CLAUDE.md", "needle for the agent\n", in: root)
        try disk.write("left.txt", "needle in a project left out\n", in: disk.repo("ivroshe/docs"))
        let project = await disk.open(root)
        await project.creations.newWorkspace(
            NewWorkspaceRequest(
                branchType: "feature",
                branchName: "login",
                agent: .shell,
                projects: ["api", "web"].map { GroupProject(projectRoot: disk.repo("ivroshe/\($0)")) }
            )
        )
        let folder = try #require(disk.app.workspaceGroups.all.first?.folder)
        // A file of the workspace's own, by the name of none of the root's.
        try disk.write("own.md", "needle of the workspace\n", in: folder)
        let services = FilesServices(
            files: DiskFiles(runner: disk.runner),
            languageServers: { _ in NoLanguageServers() }
        )
        let files = FilesStore(project: project, services: services)
        await files.refresh(folder)

        let all = try await files.search.searchProjects(TextSearchRequest(pattern: "needle"), in: folder, limit: 100)
        #expect(all.map(\.path).sorted() == ["CLAUDE.md", "README.md", "notes/plan.md", "own.md"])
        // Drakkar's notes of the synced files are no one's: neither listed nor searched.
        #expect(files.listings[folder]?.files.contains { $0.hasPrefix(PlainRootCopies.notesName) } == false)
        let notes = try await files.search.searchProjects(
            TextSearchRequest(pattern: "needle", folder: "notes"),
            in: folder,
            limit: 100
        )
        #expect(notes.map(\.path) == ["notes/plan.md"])
        let web = try await files.search.searchProjects(
            TextSearchRequest(pattern: "needle", folder: "web"),
            in: folder,
            limit: 100
        )
        #expect(web.isEmpty)
        withExtendedLifetime(disk) {}
    }

    @Test("A request of a folder goes to the project that holds it, made the project's own")
    func requestsOfProjects() {
        let all = TextSearchRequest(pattern: "x")
        #expect(FileSearch.request(all, inside: "web/")?.folder == nil)
        #expect(FileSearch.rootRequest(all, nested: ["api/", "web/"])?.leftOut == ["api", "web"])
        let deep = TextSearchRequest(pattern: "x", folder: "web/src")
        #expect(FileSearch.request(deep, inside: "web/")?.folder == "src")
        #expect(FileSearch.request(deep, inside: "api/") == nil)
        #expect(FileSearch.rootRequest(deep, nested: ["api/", "web/"]) == nil)
        let whole = TextSearchRequest(pattern: "x", folder: "web")
        #expect(FileSearch.request(whole, inside: "web/")?.folder == nil)
        // Hidden worktrees stay out of the project that holds them, behind its folder.
        let hidden = TextSearchRequest(pattern: "x", leftOut: [".worktrees", "web/.claude/worktrees/a"])
        #expect(FileSearch.request(hidden, inside: "web/")?.leftOut == [".claude/worktrees/a"])
        #expect(FileSearch.request(hidden, inside: "api/")?.leftOut == [])
        #expect(
            FileSearch.rootRequest(hidden, nested: ["api/", "web/"])?.leftOut
                == [".worktrees", "web/.claude/worktrees/a", "api", "web"]
        )
    }
}
