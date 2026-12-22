import DrakkarCore
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("CSV and TSV tables")
struct TableViewTests {
    let harness = Harness()
    let files = FakeProjectFiles()

    private func makeStore() async -> (FilesStore, ProjectStore) {
        let project = await harness.open()
        let store = FilesStore(
            project: project,
            services: FilesServices(files: files, languageServers: { _ in NoLanguageServers() })
        )
        for path in ["orders.csv", "data/stock.TSV", "README.md"] {
            files.put(project.main.path.appending(path: path), "a,b\n1,2\n")
        }
        await store.refresh(project.main.path)
        return (store, project)
    }

    @Test("A CSV or TSV file starts in Preview, cycles as Markdown does and keeps its mode after its tab closes")
    func startsInPreview() async {
        let (store, project) = await makeStore()
        let orders = store.open("orders.csv", in: project.main.path)
        let stock = store.open("data/stock.TSV", in: project.main.path)
        #expect(orders.isTable && orders.hasPreview && stock.isTable)
        #expect(!store.open("README.md", in: project.main.path).isTable)
        #expect(store.markdownMode(of: orders) == .preview)
        #expect(store.markdownMode(of: stock) == .preview)
        store.cycleMarkdownMode(of: orders)
        #expect(store.markdownMode(of: orders) == .editor)
        store.setMarkdownMode(.split, for: orders)
        store.closeTab(orders)
        #expect(store.markdownMode(of: store.open("orders.csv", in: project.main.path)) == .split)
    }

    @Test("A delimiter picked lasts for the file until Detect again, and drops the widths dragged")
    func delimiterChoice() async {
        let (store, project) = await makeStore()
        let orders = store.open("orders.csv", in: project.main.path)
        #expect(store.tableDelimiter(of: orders) == nil)
        store.setColumnWidths([1: 120], for: orders)
        #expect(store.columnWidths(of: orders) == [1: 120])
        store.setTableDelimiter(.semicolon, for: orders)
        #expect(store.tableDelimiter(of: orders) == .semicolon)
        #expect(store.columnWidths(of: orders).isEmpty)
        store.closeTab(orders)
        let reopened = store.open("orders.csv", in: project.main.path)
        #expect(store.tableDelimiter(of: reopened) == .semicolon)
        store.setTableDelimiter(nil, for: reopened)
        #expect(store.tableDelimiter(of: reopened) == nil)
        let readme = store.open("README.md", in: project.main.path)
        store.setTableDelimiter(.tab, for: readme)
        #expect(store.tableDelimiter(of: readme) == nil)
    }

    @Test("The warning goes to each malformed row's line in turn; from Preview it opens Editor, Split stays")
    func malformedRows() async {
        let (store, project) = await makeStore()
        let orders = store.open("orders.csv", in: project.main.path)
        let facts = TableFacts(
            rows: 30,
            columns: 6,
            malformedRows: [8, 15],
            malformedLines: [9, 16],
            delimiter: .comma,
            isDetected: true
        )
        store.tableShowed(facts, in: orders)
        #expect(orders.facts.table == facts)
        store.goToNextMalformedRow(in: orders)
        #expect(store.markdownMode(of: orders) == .editor)
        #expect(orders.reveal?.place == .line(9, column: 0, length: 0))
        store.setMarkdownMode(.split, for: orders)
        store.goToNextMalformedRow(in: orders)
        #expect(store.markdownMode(of: orders) == .split)
        #expect(orders.reveal?.place == .line(16, column: 0, length: 0))
        store.goToNextMalformedRow(in: orders)
        #expect(orders.reveal?.place == .line(9, column: 0, length: 0))
        // Other malformed rows start the round again.
        var fixed = facts
        fixed.malformedLines = [16]
        fixed.malformedRows = [15]
        store.tableShowed(fixed, in: orders)
        store.goToNextMalformedRow(in: orders)
        #expect(orders.reveal?.place == .line(16, column: 0, length: 0))
    }
}
