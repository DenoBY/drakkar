import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// A move the cleanup of the machines' journals found with its source's copy kept: one row in the bell.
@MainActor
@Suite(.hangGuard)
struct MoveStayedTests {
    @Test("A move whose machine kept its copy says in the bell that the changes stayed there, and why")
    func stayedChangesInTheBell() async {
        let harness = Harness()
        _ = await harness.open()
        // In the background, a notice goes to the history at once.
        harness.store.appWindows.isActive = false
        let move = StayedMove(
            id: UUID(),
            workspace: "fix-reattach",
            machine: "dev-1",
            reason: "src/conn.swift changed during the move."
        )

        harness.store.serverPlaces.noteStayed(move)

        #expect(
            harness.store.noticeCenter.history.map(\.content) == [
                .message(
                    NoticeMessage(
                        .waiting,
                        title: "fix-reattach: changes stayed on dev-1",
                        detail: "src/conn.swift changed during the move."
                    )
                )
            ]
        )
        #expect(harness.store.noticeCenter.history.first?.category == .server)
    }

    @Test("Each move whose machine kept its copy is told once, also after a relaunch, until the journals end it")
    func stayedIsToldOncePerMove() async throws {
        let cache = MemoryCache()
        var parts = PlaceStoresTests.Server(workspaces: []).parts
        parts.cache = cache
        let harness = Harness(servers: parts)
        _ = await harness.open()
        harness.store.appWindows.isActive = false
        let move = StayedMove(id: UUID(), workspace: "fix-reattach", machine: "dev-1", reason: "It changed.")
        let thisMac = harness.store.services.thisMacId

        harness.store.serverPlaces.noteStayed(move)
        harness.store.serverPlaces.noteStayed(move)
        #expect(await eventually { harness.store.noticeCenter.history.count == 1 })
        #expect(harness.store.machines.caches[thisMac]?.toldStayedMoves == [move.id])
        await harness.store.serverPlaces.keepPlaceCaches()
        let kept = try #require(await cache.load(thisMac))
        #expect(kept.toldStayedMoves == [move.id])

        // The next launch reads the moves told of from this Mac's cache before it tells.
        var relaunchParts = PlaceStoresTests.Server(workspaces: []).parts
        relaunchParts.cache = cache
        let relaunch = Harness(servers: relaunchParts)
        let sameMac = relaunch.store.services.thisMacId
        await cache.save(kept, for: sameMac)
        relaunch.store.appWindows.isActive = false
        relaunch.store.serverPlaces.noteStayed(move)
        #expect(await eventually { relaunch.store.machines.caches[sameMac]?.toldStayedMoves == [move.id] })
        #expect(relaunch.store.noticeCenter.history.isEmpty)

        // Gone from every machine's journal, the move is forgotten.
        relaunch.store.serverPlaces.forgetEndedStayed(keeping: [])
        #expect(relaunch.store.machines.caches[sameMac]?.toldStayedMoves == nil)
    }
}
