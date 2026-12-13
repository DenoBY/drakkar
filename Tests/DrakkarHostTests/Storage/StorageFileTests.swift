import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

/// The host's backlogs and Review notes on disk: the files the app wrote before read and written the same, through
/// this Mac's client, and what the host does with a broken file, one of an older layout or of a newer build.
@Suite("Host storage on disk", .serialized, .hangGuard)
struct StorageFileTests {
    /// A host keeping its data in a temporary folder, and a client of it.
    private struct Disk {
        let folder: URL
        let host: InProcessHost
        let client: HostClient

        /// A host of its own on `folder`, a new one by default.
        init(folder: URL? = nil) async throws {
            self.folder =
                folder ?? FileManager.default.temporaryDirectory.appending(path: "host-storage-\(UUID().uuidString)")
            host = InProcessHost(storage: .inFolder(self.folder, log: DrakkarLog.silent))
            client = HostClient(
                identity: HostClient.Identity(
                    build: host.identity.build,
                    client: ClientInfo(kind: .mac, id: "disk", name: "Disk"),
                    requiresExactBuild: true
                )
            )
            try await client.connect(over: await host.connect())
        }

        var backlog: HostBacklogStorage { HostBacklogStorage(client: client, delay: .zero) }
        var notes: HostReviewNotesStore { HostReviewNotesStore(client: client, delay: .zero) }
        var preferences: HostProjectPreferences { HostProjectPreferences(client: client, delay: .zero) }

        /// The project's file in `name`.
        func file(in name: String) -> URL {
            folder.appending(path: "\(name)/\(StorageSamples.fileName)")
        }

        func write(_ text: String, in name: String) throws {
            let file = file(in: name)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data(text.utf8).write(to: file)
        }

        /// The text of the project's file in `name`.
        func text(in name: String) throws -> String? {
            let file = file(in: name)
            guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
                return nil
            }
            return String(bytes: data, encoding: .utf8)
        }

        func remove() {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private static let project = StorageSamples.project
    private static let later = Date(timeIntervalSinceReferenceDate: 800_000_600)

    /// How far the machine's replica of the backlog goes, as a sync asks before it sends anything: the machine
    /// starts to sync.
    private static func syncPosition(of disk: Disk) async throws(HostError) -> ReplicaPosition {
        try await ReplicaSync(.backlog).position(of: ReplicaPeer(client: disk.client, project: project))
    }

    @Test("A backlog of version 1, as Drakkar before remote mode wrote it, becomes a replica on disk once read")
    func backlogOfVersionOne() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        try disk.write(StorageSamples.backlog, in: "backlog")
        let storage = disk.backlog
        let read = try #require(await storage.load(project: Self.project))
        #expect(read.tasks.map(\.number) == [2, 1])
        #expect(read.nextNumber == 4)
        #expect(read.task(1)?.body == "`a.swift:12`")
        #expect(read.task(2)?.projects == ["web", "api"])
        let written = try #require(try disk.text(in: "backlog"))
        #expect(written.contains(#""version" : 2"#) && written.contains(#""root" : "\#(Self.project)""#))
        let files = try FileManager.default.contentsOfDirectory(
            atPath: disk.file(in: "backlog").deletingLastPathComponent().path(percentEncoded: false)
        )
        #expect(files == [StorageSamples.fileName])
        let position = try await Self.syncPosition(of: disk)
        // Another run reads the same replica: its tasks are the same records.
        let again = try await Disk(folder: disk.folder)
        #expect(await again.backlog.load(project: Self.project) == read)
        #expect(try await Self.syncPosition(of: again) == position)
    }

    @Test("A backlog of version 1 with fields left out and an entry that does not read keeps the rest and its numbers")
    func olderBacklog() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        try disk.write(StorageSamples.backlogOld, in: "backlog")
        let storage = disk.backlog
        let read = try #require(await storage.load(project: Self.project))
        #expect(read.tasks.map(\.number) == [3, 5, 7])
        #expect(read.nextNumber == 8)
        #expect(read.tasks.allSatisfy { $0.label == nil && $0.link == nil && $0.body.isEmpty })
        #expect(read.task(5)?.commit == "abc1234")
        #expect(read.task(7)?.projects == ["web"])
        var changed = read
        try changed.add(title: "Added on another Mac", at: Self.later)
        storage.keep(changed, project: Self.project, previous: read)
        await storage.flush()
        let again = try await Disk(folder: disk.folder)
        #expect(await again.backlog.load(project: Self.project) == changed)
    }

    @Test("A new project's backlog is a replica on disk from its first change, and syncs as it is")
    func newBacklog() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        let storage = disk.backlog
        let read = try #require(await storage.load(project: Self.project))
        var changed = read
        try changed.add(title: "First", at: Self.later)
        storage.keep(changed, project: Self.project, previous: read)
        await storage.flush()
        let written = try #require(try disk.text(in: "backlog"))
        #expect(written.contains(#""version" : 2"#))
        let position = try await Self.syncPosition(of: disk)
        #expect(try disk.text(in: "backlog") == written)
        // Another run reads the same replica.
        let again = try await Disk(folder: disk.folder)
        #expect(await again.backlog.load(project: Self.project) == changed)
        #expect(try await Self.syncPosition(of: again) == position)
    }

    @Test("A backlog replica is read from its file and written after a change as the host writes it")
    func backlogReplica() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        try disk.write(StorageSamples.backlogReplica, in: "backlog")
        let storage = disk.backlog
        let read = try #require(await storage.load(project: Self.project))
        #expect(read.tasks.map(\.number) == [2, 1])
        #expect(read.nextNumber == 4)
        #expect(read.task(1)?.body == "`a.swift:12`")
        #expect(read.task(2)?.projects == ["web", "api"])
        var changed = read
        try changed.edit(1, title: "Git log keeps the old branch, again", body: "")
        _ = try changed.delete(2, listed: { _ in false })
        storage.keep(changed, project: Self.project, previous: read)
        await storage.flush()
        #expect(try disk.text(in: "backlog") == StorageSamples.backlogReplicaChanged)
        #expect(await disk.backlog.load(project: Self.project) == changed)
    }

    @Test("A write that fails turns no write off: the next one goes through, and the backlog syncs once it is on disk")
    func failedWrite() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        try disk.write(StorageSamples.backlogReplica, in: "backlog")
        let storage = disk.backlog
        let read = try #require(await storage.load(project: Self.project))
        let folder = disk.file(in: "backlog").deletingLastPathComponent().path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        var changed = read
        try changed.edit(1, title: "Not written", body: "")
        storage.keep(changed, project: Self.project, previous: read)
        await storage.flush()
        #expect(try disk.text(in: "backlog") == StorageSamples.backlogReplica)
        await #expect(throws: HostError.self) { try await Self.syncPosition(of: disk) }

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        var again = changed
        try again.add(title: "Written", at: Self.later)
        storage.keep(again, project: Self.project, previous: changed)
        await storage.flush()
        let written = try #require(try disk.text(in: "backlog"))
        #expect(written.contains("Not written") && written.contains("Written"))
        _ = try await Self.syncPosition(of: disk)
        #expect(try disk.text(in: "backlog") == written)
    }

    @Test("Shared settings whose replica file is of a newer build are not synced, and the file stays as it is")
    func newerSharedSettingsReplica() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        let newer = #"{"version": 99, "root": "/Users/dev/Projects/sundial", "replica": {}}"#
        try disk.write(newer, in: "shared-preferences")
        let peer = ReplicaPeer(client: disk.client, project: Self.project)
        await #expect(throws: HostError.self) { try await ReplicaSync(.sharedPreferences).position(of: peer) }
        #expect(try disk.text(in: "shared-preferences") == newer)
    }

    @Test("Review notes the app wrote, of the current and an older shape, are written after a change as the app did")
    func notesAsTheAppWroteThem() async throws {
        for (sample, expected) in [
            (StorageSamples.notes, StorageSamples.notesChanged),
            (StorageSamples.notesOld, StorageSamples.notesOldChanged),
        ] {
            let disk = try await Disk()
            defer { disk.remove() }
            try disk.write(sample, in: "review-notes")
            let store = disk.notes
            let read = try #require(await store.load(project: Self.project))
            store.keep(Self.changed(read), project: Self.project, previous: read)
            await store.flush()
            #expect(try disk.text(in: "review-notes") == expected)
        }
    }

    @Test("Notes of an older shape read as the app read them: what cannot be read costs only itself")
    func olderNotes() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        try disk.write(StorageSamples.notesOld, in: "review-notes")
        let read = try #require(await disk.notes.load(project: Self.project))
        let copy = try #require(read["/Users/dev/Projects/sundial/.worktrees/ws-1"])
        #expect(read.count == 1)
        #expect(copy.notes.map(\.note.text) == ["Old"])
        #expect(copy.notes.first?.isOutdated == false)
        #expect(copy.notes.first?.rows == nil)
        #expect(copy.drafts.keys.sorted() == ["a.py"])
    }

    @Test("A project left without tasks or notes has no file; what is kept is the owner's alone")
    func emptyHasNoFileAndFilesAreOwnersOnly() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        let storage = disk.backlog
        var backlog = Backlog()
        try backlog.add(title: "One", at: Self.later)
        storage.keep(backlog, project: Self.project, previous: Backlog())
        await storage.flush()
        let attributes = try FileManager.default.attributesOfItem(
            atPath: disk.file(in: "backlog").path(percentEncoded: false)
        )
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let notes = disk.notes
        let copies = Self.changed([:])
        notes.keep(copies, project: Self.project, previous: [:])
        await notes.flush()
        #expect(try disk.text(in: "review-notes") != nil)
        notes.forget(project: Self.project)
        await notes.flush()
        #expect(try disk.text(in: "review-notes") == nil)
        #expect(await notes.load(project: Self.project)?.isEmpty == true)
    }

    @Test("A broken file is set aside and the project starts empty; one of a newer build is not written over")
    func brokenAndNewer() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        try disk.write("{ not json", in: "backlog")
        #expect(await disk.backlog.load(project: Self.project)?.isUnused == true)
        let broken = disk.folder.appending(path: "backlog/\(StorageSamples.fileName)")
            .deletingPathExtension().appendingPathExtension("broken.json")
        #expect(FileManager.default.fileExists(atPath: broken.path(percentEncoded: false)))

        let newer = #"{"version": 99, "copies": {}}"#
        try disk.write(newer, in: "review-notes")
        let notes = disk.notes
        #expect(await notes.load(project: Self.project)?.isEmpty == true)
        notes.keep(Self.changed([:]), project: Self.project, previous: [:])
        await notes.flush()
        #expect(try disk.text(in: "review-notes") == newer)
    }

    @Test("A broken preferences file is set aside; one of a newer build, of another shape too, is not written over")
    func brokenAndNewerPreferences() async throws {
        let file = { (disk: Disk) in
            try? FileManager.default.createDirectory(at: disk.folder, withIntermediateDirectories: true)
            return disk.folder.appending(path: "project-preferences.json")
        }
        let text = { (disk: Disk) in
            FileManager.default.contents(atPath: file(disk).path(percentEncoded: false)).flatMap {
                String(bytes: $0, encoding: .utf8)
            }
        }
        let broken = try await Disk()
        defer { broken.remove() }
        try Data("{ not json".utf8).write(to: file(broken))
        #expect(await broken.preferences.load()?.isEmpty == true)
        let aside = broken.folder.appending(path: "project-preferences.broken.json")
        #expect(FileManager.default.fileExists(atPath: aside.path(percentEncoded: false)))

        let newer = try await Disk()
        defer { newer.remove() }
        let shape = #"{"version": 99, "projectPreferences": {"by": "root"}}"#
        try Data(shape.utf8).write(to: file(newer))
        let preferences = newer.preferences
        #expect(await preferences.load()?.isEmpty == true)
        var entry = ProjectPreferences(root: URL(filePath: "/projects/sundial", directoryHint: .isDirectory))
        entry.lastBranchType = "fix"
        preferences.keep(entry, previous: ProjectPreferences(root: entry.root))
        await preferences.flush()
        #expect(text(newer) == shape)
    }

    @Test("Settings kept under a link to a project's folder and under its real path are the one project's entry")
    func preferencesOfOneFolderUnderTwoPaths() async throws {
        let disk = try await Disk()
        defer { disk.remove() }
        // The temporary folder is under `/var`, which macOS links into `/private`.
        let real = disk.folder.appending(path: "sundial", directoryHint: .isDirectory)
        let link = disk.folder.appending(path: "link", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let preferences = disk.preferences
        var branch = ProjectPreferences(root: link)
        branch.lastBranchType = "fix"
        preferences.keep(branch, previous: ProjectPreferences(root: link))
        var favourites = ProjectPreferences(root: real)
        favourites.favouritesOnly = true
        preferences.keep(favourites, previous: ProjectPreferences(root: real))
        await preferences.flush()

        let kept = try #require(await preferences.load())
        #expect(kept.count == 1)
        #expect(kept.first?.lastBranchType == "fix")
        #expect(kept.first?.favouritesOnly == true)
    }

    /// The change the samples were changed with: a note added and the first removed, a draft added and one
    /// removed, and a copy added.
    private static func changed(_ read: [String: CopyReviewNotes]) -> [String: CopyReviewNotes] {
        var copies = read
        let key = "/Users/dev/Projects/sundial/.worktrees/ws-1"
        var copy = copies[key] ?? CopyReviewNotes()
        copy.notes.append(
            LineNote(
                note: ReviewNote(
                    id: UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000003") ?? UUID(),
                    path: "b.py",
                    line: 1,
                    code: "y",
                    text: "Added"
                ),
                onRemovedLine: false
            )
        )
        copy.drafts["c.py"] = NoteDraft(place: NoteDraft.Place(line: 4, onRemovedLine: true), text: "New draft")
        copy.drafts["a.py"] = nil
        if !copy.notes.isEmpty { copy.notes.removeFirst() }
        copies[key] = copy
        copies["/Users/dev/Projects/sundial/.worktrees/ws-2"] = CopyReviewNotes(
            drafts: ["d.py": NoteDraft(place: NoteDraft.Place(line: 1, onRemovedLine: false), text: "Other")]
        )
        return copies
    }
}
