import DrakkarHost
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("File tabs: the copy's name")
struct FileTabCopyTests {
    @Test("A file's tab names its copy unless it's the main checkout; its tooltip names it and tells of unsaved edits")
    func copyUnlessMain() async throws {
        let project = try BenchProject(name: "shop")
        defer { project.remove() }
        let other = project.base.appending(path: "other-copy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let files = FilesStore(
            project: project.store,
            services: FilesServices(
                files: DiskFiles(runner: SystemProcessRunner()),
                languageServers: { root in
                    LanguageServerPool(
                        repositoryRoot: root.path(percentEncoded: false),
                        locator: LanguageServerLocator.standard(),
                        machine: NoLanguageServerMachine(),
                        files: DiskFiles(runner: SystemProcessRunner())
                    )
                }
            )
        )
        let mainName = files.name(of: project.root)
        let own = EditorDocument(copy: project.root, path: "a.swift")
        let others = EditorDocument(copy: other, path: "b.swift")
        for shownCopy in [project.root, other] {
            files.showCopy(shownCopy)
            await Bench.drain()
            #expect(FileTabLook.copyName(of: own, in: files).isEmpty)
            #expect(FileTabLook.copyName(of: others, in: files) == "other-copy")
            #expect(FileTabLook.place(of: own, in: files) == mainName)
            #expect(FileTabLook.place(of: others, in: files) == "other-copy")
        }
        #expect(FileTabLook.toolTip(of: own, in: files) == "\(mainName) · a.swift")
        own.isDirty = true
        #expect(
            FileTabLook.toolTip(of: own, in: files)
                == "\(mainName) · a.swift\nNot saved yet: it saves by itself after a pause in typing, or now with ⌘S"
        )
    }
}
