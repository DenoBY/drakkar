import AppKit
import DrakkarModel
import Testing

@testable import DrakkarState
@testable import DrakkarUI

@MainActor
@Suite("The key that confirms a dialog, and the key its hint names")
struct DialogConfirmKeyTests {
    private static let returnKey: UInt16 = 36

    private func window() -> NSWindow {
        let window = OffscreenWindow(size: NSSize(width: 900, height: 700), styleMask: [.titled, .resizable])
        return window
    }

    private func press(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\r",
                charactersIgnoringModifiers: "\r",
                isARepeat: false,
                keyCode: Self.returnKey
            )
        )
    }

    /// How many times ↵ and then ⌘↵, as the window delivers them, ran the dialog's default action.
    private func confirmations(of dialog: DialogView, in window: NSWindow) throws -> (plain: Int, command: Int) {
        var runs = 0
        dialog.onDefault = { runs += 1 }
        dialog.show(in: window)
        defer { dialog.close() }
        dialog.keyDown(with: try press([]))
        let plain = runs
        if !dialog.performKeyEquivalent(with: try press(.command)) { dialog.keyDown(with: try press(.command)) }
        return (plain, runs - plain)
    }

    @Test("The hint names ↵ or ⌘↵ as requiresCommandForDefault says, also after it changes")
    func hintFollowsFlag() {
        let dialog = DialogView(
            title: "Apply",
            width: 400,
            body: TextDialogBody([]),
            hint: [.confirm("apply"), .cancel, .note("last 3 lines")],
            buttons: []
        )
        #expect(dialog.hintText == "↵ apply · Esc cancel · last 3 lines")
        dialog.requiresCommandForDefault = true
        #expect(dialog.hintText == "⌘↵ apply · Esc cancel · last 3 lines")
        dialog.setFooter(hint: [.confirm("merge…"), .close], buttons: [])
        #expect(dialog.hintText == "⌘↵ merge… · Esc close")
    }

    @Test("Delete of a workspace confirms on ⌘↵ only, as its hint says")
    func deleteDialog() throws {
        let window = window()
        let dialog = DeleteDialog.card(title: "Delete workspace", accessory: nil, body: TextDialogBody([]), buttons: [])
        #expect(dialog.requiresCommandForDefault)
        #expect(dialog.hintText == "⌘↵ delete · Esc cancel")
        let runs = try confirmations(of: dialog, in: window)
        #expect(runs.plain == 0)
        #expect(runs.command == 1)
    }

    @Test("Delete of clean agent worktrees confirms on ⌘↵ only, as its hint says")
    func cleanCopiesDialog() throws {
        let window = window()
        let dialog = CleanCopiesDialog(count: 3, parentBranch: "main", staying: []).dialog
        #expect(dialog.requiresCommandForDefault)
        #expect(dialog.hintText == "⌘↵ delete · Esc cancel")
        let runs = try confirmations(of: dialog, in: window)
        #expect(runs.plain == 0)
        #expect(runs.command == 1)
    }

    @Test("Delete of branches that lose work confirms on ⌘↵ only, as its hint says")
    func branchDeletionDialog() throws {
        let window = window()
        let ref = BranchRef(name: "wf-1", fullName: "refs/heads/wf-1", kind: .local, target: "a1")
        let source = BranchSource(
            refs: [ref],
            remotes: [],
            merged: MergedBranches(intoHead: [], intoUpstream: [:]),
            holders: [:]
        )
        let keys: Set = [BranchKey(project: nil, ref: ref.fullName)]
        let plan = BranchDeletionPlan.make(keys, sources: [nil: source], order: [nil])
        let dialog = BranchDeletionDialog(question: BranchDeletionQuestion(plan: plan, lost: [:])).dialog
        #expect(dialog.requiresCommandForDefault)
        #expect(dialog.hintText == "⌘↵ delete · Esc cancel")
        let runs = try confirmations(of: dialog, in: window)
        #expect(runs.plain == 0)
        #expect(runs.command == 1)
    }

    @Test("New workspace creates on ↵, from its name field too, as its hint says")
    func newWorkspaceDialog() throws {
        let bench = try BenchProject(name: "shop")
        defer { bench.remove() }
        let window = window()
        let form = NewWorkspaceDialog(project: bench.store, suggestedName: "ws-1", refs: [])
        let dialog = form.dialog
        #expect(!dialog.requiresCommandForDefault)
        #expect(dialog.hintText == "↵ create · Esc cancel")
        var runs = 0
        form.show(in: window)
        dialog.onDefault = { runs += 1 }
        dialog.keyDown(with: try press([]))
        #expect(runs == 1)
        let field = try #require(Self.views(of: NSTextField.self, in: dialog).first { $0.isEditable })
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(runs == 2)
        dialog.onCancel?()
    }

    private static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        view.subviews.flatMap { (($0 as? T).map { [$0] } ?? []) + views(of: type, in: $0) }
    }
}
