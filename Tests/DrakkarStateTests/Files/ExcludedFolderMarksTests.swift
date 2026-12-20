import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Excluded folder marks")
struct ExcludedFolderMarksTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore(_ paths: [String]) async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        for path in paths { files.put(project.main.path.appending(path: path), "x\n") }
        await store.refresh(project.main.path)
        return (store, project)
    }

    @Test("Mark as excluded keeps the folder in the project's preferences; the tree draws it excluded")
    func mark() async {
        let (store, project) = await makeStore(["docker/mysql/data.ibd", "app/a.php"])
        store.toggleExcludedShown()
        project.markExcluded("docker/", showsExcluded: true)
        #expect(harness.store.preferences.excludedFolderMarks(of: project.project.root).excluded == ["/docker"])
        #expect(project.excludedFolders.isExcluded("docker/mysql/data.ibd"))
        let docker = store.rows.first { $0.id == "docker/" }
        #expect(docker?.excludesItself == true)
        #expect(docker?.showsIgnored == false)
        #expect(store.rows.first { $0.id == "app/" }?.isExcluded == false)
        // Marking it again changes nothing.
        project.markExcluded("docker/", showsExcluded: true)
        #expect(harness.store.preferences.excludedFolderMarks(of: project.project.root).excluded == ["/docker"])
    }

    @Test("Cancel exclusion takes the project's mark off, and cancels a built-in for this project only")
    func cancel() async {
        let (store, project) = await makeStore(["vendor/autoload.php", "storage/app/x.txt"])
        let root = project.project.root
        project.markExcluded("storage/app/", showsExcluded: true)
        project.cancelExclusion("storage/app/", roots: [])
        #expect(harness.store.preferences.excludedFolderMarks(of: root).isEmpty)
        #expect(project.excludedFolders.isExcluded("vendor/"))
        project.cancelExclusion("vendor/", roots: [])
        #expect(harness.store.preferences.excludedFolderMarks(of: root).included == ["/vendor"])
        #expect(!project.excludedFolders.isExcluded("vendor/autoload.php"))
        #expect(store.rows.first { $0.id == "vendor/" }?.isExcluded == false)
        // Every other project still leaves vendor out.
        #expect(harness.store.preferences.excludedFolders(of: URL(filePath: "/elsewhere")).isExcluded("vendor/"))
        // Marking it again lifts the cancel rather than adding a line.
        project.markExcluded("vendor/", showsExcluded: true)
        #expect(harness.store.preferences.excludedFolderMarks(of: root).isEmpty)
    }

    @Test("Settings › Files lists the projects' marks; removing one posts Undo, which puts it back")
    func removeInSettings() async {
        let (_, project) = await makeStore(["docker/a", "vendor/b"])
        let root = project.project.root
        project.markExcluded("docker/", showsExcluded: true)
        project.cancelExclusion("vendor/", roots: [])
        let listed = harness.store.preferences.excludedFolderProjects
        #expect(listed.map(\.marks) == [ExcludedFolderMarks(excluded: ["/docker"], included: ["/vendor"])])
        harness.store.preferences.removeExcludedFolderMark("/docker", of: root)
        #expect(harness.store.preferences.excludedFolderMarks(of: root) == ExcludedFolderMarks(included: ["/vendor"]))
        let notice = harness.store.noticeCenter.stack(in: .settings).last
        guard case .excludedFolders(let undo) = notice?.content else {
            Issue.record("no notice with Undo in the Settings window")
            return
        }
        #expect(undo.title.hasPrefix("Removed /docker from "))
        harness.store.preferences.undoExcludedFolders(undo)
        #expect(harness.store.preferences.excludedFolderMarks(of: root).excluded == ["/docker"])
        // An Undo of marks changed since does nothing.
        harness.store.preferences.removeExcludedFolderMark("/vendor", of: root)
        harness.store.preferences.undoExcludedFolders(undo)
        #expect(harness.store.preferences.excludedFolderMarks(of: root) == ExcludedFolderMarks(excluded: ["/docker"]))
    }

    @Test("Settings' removed built-ins and added folders change every project; Open file follows them")
    func settings() async {
        let (store, project) = await makeStore(["vendor/a.php", "tmp/b.txt"])
        var settings = harness.store.settings
        settings.excludedFolders = ExcludedFolderSettings(added: ["/tmp"], removedBuiltIns: ["/vendor"])
        await harness.store.appSettings.save(settings)
        #expect(project.excludedFolders.isExcluded("tmp/b.txt"))
        #expect(!project.excludedFolders.isExcluded("vendor/a.php"))
        #expect(store.excludedFolders == project.excludedFolders)
        let copy = QuickOpenCandidate.Copy(
            root: project.main.path,
            name: "main",
            files: ["vendor/a.php", "tmp/b.txt"],
            marks: [:],
            excluded: store.excludedFolders
        )
        #expect(copy.shows("vendor/a.php"))
        #expect(!copy.shows("tmp/b.txt"))
    }
}
