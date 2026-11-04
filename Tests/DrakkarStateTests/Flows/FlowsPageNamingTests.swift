import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The name of a skill's file typed in its tab, New flow and the height of the fields on Settings › Flows.
extension FlowsPageTests {
    private static func started() async -> (flows: FlowsStore, page: FlowsPageState) {
        let flows = FlowsStore(store: FakeFlowStore([defaultFlow]), plugins: nil, dialect: flowDialect)
        await flows.start()
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames)
        page.select(.line("plan"))
        return (flows, page)
    }

    private static func skillFiles(in flows: FlowsStore) -> [String] {
        guard case .skill(let skill) = flows.flow("default")?.line("plan")?.kind else { return [] }
        return skill.files.map(\.path)
    }

    @Test("A taken name keeps the new file's tab open with the reason; typing takes it off; a free name creates it")
    func takenNameKeepsTheTab() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: "plan")
        page.typeFileName("critic-code.md")
        let id = try #require(page.fileNaming?.id)

        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming?.name == "critic-code.md")
        #expect(page.fileNaming?.problem == "the skill already has critic-code.md")
        #expect(page.problem == nil)
        #expect(Self.skillFiles(in: flows) == ["critic-code.md", "critic-intent.md"])

        page.typeFileName("critic-code.md2")
        #expect(page.fileNaming?.problem == nil)
        page.typeFileName("notes.md")
        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming == nil)
        #expect(page.tab == "notes.md")
        #expect(Self.skillFiles(in: flows).contains("notes.md"))
    }

    @Test("A rename to a taken name keeps the tab open too, the file where it was")
    func takenNameOnRename() async throws {
        let (flows, page) = await Self.started()
        page.select(.file(line: "plan", path: "critic-intent.md"))
        page.startFileNaming(line: "plan", path: "critic-intent.md")
        #expect(page.fileNaming?.name == "critic-intent.md")
        page.typeFileName("critic-code.md")
        let id = try #require(page.fileNaming?.id)

        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming?.problem == "the skill already has critic-code.md")
        #expect(page.tab == "critic-intent.md")

        page.typeFileName("intent.md")
        try await page.applyFileName(id, in: "default", flows: flows)
        #expect(page.fileNaming == nil)
        #expect(page.tab == "intent.md")
        #expect(Self.skillFiles(in: flows) == ["critic-code.md", "intent.md"])
    }

    @Test("An empty or unchanged name, or Esc, closes the tab and writes nothing; only the naming applied counts")
    func nothingToName() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: "plan")
        page.typeFileName("   ")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        #expect(page.fileNaming == nil)

        page.startFileNaming(line: "plan", path: "critic-code.md")
        try await page.applyFileName(try #require(page.fileNaming?.id), in: "default", flows: flows)
        #expect(page.fileNaming == nil)

        page.startFileNaming(line: "plan")
        page.typeFileName("notes.md")
        page.cancelFileNaming()
        #expect(page.fileNaming == nil)

        page.startFileNaming(line: "plan")
        let old = try #require(page.fileNaming?.id)
        page.startFileNaming(line: "plan")
        try await page.applyFileName(old, in: "default", flows: flows)
        #expect(page.fileNaming != nil)
        #expect(Self.skillFiles(in: flows) == ["critic-code.md", "critic-intent.md"])
    }

    @Test("A name refused once its skill is no longer selected closes the tab and says why on the line")
    func refusedAfterLeaving() async throws {
        let (flows, page) = await Self.started()
        page.startFileNaming(line: "plan")
        page.typeFileName("critic-code.md")
        let id = try #require(page.fileNaming?.id)
        page.select(.line("keep-clean"))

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

        page.select(.line("keep-clean"))
        #expect(page.fieldsHeight == 120)
        page.show(.line("x"), in: "other")
        #expect(page.fieldsHeight == 120)
        try await page.createFlow(flows: flows)
        #expect(page.fieldsHeight == 120)

        // Another window's page keeps its own.
        #expect(FlowsPageState(reservedNames: flowDialect.reservedNames).fieldsHeight == nil)

        page.fieldsHeight = nil
        page.select(.line("plan"))
        #expect(page.fieldsHeight == nil)
    }
}
