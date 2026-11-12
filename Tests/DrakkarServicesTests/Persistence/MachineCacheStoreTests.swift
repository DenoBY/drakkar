import DrakkarModel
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

    @Test func reviewNotesHeldForAServerReadBackAndACacheWrittenBeforeThemReadsWithout() async throws {
        let folder = try TempFolder()
        let store = FileMachineCache(folder: AppSupportFolder(url: folder.url))
        let host = HostID(rawValue: "6f1c")
        let note = LineNote(
            note: ReviewNote(path: "a.py", line: 3, code: "gamma", text: "Written offline", isOnRemovedLine: false),
            onRemovedLine: false
        )
        let copy = "/home/dev/.drakkar/worktrees/sundial/ws-1"
        var place = PlaceSnapshot(root: "/home/dev/projects/sundial", home: "/home/dev", branch: "main")
        place.heldNotes = HeldReviewNotes(base: [:], notes: [copy: CopyReviewNotes(notes: [note])], queued: [copy])
        await store.save(MachineCache(places: [place]), for: host)
        let read = try #require(await store.load(host))
        #expect(read.places.first?.heldNotes == place.heldNotes)

        // A cache of a Drakkar before held notes.
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        let before = """
            {"places":[{"additions":0,"branch":"main","deletions":0,"home":"/home/dev",\
            "root":"/home/dev/projects/sundial","workspaces":[]}]}
            """
        try Data(before.utf8).write(to: file)
        let old = try #require(await store.load(host))
        #expect(old.places.map(\.root) == ["/home/dev/projects/sundial"])
        #expect(old.places.first?.heldNotes == nil)
    }

    /// A cache as a Drakkar before layout 2 reads it: only the places.
    private struct LayoutOne: Decodable {
        var places: [PlaceSnapshot]
    }

    @Test func layoutThreeKeepsTheNoticesPlaceTheInboxAndTheAutomationsAndOlderLayoutsReadEachOther() async throws {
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
        #expect(read.version == 3)

        // An older Drakkar reads the places and leaves the rest.
        let file = folder.url.appending(path: "machines/6f1c/cache.json")
        let written = try Data(contentsOf: file)
        #expect(try JSONDecoder().decode(LayoutOne.self, from: written).places == [place])

        // A cache of layout 1, the sample an older Drakkar wrote, reads without them.
        let sample = """
            {"places":[{"additions":0,"branch":"main","deletions":0,"home":"/home/dev",\
            "root":"/home/dev/projects/sundial","workspaces":[]}]}
            """
        try Data(sample.utf8).write(to: file)
        let old = try #require(await store.load(host))
        #expect(old.version == 1)
        #expect(old.places == [place])
        #expect(old.notices == nil)
        #expect(old.inbox == nil)
        #expect(old.automations == nil)
    }
}
