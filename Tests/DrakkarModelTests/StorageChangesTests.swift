import DrakkarModel
import Foundation
import Testing

@Suite("Changes of stored data laid over another client's")
struct StorageChangesTests {
    private struct Item: Codable, Sendable, Hashable {
        var id: Int
        var text: String
    }

    @Test("The changes between two lists turn the first into the second")
    func betweenAndApply() {
        let old = [Item(id: 1, text: "a"), Item(id: 2, text: "b"), Item(id: 3, text: "c")]
        let new = [Item(id: 4, text: "d"), Item(id: 1, text: "a"), Item(id: 3, text: "c!"), Item(id: 5, text: "e")]
        let changes = ListChange.between(old, new, key: \.id)
        var list = old
        ListChange.apply(changes, to: &list, key: \.id)
        #expect(list == new)
        #expect(ListChange.between(new, new, key: \.id).isEmpty)
    }

    @Test("Laid over a list another client changed, the changes keep its changes")
    func overAnotherClients() {
        let base = [Item(id: 1, text: "a"), Item(id: 2, text: "b")]
        let mine = [Item(id: 1, text: "a, mine"), Item(id: 2, text: "b"), Item(id: 3, text: "c")]
        let theirs = [Item(id: 9, text: "theirs"), Item(id: 1, text: "a"), Item(id: 2, text: "b, theirs")]
        var list = theirs
        ListChange.apply(ListChange.between(base, mine, key: \.id), to: &list, key: \.id)
        #expect(list.map(\.text) == ["theirs", "a, mine", "b, theirs", "c"])
    }

    @Test("An element added after one another client removed goes last; an update of a removed element is dropped")
    func afterRemoved() {
        var list = [Item(id: 2, text: "b")]
        ListChange.apply(
            [.added(Item(id: 3, text: "c"), after: 1), .updated(Item(id: 7, text: "gone"))],
            to: &list,
            key: \.id
        )
        #expect(list.map(\.id) == [2, 3])
    }

    @Test("A setting changed by one client and another by a second both stay; an entry left empty is dropped")
    func preferencesBySetting() throws {
        let root = URL(filePath: "/projects/sundial/", directoryHint: .isDirectory)
        let empty = ProjectPreferences(root: root)
        var branch = empty
        branch.lastBranchType = "fix"
        var flow = empty
        flow.flow = "writing"
        var entries = try ProjectPreferencesChange(from: empty, to: branch).applied(to: [])
        entries = try ProjectPreferencesChange(from: empty, to: flow).applied(to: entries)
        #expect(entries.count == 1)
        #expect(entries.first?.lastBranchType == "fix")
        #expect(entries.first?.flow == "writing")
        var cleared = try #require(entries.first)
        cleared.flow = nil
        cleared.lastBranchType = nil
        entries = try ProjectPreferencesChange(from: try #require(entries.first), to: cleared).applied(to: entries)
        #expect(entries.isEmpty)
    }
}
