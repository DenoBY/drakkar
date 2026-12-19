import Testing

@testable import DrakkarState

@Suite("Merge editor: what the toolbar and the gutters offer")
struct MergeEditorModelControlsTests {
    /// A change on the left at index 0, one on the right at 1, a conflict of different words Resolve simple joins
    /// at 2, unchanged lines between them.
    private static var model: MergeEditorModel {
        MergeEditorModel(
            base: ["a", "b", "c", "d", "e", "files = await diff()", "f"],
            left: ["a", "b left", "c", "d", "e", "files = await diff(ws)", "f"],
            right: ["a", "b", "c", "d right", "e", "files = try await diff()", "f"]
        )
    }

    @Test("The toolbar offers a side while it has non-conflicting changes, All while either does")
    func applyButtons() {
        var model = Self.model
        var toolbar = model.toolbar
        #expect(toolbar.appliesLeft && toolbar.appliesRight && toolbar.appliesBoth)

        _ = model.applyNonConflicting(.left)
        toolbar = model.toolbar
        #expect(!toolbar.appliesLeft)
        #expect(toolbar.appliesRight)
        #expect(toolbar.appliesBoth)

        _ = model.applyNonConflicting(.right)
        toolbar = model.toolbar
        #expect(!toolbar.appliesLeft && !toolbar.appliesRight && !toolbar.appliesBoth)
    }

    @Test("Resolve simple and the arrows wait on the conflicts; the counter is done once every change is")
    func conflictsAndDone() {
        var model = Self.model
        var toolbar = model.toolbar
        #expect(toolbar.resolvesSimple)
        #expect(toolbar.movesBetweenConflicts)
        #expect(!toolbar.isDone)

        _ = model.resolveSimple()
        toolbar = model.toolbar
        #expect(!toolbar.resolvesSimple)
        #expect(!toolbar.movesBetweenConflicts)
        #expect(!toolbar.isDone)

        _ = model.applyNonConflicting(.both)
        toolbar = model.toolbar
        #expect(toolbar.isDone)
        #expect(toolbar.summary == "All changes resolved")
    }

    @Test("The fold button expands while the unchanged runs are folded, collapses once they are open")
    func fold() {
        var model = Self.model
        #expect(model.toolbar.foldExpands)
        model.isCollapsed = false
        #expect(!model.toolbar.foldExpands)
    }

    @Test("A waiting conflict has × » on the left and « × on the right; a one-sided change only on its side")
    func waitingButtons() {
        let model = Self.model
        #expect(model.changes[2].gutterActions(of: .left) == [.ignore, .take])
        #expect(model.changes[2].gutterActions(of: .right) == [.take, .ignore])
        #expect(model.changes[0].gutterActions(of: .left) == [.ignore, .take])
        #expect(model.changes[0].gutterActions(of: .right).isEmpty)
        #expect(model.changes[1].gutterActions(of: .right) == [.take, .ignore])
    }

    @Test("Once one side of a conflict is taken, the other appends; a resolved change has no buttons")
    func takenButtons() {
        var model = Self.model
        model.apply(.left, at: 2)
        #expect(model.changes[2].gutterActions(of: .left).isEmpty)
        #expect(model.changes[2].gutterActions(of: .right) == [.append, .ignore])

        model = Self.model
        model.apply(.right, at: 2)
        #expect(model.changes[2].gutterActions(of: .left) == [.ignore, .append])

        model.ignore(.left, at: 2)
        #expect(model.changes[2].gutterActions(of: .left).isEmpty)
        #expect(model.changes[2].gutterActions(of: .right).isEmpty)
    }
}
