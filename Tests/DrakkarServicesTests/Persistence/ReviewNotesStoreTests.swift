import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Review notes store")
struct ReviewNotesStoreTests {
    /// A temporary data folder with a project and its workspace on disk.
    private struct Disk {
        let root: URL
        let project: String
        let workspace: String

        init() throws {
            root = FileManager.default.temporaryDirectory.appending(path: "review-notes-\(UUID().uuidString)")
            let projectFolder = root.appending(path: "project", directoryHint: .isDirectory)
            let workspaceFolder = root.appending(path: "ws-1", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: workspaceFolder, withIntermediateDirectories: true)
            project = projectFolder.path(percentEncoded: false)
            workspace = workspaceFolder.path(percentEncoded: false)
        }

        var notesFolder: URL { root.appending(path: "support/review-notes", directoryHint: .isDirectory) }

        func store() -> FileReviewNotesStore {
            FileReviewNotesStore(folder: notesFolder, delay: .milliseconds(10))
        }

        /// The one file the store keeps, `nil` before it writes one.
        func file() throws -> URL? {
            guard FileManager.default.fileExists(atPath: notesFolder.path(percentEncoded: false)) else { return nil }
            return try FileManager.default.contentsOfDirectory(at: notesFolder, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".broken") }
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static func copyNotes() -> CopyReviewNotes {
        var outdated = LineNote(
            note: ReviewNote(path: "app.py", line: 7, code: "return x", text: "Why x?"),
            onRemovedLine: false
        )
        outdated.isOutdated = true
        let rows = [
            DiffExcerpt.Row(kind: .added, text: "a()", line: 3),
            DiffExcerpt.Row(kind: .removed, text: "b()", line: 4),
        ]
        let range = LineNote(
            note: ReviewNote(
                path: "app.py",
                line: 3,
                code: "",
                text: "Both",
                endLine: 4,
                block: "```diff\n+a()\n-b()\n```"
            ),
            onRemovedLine: true,
            rowLine: 9,
            rows: rows
        )
        let edited = NoteDraft(
            place: NoteDraft.Place(line: 7, onRemovedLine: false, note: outdated),
            text: "Why x, really?"
        )
        let new = NoteDraft(
            place: NoteDraft.Place(
                line: 2,
                onRemovedLine: false,
                range: NoteRange(excerpt: DiffExcerpt(path: "lib.py", rows: rows), block: "```diff\n+a()\n```")
            ),
            text: "Half writ"
        )
        return CopyReviewNotes(notes: [outdated, range], drafts: ["app.py": edited, "lib.py": new])
    }

    @Test("Notes and drafts come back as they were kept, after a flush and in a new store")
    func roundTrip() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let kept = Self.copyNotes()
        let store = disk.store()
        #expect(await store.load(project: disk.project).isEmpty)
        store.keep([disk.workspace: kept], project: disk.project)
        #expect(await store.load(project: disk.project) == [disk.workspace: kept])
        await store.flush()
        #expect(try disk.file() != nil)
        #expect(await disk.store().load(project: disk.project) == [disk.workspace: kept])
    }

    @Test("What is kept is written after the delay, even when nothing holds the store")
    func writtenAfterDelay() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let kept = Self.copyNotes()
        disk.store().keep([disk.workspace: kept], project: disk.project)
        var read: [String: CopyReviewNotes] = [:]
        let deadline = ContinuousClock.now + .seconds(20)
        while read.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            read = await disk.store().load(project: disk.project)
        }
        #expect(read == [disk.workspace: kept])
    }

    @Test("A project without notes left has no file")
    func emptyRemovesFile() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await store.flush()
        #expect(try disk.file() != nil)
        store.keep([disk.workspace: CopyReviewNotes()], project: disk.project)
        await store.flush()
        #expect(try disk.file() == nil)
    }

    @Test("A copy whose folder is not there keeps its notes: its volume may come back")
    func absentCopyKept() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let unmounted = "/Volumes/not-mounted-\(UUID().uuidString)/ws-1"
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes(), unmounted: Self.copyNotes()], project: disk.project)
        await store.flush()
        #expect(await disk.store().load(project: disk.project).keys.sorted() == [unmounted, disk.workspace].sorted())
    }

    @Test("Only the user can read the file: notes quote code")
    func ownerOnly() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    }

    @Test("A project Drakkar forgets has no file left")
    func forgottenProject() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await store.flush()
        #expect(try disk.file() != nil)
        let next = disk.store()
        next.forget(project: disk.project)
        await next.flush()
        #expect(try disk.file() == nil)
        #expect(await next.load(project: disk.project).isEmpty)
    }

    @Test("A file without the fields of later versions reads; a note or draft that cannot be read costs only itself")
    func olderAndPartlyBroken() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        let json = """
            {"version": 1, "root": "\(disk.project)", "copies": {"\(disk.workspace)": {
              "notes": [
                {"note": {"id": "\(UUID())", "path": "a.py", "line": 2, "code": "x", "text": "Old"},
                 "onRemovedLine": false, "rowLine": 2},
                {"note": {"path": "a.py"}}
              ],
              "drafts": {"a.py": {"place": {"line": 2, "onRemovedLine": false}, "text": "Draft"}, "b.py": 3}
            }}}
            """
        try Data(json.utf8).write(to: file)
        let copy = try #require(await disk.store().load(project: disk.project)[disk.workspace])
        #expect(copy.notes.map(\.note.text) == ["Old"])
        #expect(copy.notes.first?.isOutdated == false)
        #expect(copy.notes.first?.rows == nil)
        #expect(copy.drafts.keys.sorted() == ["a.py"])
        #expect(copy.drafts["a.py"]?.text == "Draft")
    }

    @Test("A broken file is set aside and the project starts without notes")
    func brokenSetAside() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        try Data("{ not json".utf8).write(to: file)
        #expect(await disk.store().load(project: disk.project).isEmpty)
        let broken = file.deletingPathExtension().appendingPathExtension("broken.json")
        #expect(FileManager.default.fileExists(atPath: broken.path(percentEncoded: false)))
    }

    @Test("A file from a newer Drakkar is not read and not written over")
    func newerVersionKept() async throws {
        let disk = try Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        let newer = Data(#"{"version": 99, "copies": {}}"#.utf8)
        try newer.write(to: file)
        let next = disk.store()
        #expect(await next.load(project: disk.project).isEmpty)
        next.keep([disk.workspace: Self.copyNotes()], project: disk.project)
        await next.flush()
        #expect(try Data(contentsOf: file) == newer)
    }
}
