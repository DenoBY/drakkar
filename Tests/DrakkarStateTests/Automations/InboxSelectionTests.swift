import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarState

/// Several items of the Inbox selected as in Finder, and Archive, Delete and Restore of all of them at once.
@Suite("Several items of the Inbox", .serialized)
@MainActor
struct InboxSelectionTests {
    /// Four reports, newest first, the first one selected.
    private struct Listed {
        let fixture: AutomationsFixture
        let items: [InboxItem]

        var inbox: InboxStore { fixture.inbox }
        var order: [UUID] { inbox.visibleItems.map(\.id) }

        func ids(_ indexes: Int...) -> Set<UUID> {
            Set(indexes.map { items[$0].id })
        }

        func titles(_ indexes: Int...) -> String {
            indexes.map { items[$0].title }.joined(separator: ", ")
        }

        /// What the Inbox told of items archived or deleted together.
        var groups: [InboxGroupChange] {
            fixture.told.compactMap { notice in
                switch notice {
                case .archivedItems(let group), .inboxDeletedItems(let group): group
                default: nil
                }
            }
        }
    }

    private func listed(_ kinds: [InboxItem.Kind]? = nil) async throws -> Listed {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        fixture.inbox.screenOpened()
        let now = Date()
        let kinds = kinds ?? Array(repeating: .report(plan: [], startedTasks: []), count: 4)
        let items = try kinds.enumerated().map { index, kind in
            try fixture.item(kind, title: "Item \(index)", createdAt: now - Double(index) * 60)
        }
        await fixture.inbox.reload()
        #expect(fixture.inbox.selectedID == items[0].id)
        return Listed(fixture: fixture, items: items)
    }

    // MARK: - Selecting

    @Test("⇧-click selects the run from the last row clicked, ⌘-click adds or takes one off, the last one stays")
    func rangeAndToggle() async throws {
        let list = try await listed()
        let inbox = list.inbox

        inbox.extendSelection(to: list.items[2].id, in: list.order)
        #expect(inbox.selection.ids == list.ids(0, 1, 2))
        #expect(inbox.selectedID == list.items[2].id)
        // Rows joined to a range show no card: they are not read.
        #expect(inbox.item(list.items[1].id)?.isSeen == false)

        inbox.toggleSelection(list.items[3].id, in: list.order)
        #expect(inbox.selection.ids == list.ids(0, 1, 2, 3))
        inbox.toggleSelection(list.items[1].id, in: list.order)
        #expect(inbox.selection.ids == list.ids(0, 2, 3))
        #expect(inbox.selectedID == list.items[3].id)

        // The next range starts from the row ⌘-clicked last.
        inbox.extendSelection(to: list.items[1].id, in: list.order)
        #expect(inbox.selection.ids == list.ids(1, 2, 3))

        inbox.select(list.items[2].id)
        #expect(inbox.selection.ids == list.ids(2))
        inbox.toggleSelection(list.items[2].id, in: list.order)
        #expect(inbox.selection.ids == list.ids(2))
    }

    @Test("⇧↑↓ move the end of the range from the anchor, growing it and shrinking it back; past an end nothing moves")
    func extendWithKeys() async throws {
        let list = try await listed()
        let inbox = list.inbox
        inbox.select(list.items[1].id)

        inbox.extendSelection(by: 1, in: list.order)
        inbox.extendSelection(by: 1, in: list.order)
        #expect(inbox.selection.ids == list.ids(1, 2, 3))
        inbox.extendSelection(by: 1, in: list.order)
        #expect(inbox.selection.ids == list.ids(1, 2, 3))

        inbox.extendSelection(by: -1, in: list.order)
        #expect(inbox.selection.ids == list.ids(1, 2))
        inbox.extendSelection(by: -1, in: list.order)
        inbox.extendSelection(by: -1, in: list.order)
        #expect(inbox.selection.ids == list.ids(0, 1))
        #expect(inbox.selectedID == list.items[0].id)
    }

    @Test("⌘A selects the rows the filter leaves; another list leaves one selected")
    func selectAllUnderFilter() async throws {
        let fixture = try AutomationsFixture()
        _ = await fixture.harness.open()
        fixture.inbox.screenOpened()
        let now = Date()
        let root = "/tmp/billing"
        let first = try fixture.item(.digest, title: "First", projectPath: root, createdAt: now)
        _ = try fixture.item(.digest, title: "Other", createdAt: now - 60)
        let second = try fixture.item(.digest, title: "Second", projectPath: root, createdAt: now - 120)
        await fixture.inbox.reload()
        let inbox = fixture.inbox
        inbox.setFilter(.project(root))

        inbox.selectAll(in: inbox.visibleItems.map(\.id))
        #expect(inbox.selection.ids == [first.id, second.id])
        #expect(inbox.selectedItems.map(\.id) == [first.id, second.id])
        // Selected together, neither is read: neither shows its card, and no digest leaves for Archive.
        #expect(inbox.item(second.id)?.isSeen == false)
        #expect(inbox.selectionSummary == "2 digests")

        inbox.setView(.archive)
        #expect(inbox.selection.ids.isEmpty)
        inbox.setView(.inbox)
        #expect(inbox.selection.ids == [first.id])
        #expect(inbox.item(first.id)?.archivedAt == nil)
    }

    @Test("A digest read leaves for Archive only when the selection leaves it alone: ⇧ and ⌘ leave it be")
    func digestLeavesOnlyAlone() async throws {
        let list = try await listed([.digest, .report(plan: [], startedTasks: []), .digest])
        let inbox = list.inbox
        let digest = list.items[0].id

        inbox.toggleSelection(list.items[1].id, in: list.order)
        inbox.extendSelection(to: list.items[2].id, in: list.order)
        #expect(inbox.item(digest)?.archivedAt == nil)
        inbox.select(list.items[1].id)
        #expect(inbox.item(digest)?.archivedAt == nil)
        #expect(inbox.item(list.items[2].id)?.archivedAt == nil)

        inbox.select(digest)
        inbox.select(list.items[1].id)
        #expect(inbox.item(digest)?.archivedAt != nil)
    }

    // MARK: - Acting on several

    @Test("Archive of several: one notice with the titles, the first row selected; Undo brings all back selected")
    func archiveSeveral() async throws {
        let list = try await listed()
        let inbox = list.inbox
        let three = [list.items[1].id, list.items[2].id, list.items[3].id]
        inbox.selectAll(in: list.order)
        inbox.toggleSelection(list.items[0].id, in: list.order)

        #expect(inbox.archive(three) == .archived)
        #expect(three.allSatisfy { inbox.item($0)?.archivedAt != nil })
        #expect(inbox.selection.ids == list.ids(0))
        let group = try #require(list.groups.first)
        #expect(list.groups.count == 1)
        #expect(!list.fixture.told.contains { if case .archived = $0 { true } else { false } })
        #expect(AutomationNotice.archivedItems(group).words == ("Archived 3 items", list.titles(1, 2, 3)))
        #expect(list.fixture.app.canAct(on: .automation(.archivedItems(group))))

        inbox.undoArchive(group)
        #expect(three.allSatisfy { inbox.item($0)?.archivedAt == nil })
        #expect(inbox.view == .inbox)
        #expect(inbox.selection.ids == list.ids(1, 2, 3))
        #expect(!list.fixture.app.canAct(on: .automation(.archivedItems(group))))
        await inbox.writesEnded()
        #expect(three.allSatisfy { list.fixture.folder.item($0)?.archivedAt == nil })
    }

    @Test("Restore to Inbox of several from Archive shows them in the Inbox, selected together")
    func restoreSeveral() async throws {
        let list = try await listed()
        let inbox = list.inbox
        let two = [list.items[0].id, list.items[1].id]
        inbox.archive(two)
        inbox.setView(.archive)

        inbox.restore(two)
        #expect(inbox.view == .inbox)
        #expect(inbox.selection.ids == list.ids(0, 1))
        #expect(two.allSatisfy { inbox.item($0)?.archivedAt == nil })
    }

    @Test("Delete of several: their files go to the Trash, one notice; Undo brings all back selected")
    func deleteSeveral() async throws {
        let list = try await listed()
        let inbox = list.inbox
        let two = [list.items[0].id, list.items[2].id]

        #expect(inbox.delete(two) == .deleted)
        #expect(two.allSatisfy { inbox.item($0) == nil })
        #expect(inbox.selection.ids == list.ids(1))
        let group = try #require(list.groups.first)
        #expect(list.groups.count == 1)
        #expect(list.fixture.deletion(of: two[0]) == nil)
        #expect(AutomationNotice.inboxDeletedItems(group).words == ("Deleted 2 items", list.titles(0, 2)))
        await inbox.writesEnded()
        #expect(two.allSatisfy { list.fixture.folder.item($0) == nil })
        #expect(list.fixture.app.canAct(on: .automation(.inboxDeletedItems(group))))

        try await inbox.undoDelete(group)
        #expect(inbox.selection.ids == list.ids(0, 2))
        #expect(two.allSatisfy { list.fixture.folder.item($0) != nil })
        #expect(!list.fixture.app.canAct(on: .automation(.inboxDeletedItems(group))))
        await #expect(throws: InboxActionError.self) { try await inbox.undoDelete(group) }
    }

    @Test("A working agent among those selected asks once for all; Cancel leaves every one, confirmed all go")
    func busyAgentAsksOnce() async throws {
        let list = try await listed()
        let inbox = list.inbox
        let sessions = ScriptedSessions()
        inbox.sessions = sessions
        sessions.states[list.items[1].id] = .busy
        sessions.states[list.items[2].id] = .idle
        let three = [list.items[0].id, list.items[1].id, list.items[2].id]

        #expect(inbox.archive(three) == .asksFirst)
        #expect(inbox.delete(three) == .asksFirst)
        #expect(three.allSatisfy { inbox.item($0)?.archivedAt == nil })
        #expect(list.groups.isEmpty)
        #expect(sessions.ended.isEmpty)
        #expect(inbox.selectionSummary == "1 report")
        inbox.selectAll(in: list.order)
        #expect(inbox.selectionSummary == "4 reports · 1 agent working")

        #expect(inbox.archive(three, confirmed: true) == .archived)
        #expect(three.allSatisfy { inbox.item($0)?.archivedAt != nil })
        #expect(Set(sessions.ended) == [list.items[1].id, list.items[2].id])
        #expect(list.groups.count == 1)
    }

    @Test("Items of a server that does not answer stay; the others go, and the notice says how many stayed")
    func serverDoesNotAnswer() async throws {
        let list = try await listed([.digest, .digest])
        let inbox = list.inbox
        let kept = InboxItem(
            id: UUID(),
            automationID: UUID(),
            automationName: "Disk watch",
            createdAt: Date() - 30,
            title: "Disk almost full",
            kind: .digest
        )
        inbox.syncServers(reached: [:], cached: [HostID(rawValue: "server-1"): [kept]])
        let three = [list.items[0].id, kept.id, list.items[1].id]

        inbox.archive(three)
        #expect(inbox.item(kept.id)?.archivedAt == nil)
        #expect(inbox.visibleItems.map(\.id) == [kept.id])
        #expect(inbox.selectedID == kept.id)
        let archived = try #require(list.groups.first)
        #expect(
            AutomationNotice.archivedItems(archived).words
                == ("Archived 2 of 3 items", "\(list.titles(0, 1)). 1 stays: its server doesn’t answer.")
        )

        inbox.setView(.archive)
        inbox.delete([list.items[0].id, kept.id, list.items[1].id])
        let deleted = try #require(list.groups.first { !$0.deletions.isEmpty })
        #expect(deleted.items == [list.items[0].id, list.items[1].id])
        #expect(deleted.stayed == 1)
        #expect(inbox.item(kept.id) != nil)
    }
}
