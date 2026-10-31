import DrakkarCore
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Backlog store")
struct BacklogStoreTests {
    /// A temporary data folder.
    private struct Disk {
        let root: URL
        let project = "/projects/drakkar"

        init() {
            root = FileManager.default.temporaryDirectory.appending(path: "backlog-\(UUID().uuidString)")
        }

        var folder: URL { root.appending(path: "support/backlog", directoryHint: .isDirectory) }

        func store() -> FileBacklogStore {
            FileBacklogStore(folder: folder, delay: .milliseconds(10))
        }

        /// The one file the store keeps, `nil` before it writes one.
        func file() throws -> URL? {
            guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)) else { return nil }
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "json" && !$0.lastPathComponent.contains(".broken") }
        }

        func remove() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private static func backlog() throws -> Backlog {
        var backlog = Backlog()
        try backlog.add(title: "Git log keeps the old branch", body: "`a.swift:12`", label: .bug, at: now)
        try backlog.add(title: "Show the Todo count", projects: ["web", "api"], at: now)
        try backlog.add(title: "Gone", at: now)
        try backlog.delete(3, listed: { _ in false })
        let workspace = BacklogWorkspace(path: "/projects/drakkar/.worktrees/ws-1", branch: "fix/git-log-keeps")
        try backlog.take(1, link: .workspace(workspace), listed: { _ in false })
        try backlog.take(2, link: .mainSession(paneID: UUID(), sessionID: "abc"), listed: { _ in false })
        try backlog.finish(2, commit: "1234567", listed: { _ in false }, at: now)
        return backlog
    }

    @Test("A backlog comes back as it was kept, after a flush and in a new store, its next number too")
    func roundTrip() async throws {
        let disk = Disk()
        defer { disk.remove() }
        let kept = try Self.backlog()
        let store = disk.store()
        #expect(await store.load(project: disk.project).isUnused)
        store.keep(kept, project: disk.project)
        #expect(await store.load(project: disk.project) == kept)
        await store.flush()
        #expect(try disk.file() != nil)
        let read = await disk.store().load(project: disk.project)
        #expect(read == kept)
        #expect(read.nextNumber == 4)
    }

    @Test("What is kept is written after the delay, even when nothing holds the store")
    func writtenAfterDelay() async throws {
        let disk = Disk()
        defer { disk.remove() }
        let kept = try Self.backlog()
        disk.store().keep(kept, project: disk.project)
        var read = Backlog()
        let deadline = ContinuousClock.now + .seconds(20)
        while read.isUnused, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
            read = await disk.store().load(project: disk.project)
        }
        #expect(read == kept)
    }

    @Test("Only the user can read the file: tasks quote code")
    func ownerOnly() async throws {
        let disk = Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep(try Self.backlog(), project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        #expect(file.deletingLastPathComponent().lastPathComponent == FileBacklogStore.folderName)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let header = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        #expect(header?["version"] as? Int == 1)
        #expect(header?["root"] as? String == disk.project)
    }

    @Test("Every task deleted keeps the file: its numbers are never given again")
    func emptyKeepsNumbers() async throws {
        let disk = Disk()
        defer { disk.remove() }
        var backlog = Backlog()
        try backlog.add(title: "Only", at: Self.now)
        try backlog.delete(1, listed: { _ in false })
        let store = disk.store()
        store.keep(backlog, project: disk.project)
        await store.flush()
        #expect(await disk.store().load(project: disk.project).nextNumber == 2)
        store.keep(Backlog(), project: disk.project)
        await store.flush()
        #expect(try disk.file() == nil)
    }

    @Test("A task that cannot be read costs only itself, and its number is not given again")
    func partlyBroken() async throws {
        let disk = Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep(try Self.backlog(), project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        let json = """
            {"version": 1, "root": "\(disk.project)", "nextNumber": 3, "tasks": [
              {"number": 1, "title": "Kept", "status": "todo", "createdAt": 0},
              {"number": 5, "title": "Broken", "status": "someday", "createdAt": 0}
            ]}
            """
        try Data(json.utf8).write(to: file)
        let read = await disk.store().load(project: disk.project)
        #expect(read.tasks.map(\.title) == ["Kept"])
        #expect(read.nextNumber == 3)
    }

    @Test("A broken file is set aside and the project starts with an empty backlog")
    func brokenSetAside() async throws {
        let disk = Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep(try Self.backlog(), project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        try Data("{ not json".utf8).write(to: file)
        #expect(await disk.store().load(project: disk.project).isUnused)
        let broken = file.deletingPathExtension().appendingPathExtension("broken.json")
        #expect(FileManager.default.fileExists(atPath: broken.path(percentEncoded: false)))
    }

    @Test("A file from a newer Drakkar is not read and not written over")
    func newerVersionKept() async throws {
        let disk = Disk()
        defer { disk.remove() }
        let store = disk.store()
        store.keep(try Self.backlog(), project: disk.project)
        await store.flush()
        let file = try #require(try disk.file())
        let newer = Data(#"{"version": 2, "tasks": [{"number": 1}]}"#.utf8)
        try newer.write(to: file)
        let next = disk.store()
        #expect(await next.load(project: disk.project).isUnused)
        next.keep(try Self.backlog(), project: disk.project)
        await next.flush()
        #expect(try Data(contentsOf: file) == newer)
    }
}
