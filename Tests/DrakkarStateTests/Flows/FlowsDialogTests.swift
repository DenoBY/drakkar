import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Settings › Flows dialogs")
@MainActor
struct FlowsDialogTests {
    private static let stage = FlowPluginStage(
        id: ".stage-1",
        slug: "team",
        source: .git("owner/team"),
        contents: FlowPluginContents(
            name: "team-conventions",
            hooks: [FlowPluginHook(event: "PostToolUse", matcher: "Edit|Write", handler: "./bin/format")],
            programs: ["bin/format"]
        ),
        allowKey: "key"
    )

    @Test("One dialog at a time: Allow, Delete flow, Delete set, Rename, Import from git")
    func order() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        #expect(page.pendingDialog == nil)
        page.gitImportFlow = "work"
        page.renamingFlow = "work"
        page.deletingSet = FlowSetRef(flow: "work", set: "planning")
        page.deletingFlow = "old"
        let question = FlowPluginQuestion(flow: "work", stage: Self.stage)
        page.ask(question)

        #expect(page.pendingDialog == .allow(question))
        page.close(.allow(question))
        #expect(page.pendingDialog == .deleteFlow("old"))
        page.close(.deleteFlow("old"))
        #expect(page.pendingDialog == .deleteSet(FlowSetRef(flow: "work", set: "planning")))
        page.close(.deleteSet(FlowSetRef(flow: "work", set: "planning")))
        #expect(page.pendingDialog == .rename("work"))
        page.close(.rename("work"))
        #expect(page.pendingDialog == .gitImport("work"))
        page.close(.gitImport("work"))
        #expect(page.pendingDialog == nil)
    }

    @Test("An Allow question that arrives while Rename is open comes next, after Rename")
    func questionDuringRename() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.renamingFlow = "work"
        let shown = page.pendingDialog
        #expect(shown == .rename("work"))
        let question = FlowPluginQuestion(flow: "work", stage: Self.stage)
        page.ask(question)
        page.close(.rename("work"))
        #expect(page.renamingFlow == nil)
        #expect(page.pendingDialog == .allow(question))
    }

    @Test("A second Allow question waits behind the first instead of replacing it")
    func questionsQueue() {
        let page = FlowsPageState(reservedNames: flowDialect.reservedNames, dialect: flowDialect)
        page.renamingFlow = "work"
        var second = Self.stage
        second.id = ".stage-2"
        let first = FlowPluginQuestion(flow: "work", stage: Self.stage)
        let next = FlowPluginQuestion(flow: "other", stage: second)
        page.ask(first)
        page.ask(next)
        page.ask(first)
        #expect(page.pendingDialog == .allow(first))
        page.close(.allow(first))
        #expect(page.pendingDialog == .allow(next))
        page.close(.allow(next))
        #expect(page.pendingDialog == .rename("work"))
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

    @Test("The Allow question shows what runs apart from what allowing means")
    func questionText() {
        let question = FlowPluginQuestion(flow: "work", stage: Self.stage)
        #expect(question.title == "Allow team-conventions to run on this Mac?")
        #expect(question.runs == "Hook PostToolUse (Edit|Write): ./bin/format\nbin/format")
        #expect(
            question.note(dialect: flowDialect).hasPrefix("Claude Code runs these in every project with this flow. ")
        )
        #expect(question.note(dialect: flowDialect).hasSuffix("Drakkar asks again when an update changes them."))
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
