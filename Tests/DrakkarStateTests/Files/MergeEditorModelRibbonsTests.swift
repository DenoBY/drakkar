import Testing

@testable import DrakkarState

@Suite("Merge editor: the ribbons of a change, the current conflict's place, the texts it opens on")
struct MergeEditorModelRibbonsTests {
    /// A one-sided change on the left at index 0 and a conflict at index 1, unchanged lines around them.
    private static var model: MergeEditorModel {
        MergeEditorModel(
            base: ["a", "b", "c", "d", "e", "f", "g"],
            left: ["a", "b left", "c", "d", "e left", "f", "g"],
            right: ["a", "b", "c", "d", "e right", "f", "g"]
        )
    }

    @Test("A waiting conflict runs open through both gutters, fills the result in both and marks its words")
    func waitingConflict() {
        let conflict = Self.model.changes[1]
        #expect(conflict.kind == .conflict)
        #expect(conflict.ribbon(of: .left) == .open)
        #expect(conflict.ribbon(of: .right) == .open)
        #expect(conflict.fillsResult(inGutterOf: .left))
        #expect(conflict.fillsResult(inGutterOf: .right))
        #expect(conflict.marksResultWords)
        #expect(conflict.resultRibbon == .open)
    }

    @Test("Half-taken: the waiting side runs pending, the taken one has none; the result fills there and on the left")
    func halfTaken() {
        var model = Self.model
        model.apply(.left, at: 1)
        let conflict = model.changes[1]
        #expect(conflict.waitingSide == .right)
        #expect(conflict.ribbon(of: .left) == nil)
        #expect(conflict.ribbon(of: .right) == .pending)
        #expect(conflict.fillsResult(inGutterOf: .left))
        #expect(conflict.fillsResult(inGutterOf: .right))
        #expect(!conflict.marksResultWords)
        #expect(conflict.resultRibbon == .pending)

        model = Self.model
        model.apply(.right, at: 1)
        let mirrored = model.changes[1]
        #expect(mirrored.ribbon(of: .left) == .pending)
        #expect(mirrored.ribbon(of: .right) == nil)
        #expect(mirrored.fillsResult(inGutterOf: .left))
        #expect(!mirrored.fillsResult(inGutterOf: .right))
    }

    @Test("A resolved conflict keeps an outline on both sides and fills nothing")
    func resolvedConflict() {
        var model = Self.model
        model.apply(.left, at: 1)
        model.ignore(.right, at: 1)
        let conflict = model.changes[1]
        #expect(conflict.isResolved)
        #expect(conflict.ribbon(of: .left) == .outline)
        #expect(conflict.ribbon(of: .right) == .outline)
        #expect(!conflict.fillsResult(inGutterOf: .left))
        #expect(!conflict.fillsResult(inGutterOf: .right))
        #expect(!conflict.marksResultWords)
        #expect(conflict.resultRibbon == nil)
    }

    @Test("A one-sided change has no ribbon on the side that kept the base; settled, its side keeps an outline")
    func oneSided() {
        var model = Self.model
        let change = model.changes[0]
        #expect(change.kind == .oneSide(.left))
        #expect(change.ribbon(of: .left) == .open)
        #expect(change.ribbon(of: .right) == nil)
        #expect(change.fillsResult(inGutterOf: .left))
        #expect(!change.fillsResult(inGutterOf: .right))
        #expect(change.marksResultWords)
        model.ignore(.left, at: 0)
        #expect(model.changes[0].ribbon(of: .left) == .outline)
        #expect(!model.changes[0].fillsResult(inGutterOf: .left))
        #expect(!model.changes[0].marksResultWords)
    }

    @Test("The current conflict starts after the result's lines before it, counted in UTF-16 with their line feeds")
    func currentConflictOffset() {
        var model = MergeEditorModel(
            base: ["\u{1F600}", "b", "c"],
            left: ["\u{1F600}", "b", "c left"],
            right: ["\u{1F600}", "b", "c right"]
        )
        #expect(model.currentConflict == 0)
        #expect(model.currentConflictOffset == 5)
        model.apply(.left, at: 0)
        model.ignore(.right, at: 0)
        #expect(model.currentConflict == nil)
        #expect(model.currentConflictOffset == nil)
    }

    @Test("Texts open split at line feeds; taking non-conflicting changes at once leaves only the conflicts")
    func texts() {
        let plain = MergeEditorModel(base: "a\nb\n", left: "a\nb2\n", right: "a\nb\n", takingNonConflicting: false)
        #expect(plain.base == ["a", "b", ""])
        #expect(plain.left == ["a", "b2", ""])
        #expect(plain.result == plain.base)
        #expect(plain.openChangeCount == 1)

        let taken = MergeEditorModel(
            base: "a\nb\nc\nd\ne",
            left: "a\nb left\nc\nd\ne left",
            right: "a\nb\nc\nd\ne right",
            takingNonConflicting: true
        )
        #expect(taken.result == ["a", "b left", "c", "d", "e"])
        #expect(taken.openChangeCount == 1)
        #expect(taken.openConflictCount == 1)
    }
}
