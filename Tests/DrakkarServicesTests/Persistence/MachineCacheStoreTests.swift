import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// What this Mac last knew of each server: a folder per host id of a cache, the notes held for it and what was seen
/// of it; a broken or foreign one read as nothing.
@Suite(.hangGuard)
struct MachineCacheStoreTests {
    @Test func aSavedCacheReadsBackPerServerAndABrokenOrForeignNameReadsAsNothing() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        #expect(await store.load(host) == nil)

        let cache = MachineCache(places: [
            PlaceSnapshot(
                root: "/home/dev/projects/sundial",
                home: "/home/dev",
                branch: "main",
                additions: 3,
                workspaces: [
                    CopySnapshot(
                        path: "/home/dev/.drakkar/worktrees/sundial/ws-1",
                        folderName: "ws-1",
                        branch: "ws-1",
                        additions: 12,
                        deletions: 4
                    )
                ]
            )
        ])
        await store.save(cache, for: host)
        #expect(await store.load(host) == cache)
        #expect(await store.load(HostID(rawValue: "another")) == nil)
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))

        try Data("{".utf8).write(to: file)
        #expect(await store.load(host) == MachineCache(), "What was seen has a file of its own")

        // An id that is no plain folder name is neither read nor written.
        let foreign = HostID(rawValue: "../escape")
        await store.save(cache, for: foreign)
        #expect(await store.load(foreign) == nil)
        #expect(
            !FileManager.default.fileExists(atPath: folder.url.appending(path: "escape").path(percentEncoded: false))
        )
    }

    @Test func reviewNotesHeldForAServerReadBack() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 3, code: "gamma", text: "Written offline", isOnRemovedLine: false),
            onRemovedLine: false
        )
        let copy = "/home/dev/.drakkar/worktrees/sundial/ws-1"
        var place = PlaceSnapshot(root: "/home/dev/projects/sundial", home: "/home/dev", branch: "main")
        place.heldNotes = HeldReviewNotes(
            base: [:],
            notes: [copy: CopyReviewNotes(notes: [note])],
            waiting: [WaitingReviewNotes(copy: copy, pane: UUID(), notes: [note])]
        )
        await store.save(MachineCache(places: [place]), for: host)
        let read = try #require(await store.load(host))
        #expect(read.places.first?.heldNotes == place.heldNotes)
    }

    @Test func aCacheOlderThanThisDrakkarReadsIsSetAsideThenWrittenAnew() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "6f1c")
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let earlier =
            #"{"version":5,"places":[{"root":"/srv/sundial","home":"/home/dev","additions":0,"deletions":0,"workspaces":[]}]}"#
        try Data(earlier.utf8).write(to: file)
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await store.load(host) == nil)
        await store.save(MachineCache(), for: host)
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"places":[],"version":8}"#)
        let aside = file.deletingLastPathComponent().appending(path: "cache.v5.old.json")
        #expect(try String(contentsOf: aside, encoding: .utf8) == earlier)
    }

    @Test func theNoticesPlaceTheInboxAndTheAutomationsReadBack() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let item = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Night logs",
            createdAt: Date(timeIntervalSince1970: 1_800_000_000),
            title: "3 errors in the night logs",
            kind: .digest
        )
        let place = PlaceSnapshot(root: "/home/dev/projects/sundial", home: "/home/dev", branch: "main")
        let automation = AutomationEntry(
            slug: "night-logs",
            folder: URL(filePath: "/home/dev/.drakkar-host/automations/night-logs", directoryHint: .isDirectory),
            automation: nil,
            status: .broken(reason: "automation.json can't be read"),
            hash: nil,
            isEnabled: false,
            lastRun: nil
        )
        let cache = MachineCache(
            places: [place],
            notices: NoticePlace(journal: UUID(), seq: 42),
            inbox: [item],
            automations: [automation]
        )
        await store.save(cache, for: host)
        let read = try #require(await store.load(host))
        #expect(read == cache)
    }

    @Test func everyDateOfAVersionSevenCacheReadsToTheMillisecondAndIsWrittenInISO8601() async throws {
        let second = { (index: Int) in Date(timeIntervalSince1970: Double(1_800_000_000_123 + index * 1_000) / 1_000) }
        let asked = AutomationAsked(
            id: UUID(),
            author: AgentChangeAuthor(agent: .claude, place: "sundial", savedAt: second(4)),
            agentID: nil,
            automation: Automation(id: UUID(), name: "Night logs", schedule: .manual),
            request: AutomationAllowRequest(hash: "h", isNewAutomation: true, changes: [], runs: [])
        )
        let cached = MachineCacheFile(
            places: [
                PlaceSnapshot(
                    root: "/home/dev/projects/sundial",
                    home: "/home/dev",
                    branch: "main",
                    sessions: [Self.session(started: second(0), updated: second(1))]
                )
            ],
            inbox: [
                InboxItem(
                    id: UUID(),
                    automationID: UUID(),
                    automationName: "Night logs",
                    createdAt: second(2),
                    title: "3 errors in the night logs",
                    kind: .digest,
                    archivedAt: second(3)
                )
            ],
            automations: [
                AutomationEntry(
                    slug: "night-logs",
                    folder: URL(filePath: "/home/dev/automations/night-logs", directoryHint: .isDirectory),
                    automation: nil,
                    status: .runnable,
                    hash: nil,
                    isEnabled: true,
                    lastRun: second(5),
                    enabledAt: second(6),
                    asked: asked
                )
            ]
        )
        guard case .object(var old) = try JSONValue(encoding: cached) else { Issue.record("no object"); return }
        old["version"] = 7
        let folder = try TempFolder()
        let machine = folder.url.appending(path: "machines/6f1c", directoryHint: .isDirectory)
        let file = machine.appending(path: "cache.json")
        try FileManager.default.createDirectory(at: machine, withIntermediateDirectories: true)
        try JSONEncoder().encode(JSONValue.object(old)).write(to: file)

        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let read = try #require(await store.load(host))
        let expected = MachineCache(places: cached.places, inbox: cached.inbox, automations: cached.automations)
        #expect(read == expected)

        await store.save(read, for: host)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains(#""created_at":"2027-01-15T08:00:02.123Z""#), "\(text)")
        #expect(OldLayout(in: [try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))]).dates.isEmpty)
        #expect(await FileMachineCache(folder: AppSupportFolder(url: folder.url)).load(host) == expected)
        let names = try FileManager.default.contentsOfDirectory(atPath: machine.path(percentEncoded: false))
        #expect(names.sorted() == ["cache.json", "held-notes.json", "seen.json"])
    }

    private static func session(started: Date?, updated: Date) -> SessionSummary {
        SessionSummary(
            id: "7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d",
            agent: .claude,
            cwd: URL(filePath: "/home/dev/projects/sundial", directoryHint: .isDirectory),
            title: "Ring buffer for pane scrollback",
            titleSource: .generated,
            branch: "main",
            messageCount: 27,
            startedAt: started,
            updatedAt: updated,
            isHeadless: false,
            transcript: URL(filePath: "/home/dev/.drakkar-host/claude/config/projects/x/7a6b.jsonl")
        )
    }

    @Test func eachPlacesSessionsReadBack() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let session = Self.session(started: nil, updated: Date(timeIntervalSince1970: 1_800_000_000))
        let place = PlaceSnapshot(
            root: "/home/dev/projects/sundial",
            home: "/home/dev",
            branch: "main",
            sessions: [session]
        )
        await store.save(MachineCache(places: [place]), for: host)
        let read = try #require(await store.load(host))
        #expect(read.places == [place])
    }

    @Test func theMovesToldOfReadBackAndAnOlderCacheIsWrittenOver() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let move = try #require(UUID(uuidString: "0C8F2B6E-5D1A-4E7B-9A3C-2F4D6E8A0B1C"))
        let cache = MachineCache(notices: NoticePlace(journal: UUID(), seq: 7), toldStayedMoves: [move])
        await store.save(cache, for: host)
        let read = try #require(await store.load(host))
        #expect(read == cache)

        // A cache older than this Drakkar reads costs only the cache: what was seen has a file of its own.
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        let sample = """
            {"version":4,"places":[],"notices":{"journal":"7E1D2C3B-4A59-4687-9A0B-1C2D3E4F5A6B","seq":12}}
            """
        try Data(sample.utf8).write(to: file)
        let other = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await other.load(host) == cache)
        await other.save(cache, for: host)
        #expect(await other.load(host) == cache)

        // An overlay keeps the moves told of that the newer cache does not name.
        #expect(read.overlaid(with: MachineCache()).toldStayedMoves == [move])
    }

    @Test func aCacheThatCannotBeReadIsNotWrittenOver() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "6f1c")
        let first = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let place = PlaceSnapshot(root: "/home/dev/projects/sundial", home: "/home/dev", branch: "main")
        await first.save(MachineCache(places: [place]), for: host)
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        let saved = try Data(contentsOf: file)
        let path = file.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))

        #expect(await store.load(host)?.places.isEmpty == true)
        await store.save(MachineCache(), for: host)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try Data(contentsOf: file) == saved)
    }

    @Test func aNewerCacheAndNewerHeldNotesAreLeftAsTheyAreAndABrokenCacheIsSetAside() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "6f1c")
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        let held = folder.url.appending(path: "machines/6f1c/held-notes.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newerCache = #"{"version":9,"places":{"sundial":{}}}"#
        let newerNotes = #"{"version":8,"places":{"sundial":{"notes":[]}}}"#
        try Data(newerCache.utf8).write(to: file)
        try Data(newerNotes.utf8).write(to: held)
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await store.load(host) == nil)
        let place = PlaceSnapshot(root: "/home/dev/projects/sundial", home: "/home/dev", branch: "main")
        await store.save(MachineCache(places: [place]), for: host)
        #expect(try Data(contentsOf: held) == Data(newerNotes.utf8))
        #expect(try Data(contentsOf: file) == Data(newerCache.utf8))

        let broken = #"{"version":5,"places":"#
        try Data(broken.utf8).write(to: file)
        let next = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await next.load(host)?.places.isEmpty == true)
        let aside = folder.url.appending(path: "machines/6f1c/cache.broken.json")
        #expect(try Data(contentsOf: aside) == Data(broken.utf8))
        await next.save(MachineCache(), for: host)
        #expect(await next.load(host) == MachineCache())
    }

    @Test func v040sCacheIsSplitIntoTheCacheTheHeldNotesAndWhatWasSeenAndNothingIsLost() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "host-1")
        let machine = folder.url.appending(path: "machines/host-1", directoryHint: .isDirectory)
        let file = machine.appending(path: "cache.json")
        try FileManager.default.createDirectory(at: machine, withIntermediateDirectories: true)
        let sample = try Data(contentsOf: Self.fixtures.appending(path: "v0.4.0/machines--cache.json"))
        try sample.write(to: file)
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))

        let read = try #require(await store.load(host))
        let place = try #require(read.places.first)
        #expect(place.root == "/srv/code/shop" && place.workspaces.map(\.folderName) == ["shop-ws-1"])
        let notes = try #require(place.heldNotes?.notes["/srv/code/shop-ws-1"]?.notes)
        #expect(notes.map(\.note.text) == ["Why?"])
        #expect(read.notices?.seq == 7)
        #expect(read.toldStayedMoves == [try #require(UUID(uuidString: "A3D5F7B9-1C2E-4F60-8A9B-C0D1E2F3A4B5"))])
        #expect(try Data(contentsOf: file) == sample, "The cache is the notes' only copy until they have their own")
        for name in ["held-notes.json", "seen.json"] {
            #expect(FileManager.default.fileExists(atPath: machine.appending(path: name).path(percentEncoded: false)))
        }

        await store.save(read, for: host)
        let cache = try String(contentsOf: file, encoding: .utf8)
        #expect(cache.contains(#""version":8"#))
        #expect(!cache.contains("heldNotes") && !cache.contains("notices") && !cache.contains("toldStayedMoves"))
        #expect(try Data(contentsOf: machine.appending(path: "cache.v6.json")) == sample)
        #expect(await FileMachineCache(folder: AppSupportFolder(url: folder.url)).load(host) == read)
    }

    @Test func aServerForgottenLosesItsFolderAndItsNeighbourKeepsEveryByte() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let (gone, kept) = (HostID(rawValue: "6f1c"), HostID(rawValue: "7a2d"))
        let cache = MachineCache(
            places: [PlaceSnapshot(root: "/srv/sundial", home: "/home/dev", branch: "main")],
            notices: NoticePlace(journal: UUID(), seq: 42)
        )
        await store.save(cache, for: gone)
        await store.save(cache, for: kept)
        _ = try folder.write("a copy", to: "machines/6f1c/cache.v6.json")

        await store.forget(gone)
        await store.forget(gone)
        await store.forget(HostID(rawValue: ".."))
        await store.forget(HostID(rawValue: ""))
        let machines = folder.url.appending(path: "machines").path(percentEncoded: false)
        #expect(try FileManager.default.contentsOfDirectory(atPath: machines) == ["7a2d"])
        #expect(await store.load(kept) == cache)

        await store.save(cache, for: gone)
        #expect(await store.load(gone) == cache)
    }

    @Test func aLinkInPlaceOfAServersFolderStaysWithWhatItLeadsTo() async throws {
        let (folder, outside) = (try TempFolder(), try TempFolder())
        _ = try outside.write("mine", to: "6f1c/cache.json")
        let files = FileManager.default
        let machines = folder.url.appending(path: "machines", directoryHint: .notDirectory)
        try files.createDirectory(at: machines, withIntermediateDirectories: true)
        let link = machines.appending(path: "6f1c", directoryHint: .notDirectory)
        try files.createSymbolicLink(at: link, withDestinationURL: outside.url.appending(path: "6f1c"))
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        await store.forget(HostID(rawValue: "6f1c"))
        #expect(try files.contentsOfDirectory(atPath: machines.path(percentEncoded: false)) == ["6f1c"])

        try files.removeItem(at: machines)
        try files.createSymbolicLink(at: machines, withDestinationURL: outside.url)
        await store.forget(HostID(rawValue: "6f1c"))
        #expect(files.fileExists(atPath: outside.url.appending(path: "6f1c/cache.json").path(percentEncoded: false)))
    }

    @Test func notesHeldForAPlaceOutliveALostCache() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 3, code: "gamma", text: "Written offline", isOnRemovedLine: false),
            onRemovedLine: false
        )
        var place = PlaceSnapshot(root: "/home/dev/projects/sundial", home: "/home/dev", branch: "main", additions: 4)
        place.heldNotes = HeldReviewNotes(
            base: [:],
            notes: ["/home/dev/projects/sundial": CopyReviewNotes(notes: [note])]
        )
        await store.save(MachineCache(places: [place]), for: host)
        try FileManager.default.removeItem(at: folder.url.appending(path: "machines/6f1c/cache.json"))

        let read = try #require(await FileMachineCache(folder: AppSupportFolder(url: folder.url)).load(host))
        #expect(
            read.places
                == [PlaceSnapshot(root: place.root, home: place.home, branch: nil, heldNotes: place.heldNotes)]
        )
    }

    @Test func aCacheOfV040IsNotWrittenOverWhileItsNotesCannotBeRead() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "host-1")
        let machine = folder.url.appending(path: "machines/host-1", directoryHint: .isDirectory)
        let file = machine.appending(path: "cache.json")
        let held = machine.appending(path: "held-notes.json")
        try FileManager.default.createDirectory(at: machine, withIntermediateDirectories: true)
        let sample = try Data(contentsOf: Self.fixtures.appending(path: "v0.4.0/machines--cache.json"))
        try sample.write(to: file)
        try Data().write(to: held)
        let path = held.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path) }
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))

        let read = await store.load(host)
        await store.save(read ?? MachineCache(), for: host)

        #expect(try Data(contentsOf: file) == sample)
    }

    private static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/DataFiles", directoryHint: .isDirectory)
}
