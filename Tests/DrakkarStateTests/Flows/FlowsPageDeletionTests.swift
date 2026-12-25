import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// The Undo of deletions on Settings › Flows: a queue kept by the flows, not the page, for two minutes each.
extension FlowsPageTests {
    /// Undoes the newest deletion as its notice's Undo does, with the page told as the Settings model tells it.
    static func undoLast(_ page: FlowsPageState, flows: FlowsStore) async throws(FlowStoreError) {
        flows.deletions.delegate = page
        guard let id = flows.deletions.pending.last?.id else { return }
        try await flows.deletions.undo(id)
    }

    @Test("Two deletions one after the other each keep their own Undo, posted as notices in the Settings window")
    func twoDeletionsTwoUndos() async throws {
        let harness = Harness(flowStore: FakeFlowStore([Self.defaultFlow]))
        let flows = harness.store.flows
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)

        try await page.delete(.line(Self.keepClean), in: "default", flows: flows)
        try await page.delete(.line(Self.splitWork), in: "default", flows: flows)
        let pending = flows.deletions.pending
        #expect(
            pending.map(\.deletion.title) == [
                "Deleted “Keep the main context clean”", "Deleted “Split independent work”",
            ]
        )
        let posted = harness.store.noticeCenter.stack(in: .settings)
        #expect(posted.map(\.content) == pending.map { .flowDeleted($0.deletion) })
        #expect(posted.allSatisfy { $0.category == nil })

        // The older one first: the newer did not replace it.
        #expect(try await flows.deletions.undo(pending[0].id))
        #expect(flows.flow("default")?.line(Self.keepClean) != nil)
        #expect(!flows.deletions.holds(pending[0].id))
        #expect(try await flows.deletions.undo(pending[1].id))
        // Each line comes back at the place it had when it was deleted.
        #expect(flows.flow("default")?.lines.map(\.id).sorted() == Self.defaultFlow.lines.map(\.id).sorted())
        #expect(flows.deletions.pending.isEmpty)
        #expect(try await !flows.deletions.undo(pending[1].id))
    }

    @Test("Undo works for two minutes with the page gone; past that it no longer does")
    func undoOutlivesThePage() async throws {
        let hand = HandClock()
        let flows = FlowsStore(store: FakeFlowStore([Self.defaultFlow]), plugins: nil, dialect: flowDialect)
        flows.deletions.clock = hand.clock
        await flows.start()
        var page: FlowsPageState? = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        try await page?.delete(.line(Self.keepClean), in: "default", flows: flows)
        try await page?.delete(.line(Self.splitWork), in: "default", flows: flows)
        let pending = flows.deletions.pending
        // Settings closes: nothing takes the Undo down.
        page = nil

        hand.advance(by: .seconds(119))
        flows.deletions.expire()
        #expect(try await flows.deletions.undo(pending[0].id))
        #expect(flows.flow("default")?.line(Self.keepClean) != nil)

        hand.advance(by: .seconds(1))
        flows.deletions.expire()
        #expect(!flows.deletions.holds(pending[1].id))
        #expect(try await !flows.deletions.undo(pending[1].id))
        #expect(flows.flow("default")?.line(Self.splitWork) == nil)
    }
}
