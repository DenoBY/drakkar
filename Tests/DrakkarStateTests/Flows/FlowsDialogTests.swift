import DrakkarModel
import Testing

@testable import DrakkarState

@Suite("Settings › Flows dialogs")
@MainActor
struct FlowsDialogTests {
    @Test("One dialog at a time: Delete flow, Delete set, Rename")
    func order() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        #expect(page.pendingDialog == nil)
        page.renamingFlow = "work"
        page.deletingSet = FlowSetRef(flow: "work", set: "planning")
        page.deletingFlow = "old"

        #expect(page.pendingDialog == .deleteFlow("old"))
        page.close(.deleteFlow("old"))
        #expect(page.pendingDialog == .deleteSet(FlowSetRef(flow: "work", set: "planning")))
        page.close(.deleteSet(FlowSetRef(flow: "work", set: "planning")))
        #expect(page.pendingDialog == .rename("work"))
        page.close(.rename("work"))
        #expect(page.pendingDialog == nil)
    }

    @Test("Closing a dialog leaves one of its kind asked for another flow since")
    func closeOnlyItsOwn() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.deletingSet = FlowSetRef(flow: "work", set: "planning")
        page.close(.deleteSet(FlowSetRef(flow: "other", set: "planning")))
        #expect(page.deletingSet?.flow == "work")
        page.close(.rename("work"))
        #expect(page.pendingDialog == .deleteSet(FlowSetRef(flow: "work", set: "planning")))
    }

    @Test("Delete set keeps the flow it was asked in when the page shows another flow")
    func deleteSetKeepsFlow() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.flow = "work"
        page.deletingSet = FlowSetRef(flow: "work", set: "planning")
        page.show(flow: "other", line: nil)
        #expect(page.pendingDialog == .deleteSet(FlowSetRef(flow: "work", set: "planning")))
    }
}
