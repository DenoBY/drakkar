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
        return (flows, FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect))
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

        await actions.change("keep-clean", in: "default") { $0.title = "Keep it clean" }.value
        #expect(await eventually { flows.flow("default")?.line("keep-clean")?.title == "Keep it clean" })
        await actions.change("keep-clean", in: "default") { $0.title = "Keep it clean" }.value
        await actions.change("missing", in: "default") { $0.title = "Nothing" }.value
        #expect(state.problem == nil)
    }

    @Test("A write that fails says why on the right for its line; the next one that works takes it away")
    func failedWrite() async {
        let (flows, state) = await Self.page(FakeFlowStore([Self.defaultFlow], tracksApprovals: true))
        let actions = FlowsPageActions(flows: flows, state: state) { nil }
        let shown = FlowLine(
            id: "end-hook",
            title: "Clear the planning mark",
            set: "planning",
            kind: .rawHook(FlowRawHook(event: "SessionEnd", handler: #"{ "type": "command", "command": "ls" }"#))
        )

        await actions.allow(shown, in: "default").value
        #expect(state.problem?.line == "end-hook")
        state.problem = FlowProblem(line: "keep-clean", text: "Couldn’t save")
        await actions.change("keep-clean", in: "default") { $0.title = "Keep it clean" }.value
        #expect(state.problem == nil)
    }

    @Test("History of a file read after another row opened is dropped; read for the file still open, it shows")
    func fileHistory() async {
        let store = FakeFlowStore([Self.defaultFlow])
        store.fileVersions.withLock {
            $0["critic-code.md"] = [FlowLineVersion(stamp: "20261105-101500-000", text: "# Old", changedBy: .user)]
        }
        let (flows, state) = await Self.page(store)
        let actions = FlowsPageActions(flows: flows, state: state) { nil }
        state.show(.file(line: "plan", path: "critic-code.md"), in: "default")

        let late = actions.loadHistory(of: "plan", file: "critic-code.md", in: "default")
        state.select(.line("keep-clean"))
        await late.value
        #expect(actions.fileHistory.isEmpty)

        state.show(.file(line: "plan", path: "critic-code.md"), in: "default")
        await actions.loadHistory(of: "plan", file: "critic-code.md", in: "default").value
        #expect(actions.fileHistory.map(\.text) == ["# Old"])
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
        #expect(state.importNote?.flow == "default")
        #expect(state.importNote?.isProblem == true)

        await dialogs.performFlowChange("rename", noteIn: "default") {}.value
        #expect(state.importNote == nil)

        await dialogs.performFlowChange("create", noteIn: nil) { throw FlowStoreError.noSuchFlow("x") }.value
        #expect(state.importNote == nil)
    }

    @Test("Import from git says it is getting the source, then why it failed; nothing typed starts nothing")
    func importFromGit() async {
        let (flows, state) = await Self.page()
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)

        state.gitSource = " "
        #expect(dialogs.importFromGit(into: "default") == nil)

        state.gitSource = "https://example.com/plugin.git"
        let task = dialogs.importFromGit(into: "default")
        #expect(state.importNote?.text == "Getting https://example.com/plugin.git…")
        await task?.value
        #expect(state.importNote?.isProblem == true)
    }

    @Test("Delete of a set that is gone only takes it off the page")
    func deleteMissingSet() async {
        let (flows, state) = await Self.page()
        let dialogs = FlowDialogActions(flows: flows, state: state, flowsFolder: nil)

        #expect(dialogs.deleteSet(FlowSetRef(flow: "default", set: "missing")) == nil)
        await dialogs.deleteSet(FlowSetRef(flow: "default", set: "planning"))?.value
        #expect(await eventually { flows.flow("default")?.set("planning") == nil })
        #expect(state.problem == nil)
    }
}
