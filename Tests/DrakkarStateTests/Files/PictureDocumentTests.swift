import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Pictures in the editor")
struct PictureDocumentTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])

    private func makeStore() async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        return (store, project)
    }

    private func url(_ project: ProjectStore, _ path: String) -> URL {
        project.main.path.appending(path: path)
    }

    private func reason(_ document: EditorDocument) -> String? {
        if case .unreadable(let reason) = document.content { return reason }
        return nil
    }

    @Test("An image opens as a picture with its bytes and size, not as a binary file")
    func imageOpens() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "logo.png"), png)
        let document = store.open("logo.png", in: project.main.path)
        #expect(await eventually { document.content == .picture })
        #expect(document.picture?.data == png)
        #expect(document.fileSize == png.count)
        #expect(!document.isDirty && document.saveState == .saved)
    }

    @Test("A PDF opens as a picture too")
    func pdfOpens() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "docs/spec.pdf"), Data("%PDF-1.4".utf8))
        let document = store.open("docs/spec.pdf", in: project.main.path)
        #expect(await eventually { document.content == .picture })
    }

    @Test("An image larger than the editor reads but within the viewer's limit opens and reloads")
    func largeImageWithinLimit() async {
        let (store, project) = await makeStore()
        let file = url(project, "scan.tiff")
        files.putData(file, png)
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 20 << 20 }
        let document = store.open("scan.tiff", in: project.main.path)
        #expect(await eventually { document.content == .picture })
        let version = document.picture?.version
        files.putData(file, png + png)
        await store.checkDisk(document)
        #expect(document.content == .picture)
        #expect(document.picture?.data == png + png)
        #expect(document.picture?.version != version)
    }

    @Test("An image over 50 MB is only measured: too large to show")
    func tooLarge() async {
        let (store, project) = await makeStore()
        let file = url(project, "huge.png")
        files.putData(file, png)
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 60 << 20 }
        let document = store.open("huge.png", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        #expect(reason(document)?.hasPrefix("huge.png is too large to show") == true)
        #expect(document.fileSize == 60 << 20)
        #expect(files.bytesRead.withLock { $0 } == 0)
    }

    @Test("A rewritten image shows at once, without a conflict")
    func rewritten() async {
        let (store, project) = await makeStore()
        let file = url(project, "logo.png")
        files.putData(file, png)
        let document = store.open("logo.png", in: project.main.path)
        #expect(await eventually { document.content == .picture })
        let version = document.picture?.version
        await store.checkDisk(document)
        #expect(document.picture?.version == version)
        files.putData(file, png + Data([1]))
        await store.checkDisk(document)
        #expect(document.picture?.data == png + Data([1]))
        #expect(document.conflict == nil)
    }

    @Test("A deleted image says it is not on disk and shows again once it is back")
    func deletedAndBack() async {
        let (store, project) = await makeStore()
        let file = url(project, "logo.png")
        files.putData(file, png)
        let document = store.open("logo.png", in: project.main.path)
        #expect(await eventually { document.content == .picture })
        store.viewerShowed(.size(width: 4, height: 2), in: document)
        files.remove(file)
        await store.checkDisk(document)
        #expect(reason(document) == "logo.png is not on disk")
        #expect(document.picture == nil && document.facts.picture == nil && document.fileSize == nil)
        #expect(document.conflict == nil)
        files.putData(file, png)
        await store.checkDisk(document)
        #expect(document.content == .picture)
    }

    @Test("A picture shrunk under the limit shows again")
    func shrunkUnderLimit() async {
        let (store, project) = await makeStore()
        let file = url(project, "huge.png")
        files.putData(file, png)
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 60 << 20 }
        let document = store.open("huge.png", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = nil }
        await store.checkDisk(document)
        #expect(document.content == .picture)
    }

    @Test("The viewer's facts reach the document for the status bar")
    func facts() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "spec.pdf"), Data("%PDF".utf8))
        let document = store.open("spec.pdf", in: project.main.path)
        store.viewerShowed(.page(3, of: 12), in: document)
        #expect(document.facts.picture == .page(3, of: 12))
        store.viewerShowed(nil, in: document)
        #expect(document.facts.picture == nil)
    }

    @Test("A binary file that is not a picture keeps its words and its size")
    func otherBinary() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "app.zip"), Data([0x50, 0x4B, 0x00, 0x00]))
        let document = store.open("app.zip", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        #expect(reason(document) == "app.zip is a binary file")
        #expect(document.fileSize == 4)
        #expect(document.isBinary)
    }

    @Test("Text in another encoding is unreadable but not binary")
    func notUTF8IsNotBinary() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "legacy"), Data([0x63, 0xE9, 0x0A]))
        let document = store.open("legacy", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        #expect(reason(document) == "legacy is not UTF-8 text")
        #expect(!document.isBinary)
    }

    @Test("Renaming a text file to an image name reads it again as a picture")
    func renamedToImage() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "logo.txt"), png)
        await store.refresh(project.main.path)
        let document = store.open("logo.txt", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        #expect(reason(document) == "logo.txt is a binary file")
        await store.rename("logo.txt", to: "logo.png")
        #expect(await eventually { document.content == .picture })
        #expect(document.path == "logo.png")
    }
}
