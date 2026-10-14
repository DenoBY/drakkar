import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Ignored folders in the Files tree")
struct IgnoredFolderTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore() async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        files.put(project.main.path.appending(path: "_ide_helper_models.php"), "<?php\n")
        files.ignored.withLock { $0 = ["vendor/"] }
        files.folders.withLock {
            $0[folder(project, "vendor")] = [
                FolderEntry(name: "autoload.php", isFolder: false),
                FolderEntry(name: "laravel", isFolder: true),
            ]
            $0[folder(project, "vendor/laravel")] = [FolderEntry(name: "framework", isFolder: true)]
        }
        await store.refresh(project.main.path)
        return (store, project)
    }

    private func folder(_ project: ProjectStore, _ path: String) -> String {
        project.main.path.appending(path: path).path(percentEncoded: false)
    }

    private func row(_ store: FilesStore, _ path: String) -> FileTreeRow? {
        store.rows.first { $0.path == path }
    }

    @Test("Opening vendor reads its contents; opening a subfolder reads the next level")
    func opensLevelByLevel() async throws {
        let (store, _) = await makeStore()
        store.toggle(try #require(row(store, "vendor")))
        #expect(await eventually { row(store, "vendor/autoload.php") != nil })
        #expect(row(store, "vendor/laravel")?.mark == .ignored)
        #expect(row(store, "vendor/laravel/framework") == nil)

        store.toggle(try #require(row(store, "vendor/laravel")))
        #expect(await eventually { row(store, "vendor/laravel/framework") != nil })
        #expect(row(store, "vendor/laravel/framework")?.mark == .ignored)
        // Not read yet: it may hold something, so it keeps its chevron.
        #expect(row(store, "vendor/laravel/framework")?.isEmpty == false)
        #expect(store.files(in: "vendor").isEmpty)
    }

    @Test("A slow read shows Loading… until the contents arrive; a quick one never does")
    func loading() async throws {
        let (store, project) = await makeStore()
        files.entriesDelay.withLock { $0 = .milliseconds(400) }
        store.toggle(try #require(row(store, "vendor")))
        #expect(store.loadingFolders[project.main.path]?.contains("vendor") != true)
        #expect(await eventually { store.loadingFolders[project.main.path]?.contains("vendor") == true })
        #expect(await eventually { row(store, "vendor/autoload.php") != nil })
        #expect(store.loadingFolders[project.main.path]?.isEmpty != false)
    }

    @Test("A change on disk reads open ignored folders again; closed ones are forgotten")
    func rereads() async throws {
        let (store, project) = await makeStore()
        store.toggle(try #require(row(store, "vendor")))
        #expect(await eventually { row(store, "vendor/autoload.php") != nil })

        files.folders.withLock { $0[folder(project, "vendor")]?.append(FolderEntry(name: "bin", isFolder: true)) }
        await store.refresh(project.main.path)
        #expect(row(store, "vendor/bin") != nil)

        store.toggle(try #require(row(store, "vendor")))
        await store.refresh(project.main.path)
        #expect(store.listings[project.main.path]?.ignoredContents.isEmpty == true)
    }

    @Test("An empty ignored folder loses its chevron; Expand all leaves vendor closed")
    func emptyAndExpandAll() async throws {
        let (store, project) = await makeStore()
        store.expandAll()
        #expect(row(store, "vendor")?.isExpanded == false)

        files.folders.withLock { $0[folder(project, "vendor")] = [] }
        store.toggle(try #require(row(store, "vendor")))
        #expect(await eventually { row(store, "vendor")?.isEmpty == true })
        #expect(store.rows.map(\.name) == ["vendor", "_ide_helper_models.php"])
    }
}
