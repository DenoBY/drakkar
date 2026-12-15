import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// What this Mac last knew of each server: one file per host id, a broken or foreign one read as nothing.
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
        #expect(await store.load(host) == nil)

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

    @Test func aCacheOfTheLayoutBeforeWaitingNotesReadsAndIsWrittenInTheCurrentOne() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "6f1c")
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let earlier =
            #"{"version":5,"places":[{"root":"/srv/sundial","home":"/home/dev","additions":0,"deletions":0,"workspaces":[]}]}"#
        try Data(earlier.utf8).write(to: file)
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let read = try #require(await store.load(host))
        #expect(read.places.first?.root == "/srv/sundial")
        await store.save(read, for: host)
        let written =
            #"{"places":[{"additions":0,"deletions":0,"home":"\/home\/dev","root":"\/srv\/sundial","workspaces":[]}],"version":6}"#
        #expect(try String(contentsOf: file, encoding: .utf8) == written)
    }

    @Test func heldNotesWrittenBeforeNotesWaitedInPanesReadWithTheirQueue() throws {
        let earlier = #"{"base":{},"notes":{"/srv/ws-1":{"notes":[]}},"queued":["/srv/ws-1"]}"#
        let held = try JSONDecoder().decode(HeldReviewNotes.self, from: Data(earlier.utf8))
        #expect(held.queued == ["/srv/ws-1"])
        #expect(held.waiting.isEmpty)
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

    @Test func eachPlacesSessionsReadBack() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let session = SessionSummary(
            id: "7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d",
            agent: .claude,
            cwd: URL(filePath: "/home/dev/projects/sundial", directoryHint: .isDirectory),
            title: "Ring buffer for pane scrollback",
            titleSource: .generated,
            branch: "main",
            messageCount: 27,
            startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            isHeadless: false,
            transcript: URL(filePath: "/home/dev/.drakkar-host/claude/config/projects/x/7a6b.jsonl")
        )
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

    @Test func theMovesToldOfReadBackAndACacheOfAnotherLayoutIsLeftAsItIs() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let move = try #require(UUID(uuidString: "0C8F2B6E-5D1A-4E7B-9A3C-2F4D6E8A0B1C"))
        let cache = MachineCache(notices: NoticePlace(journal: UUID(), seq: 7), toldStayedMoves: [move])
        await store.save(cache, for: host)
        let read = try #require(await store.load(host))
        #expect(read == cache)

        // A cache of another layout reads as nothing and is not written over: it may hold notes for the server.
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        let sample = """
            {"version":4,"places":[],"notices":{"journal":"7E1D2C3B-4A59-4687-9A0B-1C2D3E4F5A6B","seq":12}}
            """
        try Data(sample.utf8).write(to: file)
        let other = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await other.load(host) == nil)
        await other.save(cache, for: host)
        #expect(try Data(contentsOf: file) == Data(sample.utf8))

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

        #expect(await store.load(host) == nil)
        await store.save(MachineCache(), for: host)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        #expect(try Data(contentsOf: file) == saved)
    }

    @Test func aCacheOfAnotherLayoutThatDoesNotDecodeIsLeftAsItIsAndABrokenOneIsSetAside() async throws {
        let folder = try TempFolder()
        let host = HostID(rawValue: "6f1c")
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let newer = #"{"version":7,"places":{"sundial":{"heldNotes":[]}}}"#
        try Data(newer.utf8).write(to: file)
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await store.load(host) == nil)
        await store.save(MachineCache(), for: host)
        #expect(try Data(contentsOf: file) == Data(newer.utf8))

        let broken = #"{"version":5,"places":"#
        try Data(broken.utf8).write(to: file)
        let next = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        #expect(await next.load(host) == nil)
        let aside = folder.url.appending(path: "machines/6f1c/cache.broken.json")
        #expect(try Data(contentsOf: aside) == Data(broken.utf8))
        await next.save(MachineCache(), for: host)
        #expect(await next.load(host) == MachineCache())
    }
}
