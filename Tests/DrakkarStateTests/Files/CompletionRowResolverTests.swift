import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Testing

@testable import DrakkarState

/// A server that answers `completionItem/resolve` only when the test says so.
private final class HeldServer {
    private(set) var asked: [String] = []
    private var waiting: [String: CheckedContinuation<CompletionItem, Never>] = [:]

    func ask(_ item: CompletionItem) async -> CompletionItem {
        asked.append(item.label)
        return await withCheckedContinuation { waiting[item.label] = $0 }
    }

    func answer(_ label: String, with detail: String) throws {
        let item = try #require(CompletionItem(json: ["label": .string(label)]))
        try hand(label, item.merging(resolved: ["detail": .string(detail)]))
    }

    func fail(_ label: String) throws {
        try hand(label, try #require(CompletionItem(json: ["label": .string(label)])))
    }

    private func hand(_ label: String, _ item: CompletionItem) throws {
        let continuation = waiting.removeValue(forKey: label)
        try #require(continuation != nil)
        continuation?.resume(returning: item)
    }
}

struct CompletionRowResolverTests {
    private final class Harness {
        let server = HeldServer()
        private(set) var shown: [String: String] = [:]
        private(set) var answers = 0
        private(set) lazy var resolver = CompletionRowResolver(
            pause: .zero,
            ask: { [server] item in await server.ask(item) },
            onAnswer: { [weak self] _, item in
                self?.shown[item.label] = item.detail
                self?.answers += 1
            }
        )
    }

    private func item(_ label: String) throws -> CompletionItem {
        try #require(CompletionItem(json: ["label": .string(label)]))
    }

    /// Gives a dropped answer or a request that must not come the time to show up, where no later event follows.
    private func pause() async throws {
        try await Task.sleep(for: .milliseconds(20))
    }

    private func asked(_ harness: Harness, count: Int) async {
        #expect(await eventually { harness.server.asked.count == count })
    }

    @Test("The selected row is asked about and its answer is shown")
    func selectedRow() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        try harness.server.answer("one", with: "one's detail")
        #expect(await eventually { harness.answers == 1 })
        #expect(harness.shown["one"] == "one's detail")
    }

    @Test("The answer for a row the selection left is dropped")
    func leftRow() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        harness.resolver.select(row: 1, item: try item("two"))
        await asked(harness, count: 2)
        try harness.server.answer("one", with: "late")
        try harness.server.answer("two", with: "two's detail")
        #expect(await eventually { harness.answers == 1 })
        #expect(harness.shown == ["two": "two's detail"])
    }

    @Test("The answer for a closed list is dropped")
    func closedList() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        harness.resolver.reset()
        try harness.server.answer("one", with: "late")
        try await pause()
        #expect(harness.answers == 0)
    }

    @Test("A new list's row at the same index does not take the old list's answer")
    func newListAtSameIndex() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("old"))
        await asked(harness, count: 1)
        harness.resolver.reset()
        harness.resolver.select(row: 0, item: try item("new"))
        await asked(harness, count: 2)
        try harness.server.answer("old", with: "late")
        try harness.server.answer("new", with: "new's detail")
        #expect(await eventually { harness.answers == 1 })
        #expect(harness.shown == ["new": "new's detail"])
    }

    @Test("A row already answered is not asked about again")
    func answeredRow() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        try harness.server.answer("one", with: "one's detail")
        #expect(await eventually { harness.answers == 1 })
        harness.resolver.select(row: 1, item: try item("two"))
        await asked(harness, count: 2)
        // The row as the list holds it before the answer lands: only the row's index marks it as asked.
        harness.resolver.select(row: 0, item: try item("one"))
        try await pause()
        #expect(harness.server.asked == ["one", "two"])
    }

    @Test("Selecting the row whose answer is on its way asks nothing more")
    func rowOnItsWay() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        harness.resolver.select(row: 0, item: try item("one"))
        try await pause()
        #expect(harness.server.asked == ["one"])
        try harness.server.answer("one", with: "one's detail")
        #expect(await eventually { harness.answers == 1 })
        #expect(harness.shown["one"] == "one's detail")
    }

    @Test("A row left before its answer is asked about again: that answer was dropped")
    func rowLeftAndBack() async throws {
        let harness = Harness()
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        harness.resolver.select(row: 1, item: try item("two"))
        await asked(harness, count: 2)
        try harness.server.answer("one", with: "late")
        harness.resolver.select(row: 0, item: try item("one"))
        await asked(harness, count: 3)
        try harness.server.answer("one", with: "one's detail")
        #expect(await eventually { harness.answers == 1 })
        #expect(harness.shown["one"] == "one's detail")
    }

    @Test("A failed answer is not asked for again on selection, and inserting tries once more")
    func failedAnswer() async throws {
        let harness = Harness()
        let one = try item("one")
        harness.resolver.select(row: 0, item: one)
        await asked(harness, count: 1)
        try harness.server.fail("one")
        #expect(await eventually { harness.answers == 1 })
        harness.resolver.select(row: 1, item: try item("two"))
        await asked(harness, count: 2)
        harness.resolver.select(row: 0, item: one)
        try await pause()
        #expect(harness.server.asked == ["one", "two"])
        let inserting = harness.resolver.itemForInsertion(row: 0, item: one)
        await asked(harness, count: 3)
        try harness.server.answer("one", with: "second try")
        #expect(await inserting.value.isResolved)
    }

    @Test("A row with a detail from the first answer is not asked about")
    func detailFromFirstAnswer() async throws {
        let harness = Harness()
        let item = try #require(CompletionItem(json: ["label": "one", "detail": "known"]))
        harness.resolver.select(row: 0, item: item)
        try await pause()
        #expect(harness.server.asked.isEmpty)
    }

    @Test("Inserting a resolved row sends nothing")
    func insertResolved() async throws {
        let harness = Harness()
        let resolved = try item("one").merging(resolved: ["detail": "known"])
        let inserted = await harness.resolver.itemForInsertion(row: 0, item: resolved).value
        #expect(inserted.detail == "known")
        #expect(harness.server.asked.isEmpty)
    }

    @Test("Inserting a row that carries its edits sends nothing")
    func insertWithEdits() async throws {
        let harness = Harness()
        let edit: JSONValue = [
            "range": ["start": ["line": 0, "character": 0], "end": ["line": 0, "character": 0]],
            "newText": "import os\n",
        ]
        let item = try #require(CompletionItem(json: ["label": "one", "additionalTextEdits": [edit]]))
        let inserted = await harness.resolver.itemForInsertion(row: 0, item: item).value
        #expect(inserted.additionalTextEdits.count == 1)
        #expect(harness.server.asked.isEmpty)
    }

    @Test("Inserting a row not asked about yet asks for its edits")
    func insertUnresolved() async throws {
        let harness = Harness()
        let inserting = harness.resolver.itemForInsertion(row: 0, item: try item("one"))
        await asked(harness, count: 1)
        try harness.server.answer("one", with: "one's detail")
        #expect(await inserting.value.isResolved)
    }

    @Test("Inserting the row whose answer is on its way waits for it, even after the list closes")
    func insertRowOnItsWay() async throws {
        let harness = Harness()
        let one = try item("one")
        harness.resolver.select(row: 0, item: one)
        await asked(harness, count: 1)
        let inserting = harness.resolver.itemForInsertion(row: 0, item: one)
        harness.resolver.reset()
        try harness.server.answer("one", with: "one's detail")
        let inserted = await inserting.value
        #expect(inserted.detail == "one's detail")
        #expect(harness.server.asked == ["one"])
        try await pause()
        #expect(harness.answers == 0)
    }
}
