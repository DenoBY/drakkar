import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Workbooks and videos in the editor")
struct ViewerDocumentTests {
    let harness = Harness()
    let files = FakeProjectFiles()
    let workbook = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x06, 0x00])
    let movie = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70])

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

    @Test("A workbook opens in its viewer with its bytes and size, not as a binary file")
    func workbookOpens() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "budget.xlsx"), workbook)
        let document = store.open("budget.xlsx", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.spreadsheet) })
        #expect(document.picture?.data == workbook)
        #expect(document.fileSize == workbook.count)
        #expect(document.isViewOnly && !document.isBinary)
        #expect(!document.isDirty && document.saveState == .saved)
    }

    @Test("A workbook over 50 MB is only measured: too large to show")
    func workbookTooLarge() async {
        let (store, project) = await makeStore()
        let file = url(project, "ledger.xlsm")
        files.putData(file, workbook)
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 60 << 20 }
        let document = store.open("ledger.xlsm", in: project.main.path)
        #expect(await eventually { document.content != .loading })
        #expect(reason(document)?.hasPrefix("ledger.xlsm is too large to show") == true)
        #expect(document.fileSize == 60 << 20)
        #expect(files.bytesRead.withLock { $0 } == 0)
    }

    @Test("A video on this Mac is only measured, of any size: the player reads the file")
    func localVideoIsNotRead() async {
        let (store, project) = await makeStore()
        let file = url(project, "demo.mov")
        files.putData(file, movie)
        files.reportedSizes.withLock { $0[file.path(percentEncoded: false)] = 3 << 30 }
        let document = store.open("demo.mov", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.video) })
        #expect(document.picture == nil)
        #expect(document.fileSize == 3 << 30)
        #expect(document.videoVersion == 1)
        #expect(files.bytesRead.withLock { $0 } == 0)
    }

    @Test("A video macOS does not play opens in its viewer, measured and not read")
    func unplayableVideo() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "talk.webm"), movie)
        let document = store.open("talk.webm", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.unplayableVideo) })
        #expect(document.picture == nil)
        #expect(document.fileSize == movie.count)
        #expect(files.bytesRead.withLock { $0 } == 0)
    }

    @Test("A rewritten workbook shows at once, without a conflict")
    func workbookRewritten() async {
        let (store, project) = await makeStore()
        let file = url(project, "budget.xlsx")
        files.putData(file, workbook)
        let document = store.open("budget.xlsx", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.spreadsheet) })
        let version = document.picture?.version
        await store.checkDisk(document)
        #expect(document.picture?.version == version)
        files.putData(file, workbook + Data([1]))
        await store.checkDisk(document)
        #expect(document.picture?.data == workbook + Data([1]))
        #expect(document.picture?.version != version)
        #expect(document.conflict == nil)
    }

    @Test("A video on this Mac rewritten in place or resized is loaded again; an untouched one is not")
    func localVideoRewritten() async {
        let (store, project) = await makeStore()
        let file = url(project, "demo.mp4")
        let path = file.path(percentEncoded: false)
        files.putData(file, movie)
        let document = store.open("demo.mp4", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.video) })
        await store.checkDisk(document)
        #expect(document.videoVersion == 1)
        files.modificationDates.withLock { $0[path] = Date(timeIntervalSince1970: 1_800_000_000) }
        await store.checkDisk(document)
        #expect(document.videoVersion == 2)
        files.putData(file, movie + movie)
        await store.checkDisk(document)
        #expect(document.videoVersion == 3)
        #expect(document.fileSize == movie.count * 2)
        #expect(document.conflict == nil)
        #expect(files.bytesRead.withLock { $0 } == 0)
    }

    @Test("A deleted video says it is not on disk and plays again once it is back")
    func videoDeletedAndBack() async {
        let (store, project) = await makeStore()
        let file = url(project, "demo.mp4")
        files.putData(file, movie)
        let document = store.open("demo.mp4", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.video) })
        store.videoShowed(VideoFacts(width: 1920, height: 1080, duration: .seconds(134)), in: document)
        files.remove(file)
        await store.checkDisk(document)
        #expect(reason(document) == "demo.mp4 is not on disk")
        #expect(document.facts.video == nil && document.fileSize == nil)
        #expect(document.conflict == nil)
        files.putData(file, movie)
        await store.checkDisk(document)
        #expect(document.content == .viewer(.video))
        #expect(document.videoVersion == 2)
    }

    @Test("A deleted workbook says it is not on disk and forgets its table")
    func workbookDeleted() async {
        let (store, project) = await makeStore()
        let file = url(project, "budget.xlsx")
        files.putData(file, workbook)
        let document = store.open("budget.xlsx", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.spreadsheet) })
        store.spreadsheetShowed(SpreadsheetFacts(rows: 10, columns: 5), in: document)
        files.remove(file)
        await store.checkDisk(document)
        #expect(reason(document) == "budget.xlsx is not on disk")
        #expect(document.picture == nil && document.facts.spreadsheet == nil && document.fileSize == nil)
        #expect(document.conflict == nil)
    }

    @Test("A workbook is never written: Save leaves the disk alone")
    func workbookIsNotSaved() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "budget.xlsx"), workbook)
        let document = store.open("budget.xlsx", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.spreadsheet) })
        await store.save(document)
        await store.saveAll()
        #expect(files.writes.withLock { $0 } == 0)
        #expect(store.unsavedTabs.isEmpty)
    }

    @Test("The viewers' facts reach the document for the status bar")
    func facts() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "budget.xlsx"), workbook)
        let document = store.open("budget.xlsx", in: project.main.path)
        store.spreadsheetShowed(SpreadsheetFacts(rows: 10, columns: 5, shownRows: 4), in: document)
        #expect(document.facts.spreadsheet == SpreadsheetFacts(rows: 10, columns: 5, shownRows: 4))
        store.spreadsheetShowed(nil, in: document)
        #expect(document.facts.spreadsheet == nil)
        let facts = VideoFacts(width: 1080, height: 1920, duration: .seconds(3725))
        store.videoShowed(facts, in: document)
        #expect(document.facts.video == facts)
        store.videoShowed(nil, in: document)
        #expect(document.facts.video == nil)
    }

    @Test("Renaming a CSV file to a workbook's name reads it again in the workbook's viewer")
    func csvRenamedToWorkbook() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.csv"), "a,b\n1,2\n")
        await store.refresh(project.main.path)
        let document = store.open("a.csv", in: project.main.path)
        #expect(await eventually { document.content == .text })
        await store.rename("a.csv", to: "a.xlsx")
        #expect(await eventually { document.content == .viewer(.spreadsheet) })
        #expect(document.picture?.data == Data("a,b\n1,2\n".utf8))
    }

    @Test("Renaming a workbook to a video's name plays it from disk in place of its table")
    func workbookRenamedToVideo() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "a.xlsx"), workbook)
        await store.refresh(project.main.path)
        let document = store.open("a.xlsx", in: project.main.path)
        #expect(await eventually { document.content == .viewer(.spreadsheet) })
        store.spreadsheetShowed(SpreadsheetFacts(rows: 1, columns: 1), in: document)
        await store.rename("a.xlsx", to: "a.mp4")
        #expect(await eventually { document.content == .viewer(.video) })
        #expect(document.picture == nil && document.facts.spreadsheet == nil)
        #expect(document.path == "a.mp4")
    }

    @Test("Renaming an image to a video's name reads it again as a video")
    func imageRenamedToVideo() async {
        let (store, project) = await makeStore()
        files.putData(url(project, "a.png"), movie)
        await store.refresh(project.main.path)
        let document = store.open("a.png", in: project.main.path)
        #expect(await eventually { document.content == .picture })
        await store.rename("a.png", to: "a.mp4")
        #expect(await eventually { document.content == .viewer(.video) })
        #expect(document.picture == nil)
    }

    @Test("A text tab with unsaved edits keeps its text when renamed to a workbook's name")
    func editedTextKeepsItsTextWhenRenamedToWorkbook() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.csv"), "a,b\n")
        await store.refresh(project.main.path)
        let document = store.open("a.csv", in: project.main.path)
        #expect(await eventually { document.content == .text })
        store.edited(document, text: "a,b,c\n")
        await store.rename("a.csv", to: "a.xlsx")
        #expect(document.path == "a.xlsx")
        #expect(document.content == .text)
        #expect(document.buffer == "a,b,c\n")
    }

    @Test("Text typed after a rename, before the tab is read under its new name, stays", .hangGuard)
    func textTypedAfterRenameStays() async {
        let (store, project) = await makeStore()
        files.put(url(project, "a.csv"), "a,b\n")
        files.put(url(project, "a.xlsx"), "a,b\n")
        let document = store.open("a.csv", in: project.main.path)
        #expect(await eventually { document.content == .text })
        let idle = document.operation
        let latch = Latch()
        let busy = Task { await store.serialized(document) { await latch.wait() } }
        #expect(await eventually { document.operation != idle })
        let held = document.operation
        document.path = "a.xlsx"
        #expect(store.renamed(document, from: .text))
        #expect(await eventually { document.operation != held })
        let reading = document.operation
        store.edited(document, text: "a,b,c\n")
        latch.open()
        await reading?.value
        await busy.value
        #expect(document.content == .text)
        #expect(document.buffer == "a,b,c\n")
    }
}
