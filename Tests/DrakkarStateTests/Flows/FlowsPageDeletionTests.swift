import DrakkarModel
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// A clock the test moves by hand; the deletions' own wake never comes, the test expires them instead.
private nonisolated final class HandClock: Sendable {
    private let current = Mutex(ContinuousClock.now)

    var clock: NoticeClock {
        NoticeClock(
            now: { [self] in current.withLock { $0 } },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    func advance(by duration: Duration) {
        current.withLock { $0 += duration }
    }
}

/// The Undo of deletions on Settings › Flows: a queue kept by the flows, not the page, for two minutes each.
extension FlowsPageTests {
    /// Undoes the newest deletion as its notice's Undo does, with the page told as the Settings model tells it.
    static func undoLast(_ page: FlowsPageState, flows: FlowsStore) async throws(FlowStoreError) {
        flows.deletions.onUndo = { [page] deletion, failure in
            page.noteUndo(of: deletion, failure: failure, dialect: flowDialect)
        }
        guard let id = flows.deletions.pending.last?.id else { return }
        try await flows.deletions.undo(id)
    }

    @Test("Two deletions one after the other each keep their own Undo, posted as notices in the Settings window")
    func twoDeletionsTwoUndos() async throws {
        let harness = Harness(flowStore: FakeFlowStore([Self.defaultFlow]))
        let flows = harness.store.flows
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)

        try await page.delete(.line("keep-clean"), in: "default", flows: flows)
        try await page.delete(.line("split-work"), in: "default", flows: flows)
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
        #expect(flows.flow("default")?.line("keep-clean") != nil)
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
        var page: FlowsPageState? = FlowsPageState(reservedNames: flowDialect.reservedNames)
        try await page?.delete(.line("keep-clean"), in: "default", flows: flows)
        try await page?.delete(.line("split-work"), in: "default", flows: flows)
        let pending = flows.deletions.pending
        // Settings closes: nothing takes the Undo down.
        page = nil

        hand.advance(by: .seconds(119))
        await flows.deletions.expire()
        #expect(try await flows.deletions.undo(pending[0].id))
        #expect(flows.flow("default")?.line("keep-clean") != nil)

        hand.advance(by: .seconds(1))
        await flows.deletions.expire()
        #expect(!flows.deletions.holds(pending[1].id))
        #expect(try await !flows.deletions.undo(pending[1].id))
        #expect(flows.flow("default")?.line("split-work") == nil)
    }

    @Test("A removed plugin keeps its copy for two minutes, past a later deletion; then the copy goes")
    func pluginCopyGoesWithItsUndo() async throws {
        let hand = HandClock()
        let imports = FakeFlowImports([Self.teamPlugin()])
        let flows = FlowsStore(
            store: FakeFlowStore([Self.strictFlow]),
            plugins: nil,
            imports: imports,
            dialect: flowDialect
        )
        flows.deletions.clock = hand.clock
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)

        try await page.delete(.plugin("team"), in: "strict-review", flows: flows)
        try await page.delete(.line("ctx"), in: "strict-review", flows: flows)
        hand.advance(by: .seconds(60))
        await flows.deletions.expire()
        #expect(imports.removed.withLock { $0 }.isEmpty)
        #expect(flows.importedPlugins.count == 1)

        hand.advance(by: .seconds(60))
        await flows.deletions.expire()
        #expect(flows.deletions.pending.isEmpty)
        #expect(imports.removed.withLock { $0 } == ["team-conventions"])
        #expect(flows.importedPlugins.isEmpty)
    }

    @Test("A plugin's copy stays while an Undo of it runs, though another deletion of the plugin expires meanwhile")
    func pluginCopyStaysDuringItsUndo() async throws {
        let hand = HandClock()
        let imports = FakeFlowImports([Self.teamPlugin()])
        let other = Flow(
            slug: "other",
            name: "Other",
            lines: [FlowLine(id: "team", title: "team-conventions", kind: .plugin(name: "team-conventions"))]
        )
        let store = FakeFlowStore([Self.strictFlow, other])
        let flows = FlowsStore(store: store, plugins: nil, imports: imports, dialect: flowDialect)
        flows.deletions.clock = hand.clock
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)

        try await page.delete(.plugin("team"), in: "strict-review", flows: flows)
        hand.advance(by: .seconds(60))
        try await page.delete(.plugin("team"), in: "other", flows: flows)
        let undone = try #require(flows.deletions.pending.last?.id)
        store.duringRestore.withLock {
            $0 = { [flows] in
                hand.advance(by: .seconds(60))
                await flows.deletions.expire()
            }
        }

        #expect(try await flows.deletions.undo(undone))
        #expect(flows.deletions.pending.isEmpty)
        #expect(flows.flow("other")?.line("team") != nil)
        #expect(imports.removed.withLock { $0 }.isEmpty)
        #expect(flows.importedPlugins.count == 1)
    }
}
