import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The name of a file of a line typed in the tree, New flow and the height of the fields on Settings › Flows.
extension FlowsPageTests {
    private static func started() async -> (flows: FlowsStore, page: FlowsPageState) {
        let flows = FlowsStore(store: FakeFlowStore([defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.select(.line(plan))
        return (flows, page)
    }

    private static func skillFiles(in flows: FlowsStore) -> [String] {
        flows.flow("default")?.line(plan)?.files.map(\.path) ?? []
    }

    @Test("A taken name stays in its row with the reason; typing takes it off; a free name creates and opens the file")
    func takenNameKeepsTheRow() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: Self.plan, in: "default")
        page.typeFileName("critic-code.md")
        let id = try #require(page.fileNaming?.id)

        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming?.name == "critic-code.md")
        #expect(page.fileNaming?.problem == "the folder already has critic-code.md")
        #expect(page.problem == nil)
        #expect(Self.skillFiles(in: flows) == ["critic-code.md", "critic-intent.md"])

        page.typeFileName("critic-code.md2")
        #expect(page.fileNaming?.problem == nil)
        page.typeFileName("notes.md")
        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming == nil)
        #expect(page.selection == .file(line: Self.plan, path: "notes.md"))
        #expect(page.tab == "notes.md")
        #expect(Self.skillFiles(in: flows).contains("notes.md"))
    }

    @Test("A rename to a taken name stays in its row too, the file where it was")
    func takenNameOnRename() async throws {
        let (flows, page) = await Self.started()
        page.select(.file(line: Self.plan, path: "critic-intent.md"))
        page.startFileNaming(line: Self.plan, in: "default", path: "critic-intent.md")
        #expect(page.fileNaming?.name == "critic-intent.md")
        page.typeFileName("critic-code.md")
        let id = try #require(page.fileNaming?.id)

        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming?.problem == "the folder already has critic-code.md")
        #expect(page.tab == "critic-intent.md")

        page.typeFileName("intent.md")
        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming == nil)
        #expect(page.selection == .file(line: Self.plan, path: "intent.md"))
        #expect(page.tab == "intent.md")
        #expect(Self.skillFiles(in: flows) == ["critic-code.md", "intent.md"])
    }

    @Test("The field passes its text again as it ends editing: the reason stays until the text changes")
    func sameTextKeepsTheReason() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: Self.plan, in: "default")
        page.typeFileName("critic-code.md")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        page.typeFileName("critic-code.md")
        #expect(page.fileNaming?.problem == "the folder already has critic-code.md")
    }

    @Test("A name in a folder is typed from it: the file goes there and opens, its folders showing, a climb is refused")
    func nameInFolder() async throws {
        let (flows, page) = await Self.started()
        let id = "folder/skills/plan/notes/deep"
        let flow = try #require(flows.flow("default"))
        let planLine = try #require(flow.line(Self.plan))
        let skillNode = FlowTreeNode(item: .line(planLine), selection: .line(Self.plan), name: "", when: "")
        func node(_ path: String) -> FlowTreeNode {
            FlowTreeNode(item: .folder(planLine, path: path), selection: nil, name: "", when: "")
        }
        #expect(node("notes/deep").id == id)
        page.toggle(node("notes/deep"), in: "default")
        page.toggle(node("notes"), in: "default")

        // It opens in sight: the skill's rows and each folder on the way.
        page.select(.line(Self.keepClean))
        page.startFileNaming(line: Self.plan, in: "default", folder: "notes/deep")
        #expect(page.fileNaming?.folder == "notes/deep")
        #expect(page.isExpanded(skillNode, in: "default"))
        #expect(page.isExpanded(node("notes/deep"), in: "default"))
        #expect(page.isExpanded(node("notes"), in: "default"))

        page.typeFileName("../../../x")
        let refused = try #require(page.fileNaming?.id)
        try await page.applyFileName(refused, in: "default", flows: flows)
        #expect(page.fileNaming?.problem == "“notes/deep/../../../x” cannot be a file of this folder")
        #expect(page.selection == .line(Self.keepClean))

        page.typeFileName("a.md")
        try await page.applyFileName(refused, in: "default", flows: flows)
        #expect(Self.skillFiles(in: flows).contains("notes/deep/a.md"))
        // The menu of a folder selects nothing, and the new file still opens.
        #expect(page.selection == .file(line: Self.plan, path: "notes/deep/a.md"))

        // Typed from the root into a folder collapsed since.
        page.toggle(node("notes"), in: "default")
        page.startFileNaming(line: Self.plan, in: "default")
        #expect(!page.isExpanded(node("notes"), in: "default"))
        page.typeFileName("notes/b.md")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        #expect(page.isExpanded(node("notes"), in: "default"))

        // A rename types from the file's folder and shows the short name.
        page.startFileNaming(line: Self.plan, in: "default", path: "notes/b.md")
        #expect(page.fileNaming?.folder == "notes")
        #expect(page.fileNaming?.name == "b.md")
        #expect(page.fileNaming?.typedPath == "notes/b.md")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        #expect(page.fileNaming == nil)
        #expect(Self.skillFiles(in: flows).contains("notes/b.md"))
    }

    @Test("Something else picked while a name is typed stays: the new file is made and does not open")
    func pickedSinceStays() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: Self.plan, in: "default")
        page.typeFileName("notes.md")
        let id = try #require(page.fileNaming?.id)
        page.select(.line(Self.keepClean))
        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(Self.skillFiles(in: flows).contains("notes.md"))
        #expect(page.selection == .line(Self.keepClean))
    }

    @Test("An empty or unchanged name, or Esc, closes the name and writes nothing; only the naming applied counts")
    func nothingToName() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: Self.plan, in: "default")
        page.typeFileName("   ")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        #expect(page.fileNaming == nil)

        page.startFileNaming(line: Self.plan, in: "default", path: "critic-code.md")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        #expect(page.fileNaming == nil)

        page.startFileNaming(line: Self.plan, in: "default")
        page.typeFileName("notes.md")
        page.cancelFileNaming()
        #expect(page.fileNaming == nil)

        page.startFileNaming(line: Self.plan, in: "default")
        let old = try #require(page.fileNaming?.id)
        page.startFileNaming(line: Self.plan, in: "default")
        try await page.applyFileName(old, in: "default", flows: flows)
        #expect(page.fileNaming != nil)
        #expect(Self.skillFiles(in: flows) == ["critic-code.md", "critic-intent.md"])
    }

    @Test("A name refused once something else is picked closes and says why on the line")
    func refusedAfterLeaving() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: Self.plan, in: "default")
        page.typeFileName("critic-code.md")
        let id = try #require(page.fileNaming?.id)
        page.select(.line(Self.keepClean))

        await #expect(throws: FlowStoreError.fileTaken("critic-code.md")) {
            try await page.applyFileName(id, in: "default", flows: flows)
        }
        #expect(page.fileNaming == nil)
    }

    @Test("New flow asks nothing: it is created under an unused name and shown")
    func newFlowWithoutDialog() async throws {
        let (flows, page) = await Self.started()
        try await page.createFlow(flows: flows)
        let first = try #require(flows.flows.first { $0.name == "New flow" })
        #expect(page.pendingDialog == nil)
        #expect(page.flow == first.slug)

        try await page.createFlow(flows: flows)
        let second = try #require(flows.flows.first { $0.name == "New flow 2" })
        #expect(page.pendingDialog == nil)
        #expect(page.flow == second.slug)
    }

    @Test("The height of the fields holds for every line and flow of the window until it is reset")
    func fieldsHeight() async throws {
        let (flows, page) = await Self.started()
        #expect(page.fieldsHeight == nil)
        page.fieldsHeight = 120

        page.select(.line(Self.keepClean))
        #expect(page.fieldsHeight == 120)
        page.show(.line("x"), in: "other")
        #expect(page.fieldsHeight == 120)
        try await page.createFlow(flows: flows)
        #expect(page.fieldsHeight == 120)

        // Another window's page keeps its own.
        #expect(FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect).fieldsHeight == nil)

        page.fieldsHeight = nil
        page.select(.line(Self.plan))
        #expect(page.fieldsHeight == nil)
    }
}
