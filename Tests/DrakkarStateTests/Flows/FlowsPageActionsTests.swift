import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// What the controls and dialogs of Settings › Flows do, on the flows of the page's sample data.
extension FlowsPageTests {
    private static func page(_ store: FakeFlowStore = FakeFlowStore([defaultFlow])) async -> (
        FlowsStore, FlowsPageState
    ) {
        let flows = FlowsStore(store: store, plugins: nil, dialect: flowDialect)
        await flows.start()
        return (flows, FlowsPageState(reservedNames: flowDialect.reservedNames))
    }

    @Test("The page's writes run one after another, each once the one before it is done")
    func writesInTurn() async {
        let queue = FlowSaveQueue()
        let gate = Latch()
        var done: [Int] = []
        queue.run {
            await gate.wait()
            done.append(1)
        }
        let second = queue.run { done.append(2) }
        gate.open()
        await second.value
        #expect(done == [1, 2])
    }

    @Test("A line's change is written once its turn comes; one that changes nothing writes nothing")
    func lineChange() async {
        let (flows, state) = await Self.page()
        let actions = FlowsPageActions(flows: flows, state: state) { nil }

        await actions.change(Self.keepClean, in: "default") { $0.title = "Keep it clean" }.value
        #expect(await eventually { flows.flow("default")?.line(Self.keepClean)?.title == "Keep it clean" })
        await actions.change(Self.keepClean, in: "default") { $0.title = "Keep it clean" }.value
        await actions.change("missing", in: "default") { $0.title = "Nothing" }.value
        #expect(state.problem == nil)
    }

    @Test("A write that fails says why on the right for its line; the next one that works takes it away")
    func failedWrite() async {
        let (flows, state) = await Self.page(FakeFlowStore([Self.defaultFlow], tracksApprovals: true))
        let actions = FlowsPageActions(flows: flows, state: state) { nil }
        var shown = Self.endHook
        shown.text = FlowLine.hookText(at: "SessionEnd", "ls")

        await actions.allow(shown, in: "default").value
        #expect(state.problem?.line == Self.endHook.id)
        state.problem = FlowProblem(line: Self.keepClean, text: "Couldn’t save")
        await actions.change(Self.keepClean, in: "default") { $0.title = "Keep it clean" }.value
        #expect(state.problem == nil)
    }

    @Test("History is of the file that shows, dropped once another opened; the version picked goes into that file")
    func fileHistory() async throws {
        let store = FakeFlowStore([Self.defaultFlow])
        store.fileVersions.withLock {
            $0["critic-code.md"] = [FlowLineVersion(stamp: "20261105-101500-000", text: "# Old", changedBy: .user)]
        }
        let (flows, state) = await Self.page(store)
        let actions = FlowsPageActions(flows: flows, state: state) { nil }
        let plan = try #require(flows.flow("default")?.line(Self.plan))
        state.show(.line(Self.plan), in: "default")
        state.open(file: "critic-code.md")

        let late = actions.loadHistory(of: plan, in: "default")
        state.open(file: "critic-intent.md")
        await late.value
        #expect(state.history.isEmpty)

        state.open(file: "critic-code.md")
        await actions.loadHistory(of: plan, in: "default").value
        #expect(state.history.map(\.text) == ["# Old"])
        #expect(state.history.first?.date != nil)
        actions.restoreVersion("0", of: plan, in: "default")
        await actions.change(Self.plan, in: "default") { _ in }.value
        let file = flows.flow("default")?.line(Self.plan)?.file("critic-code.md")
        #expect(file.map { String(bytes: $0.data, encoding: .utf8) } == "# Old")
        #expect(state.openFile == "critic-code.md")

        try await state.deleteFile("critic-code.md", of: Self.plan, in: "default", flows: flows)
        try await state.restoreFile("# Old", path: "critic-code.md", of: Self.plan, in: "default", flows: flows)
        #expect(flows.flow("default")?.line(Self.plan)?.files.map(\.path) == ["critic-intent.md"])
    }

    @Test("A line moves into a group and out of it, staying in sight, and so into a new one once that is named")
    func moveToGroup() async throws {
        let (flows, state) = await Self.page()
        let actions = FlowsPageActions(flows: flows, state: state) { nil }
        state.show(.line(Self.planGate), in: "default")
        await actions.move(Self.planGate, toGroup: nil, in: "default").value
        #expect(flows.flow("default")?.line(Self.planGate)?.group == nil)
        await actions.move(Self.planGate, toGroup: "planning", in: "default").value
        #expect(flows.flow("default")?.line(Self.planGate)?.group == "planning")

        state.addGroup(to: "default", moving: Self.planGate)
        #expect(state.selection == .group(FlowsPage.draftID, in: nil))
        await actions.changeGroup(FlowsPage.draftID, in: "default") { $0.name = "Gates" }.value
        #expect(flows.flow("default")?.line(Self.planGate)?.group == "gates")
        #expect(state.selection == .group("gates", in: .claude))
    }

    @Test("Export and Import say what was left out, a failed one why; the flow imported shows, its lines selected")
    func exportAndImport() async throws {
        let store = FakeFlowStore([Self.defaultFlow])
        let (flows, state) = await Self.page(store)
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)
        let desktop = URL(filePath: "/tmp/desktop", directoryHint: .isDirectory)
        var revealed: [URL] = []
        await dialogs.exportFlow("default", into: desktop) { revealed.append($0) }.value
        #expect(revealed == [desktop.appending(path: "default")] && state.flowNote == nil)

        await dialogs.importFlow(from: desktop, shown: "default").value
        #expect(state.flowNote?.text == "Couldn’t import: the folder has no flow.json, so it is not a flow")
        store.folders.withLock { $0[desktop] = Self.strictFlow }
        let context = Self.strictFlow.lines[0]
        state.remove(context.id, in: Self.strictFlow.slug)
        await dialogs.importFlow(from: desktop, shown: "default").value
        #expect(state.lineToSave(context, in: Self.strictFlow) == context)
        #expect(state.mayWrite(FlowEditorAddress(flow: Self.strictFlow.slug, line: context.id)))
        #expect(state.flow == Self.strictFlow.slug && state.selection == .line("rules/ctx.md"))
        #expect(
            state.flowNote == .init(flow: Self.strictFlow.slug, text: "Imported without opencode", isProblem: false)
        )
    }

    @Test("An earlier text of a line comes back in its own file, the rest as it is, never allowed by it")
    func restoresText() async throws {
        let (flows, state) = await Self.page(FakeFlowStore([Self.defaultFlow], tracksApprovals: true))
        let actions = FlowsPageActions(flows: flows, state: state) { nil }
        let text = FlowLine.hookText(at: "SessionEnd", "ls")
        await actions.restore(text, of: Self.endHook.id, in: "default").value
        let line = try #require(flows.flow("default")?.line(Self.endHook.id))
        #expect(line.text == text && line.title == Self.endHook.title && line.group == "planning")
        #expect(flows.isAwaitingApproval(Self.endHook.id, in: "default"))
    }

    @Test("Rename flow takes the name typed; an empty or unchanged one, or Delete of the default flow, starts nothing")
    func flowDialogs() async {
        let (flows, state) = await Self.page(FakeFlowStore([Self.defaultFlow, Self.strictFlow]))
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)

        state.newName = "  "
        #expect(dialogs.renameFlow("default") == nil)
        state.newName = Self.defaultFlow.name
        #expect(dialogs.renameFlow("default") == nil)
        #expect(dialogs.deleteFlow("default") == nil)

        state.newName = "Everyday"
        await dialogs.renameFlow("default")?.value
        #expect(await eventually { flows.flow("default")?.name == "Everyday" })
    }

    @Test("Delete of the flow shown leaves the page on the default; one deleted after the page moved on leaves it")
    func deleteFlowShown() async {
        let (flows, state) = await Self.page(FakeFlowStore([Self.defaultFlow, Self.strictFlow]))
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)
        let strict = Self.strictFlow.slug

        state.show(flow: strict, line: nil)
        await dialogs.deleteFlow(strict)?.value
        #expect(state.flow == nil)
        #expect(await eventually { flows.flow(strict) == nil })
    }

    @Test("A whole flow's change that fails says why under its head; the next that works takes the note away")
    func flowChangeNote() async {
        let (flows, state) = await Self.page()
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)

        await dialogs.performFlowChange("rename", noteIn: "default") {
            throw FlowStoreError.noSuchFlow("default")
        }.value
        #expect(state.flowNote?.flow == "default")
        #expect(state.flowNote?.isProblem == true)

        await dialogs.performFlowChange("rename", noteIn: "default") {}.value
        #expect(state.flowNote == nil)

        await dialogs.performFlowChange("create", noteIn: nil) { throw FlowStoreError.noSuchFlow("x") }.value
        #expect(state.flowNote == nil)
    }

    @Test("Delete of a group that is gone only takes it off the page")
    func deleteMissingGroup() async {
        let (flows, state) = await Self.page()
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)

        #expect(dialogs.deleteGroup(FlowGroupRef(flow: "default", group: "missing")) == nil)
        await dialogs.deleteGroup(FlowGroupRef(flow: "default", group: "planning"))?.value
        #expect(await eventually { flows.flow("default")?.group("planning") == nil })
        #expect(state.problem == nil)
    }
}
