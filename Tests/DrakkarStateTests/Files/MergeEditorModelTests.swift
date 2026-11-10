import DrakkarModel
import Testing

@testable import DrakkarState

/// Three versions built run by run, so each change lands where the test expects it.
private struct Versions {
    var base: [String] = []
    var left: [String] = []
    var right: [String] = []

    mutating func same(_ prefix: String, _ count: Int) {
        let lines = (1...count).map { "\(prefix)\($0)" }
        base += lines
        left += lines
        right += lines
    }

    mutating func change(base: [String], left: [String]? = nil, right: [String]? = nil) {
        self.base += base
        self.left += left ?? base
        self.right += right ?? base
    }

    var model: MergeEditorModel { MergeEditorModel(base: base, left: left, right: right) }
}

@Suite("Merge editor")
struct MergeEditorModelTests {
    private typealias Fold = MergeEditorModel.Fold

    /// Five changes, two of them conflicts: left, right, conflict, left, conflict.
    fileprivate static var sample: Versions {
        var versions = Versions()
        versions.same("u", 12)
        versions.change(base: [], left: ["left insert"])
        versions.same("v", 1)
        versions.change(base: [], right: ["right insert"])
        versions.same("w", 15)
        versions.change(base: ["c"], left: ["c left"], right: ["c right"])
        versions.same("x", 1)
        versions.change(base: ["m"], left: ["m left"])
        versions.same("y", 12)
        versions.change(base: ["d"], left: ["d left"], right: ["d right"])
        versions.same("z", 2)
        return versions
    }

    @Test("The result starts as the base, every change untouched")
    func start() {
        let versions = Self.sample
        let model = versions.model
        #expect(model.result == versions.base)
        #expect(
            model.changes.map(\.kind) == [.oneSide(.left), .oneSide(.right), .conflict, .oneSide(.left), .conflict]
        )
        #expect(model.changes.allSatisfy { $0.resolution == .untouched && $0.resultRange == $0.baseRange })
        #expect(model.changes[2].leftRange == 29..<30)
        #expect(model.changes[2].rightRange == 29..<30)
        #expect(model.changes[2].resultRange == 28..<29)
        #expect(model.summary == "5 changes · 2 conflicts")
        #expect(model.hasUnaccepted)
        #expect(model.currentConflict == 2)
    }

    @Test("»« All takes every non-conflicting change: only the conflicts stay")
    func applyAll() {
        var model = Self.sample.model
        let edits = model.applyNonConflicting(.both)
        #expect(edits.count == 3)
        #expect(model.summary == "2 conflicts left")
        #expect(model.changes.map(\.resolution) == [.left, .right, .untouched, .left, .untouched])
        #expect(model.result.contains("left insert") && model.result.contains("right insert"))
        #expect(model.result.contains("m left") && !model.result.contains("m"))
        #expect(model.hasUnaccepted)
        #expect(model.applyQuestion == "Apply with 2 unresolved conflicts?")
    }

    @Test("» Left and « Right take one side's non-conflicting changes")
    func applyOneSide() {
        var model = Self.sample.model
        #expect(model.openNonConflicting(.left) == 2)
        #expect(model.openNonConflicting(.right) == 1)
        model.applyNonConflicting(.left)
        #expect(model.changes.map(\.resolution) == [.left, .untouched, .untouched, .left, .untouched])
        #expect(model.openNonConflicting(.left) == 0)
        #expect(model.summary == "3 changes left · 2 conflicts")
        model.applyNonConflicting(.right)
        #expect(model.changes[1].resolution == .right)
        #expect(model.summary == "2 conflicts left")
    }

    @Test("Only the conflicts resolved still leaves changes to accept")
    func unacceptedAfterConflicts() {
        var model = Self.sample.model
        model.apply(.left, at: 2)
        model.apply(.right, at: 4)
        #expect(model.openConflictCount == 2)
        #expect(model.summary == "5 changes · 2 conflicts")
        #expect(model.applyQuestion == "Apply with 2 unresolved conflicts?")
        model.ignore(.right, at: 2)
        model.ignore(.left, at: 4)
        #expect(model.openConflictCount == 0)
        #expect(model.hasUnaccepted)
        #expect(model.summary == "3 changes left")
        #expect(model.applyQuestion == "Apply with 3 changes not applied?")
        model.applyNonConflicting(.both)
        #expect(!model.hasUnaccepted)
        #expect(model.summary == "All changes resolved")
        #expect(model.applyQuestion == nil)
    }

    @Test("Taking a side replaces the change's lines; the changes after it move")
    func applySide() {
        var model = Self.sample.model
        let edit = model.apply(.left, at: 0)
        #expect(edit == MergeEditorModel.ResultEdit(lines: 12..<12, replacement: ["left insert"]))
        #expect(model.changes[0].resultRange == 12..<13)
        #expect(model.changes[1].resultRange == 14..<14)
        #expect(model.changes[2].resultRange == 29..<30)
        #expect(model.apply(.left, at: 0) == nil)
        #expect(model.apply(.right, at: 0) == nil)
    }

    @Test("In a conflict the second side goes after the first")
    func appendSecondSide() {
        var model = Self.sample.model
        model.apply(.right, at: 2)
        #expect(model.changes[2].resolution == .right)
        #expect(!model.changes[2].isResolved)
        #expect(model.openConflictCount == 2)
        #expect(model.changes[2].canTake(.left))
        #expect(model.changes[2].takeAppends(.left))
        #expect(model.changes[2].canIgnore(.left))
        #expect(!model.changes[2].canTake(.right) && !model.changes[2].canIgnore(.right))
        model.apply(.left, at: 2)
        let range = model.changes[2].resultRange
        #expect(Array(model.result[range]) == ["c right", "c left"])
        #expect(model.changes[2].resolution == .both)
        #expect(model.changes[2].isResolved)
        #expect(model.openConflictCount == 1)
        #expect(model.changes[3].resultRange == (range.upperBound + 1)..<(range.upperBound + 2))
    }

    @Test("Ignoring the second side of a conflict resolves it with the first side's lines")
    func ignoreSecondSide() {
        var model = Self.sample.model
        model.apply(.left, at: 2)
        #expect(model.currentConflict == 2)
        model.ignore(.right, at: 2)
        #expect(model.changes[2].isResolved)
        #expect(model.changes[2].resolution == .left)
        #expect(Array(model.result[model.changes[2].resultRange]) == ["c left"])
        #expect(model.currentConflict == 4)
    }

    @Test("A conflict whose other side only deleted the lines is resolved by taking the first")
    func secondSideEmpty() {
        var versions = Versions()
        versions.same("u", 2)
        versions.change(base: ["c"], left: ["c left"], right: [])
        versions.same("v", 2)
        var model = versions.model
        #expect(model.changes.map(\.kind) == [.conflict])
        model.apply(.left, at: 0)
        #expect(model.changes[0].isResolved)
        #expect(model.changes[0].rightState == .ignored)
        #expect(model.changes[0].resolution == .left)
        #expect(model.summary == "All changes resolved")
        #expect(model.currentConflict == nil)

        var deletedFirst = versions.model
        deletedFirst.apply(.right, at: 0)
        #expect(!deletedFirst.changes[0].isResolved)
        #expect(deletedFirst.changes[0].takeAppends(.left))
        #expect(deletedFirst.openConflictCount == 1)
    }

    @Test("Ignoring keeps the result; a conflict is resolved once both sides are ignored")
    func ignore() {
        var model = Self.sample.model
        model.ignore(.left, at: 0)
        #expect(model.changes[0].resolution == .ignored)
        #expect(model.result == Self.sample.base)
        model.ignore(.left, at: 2)
        #expect(!model.changes[2].isResolved)
        #expect(model.changes[2].canIgnore(.right))
        #expect(model.currentConflict == 2)
        model.ignore(.right, at: 2)
        #expect(model.changes[2].resolution == .ignored)
        #expect(model.currentConflict == 4)
        #expect(model.result == Self.sample.base)
    }

    @Test("Accept Left and Accept Right make the result one whole side")
    func acceptWhole() {
        var model = Self.sample.model
        model.apply(.right, at: 2)
        model.editResult(lines: 0..<1, with: ["edited"])
        model.acceptWhole(.left)
        #expect(model.result == Self.sample.left)
        #expect(model.changes.map(\.resolution) == [.left, .ignored, .left, .left, .left])
        #expect(model.changes.allSatisfy { $0.resultRange == $0.leftRange && !$0.isEdited })
        #expect(model.currentConflict == nil)
        model.acceptWhole(.right)
        #expect(model.result == Self.sample.right)
        #expect(model.changes.map(\.resolution) == [.ignored, .right, .right, .ignored, .right])
        #expect(!model.hasUnaccepted)
    }

    @Test("Next and previous conflict go round; a resolved conflict hands over to the next")
    func conflictNavigation() {
        var model = Self.sample.model
        model.moveToNextConflict()
        #expect(model.currentConflict == 4)
        model.moveToNextConflict()
        #expect(model.currentConflict == 2)
        model.moveToPreviousConflict()
        #expect(model.currentConflict == 4)
        model.apply(.left, at: 4)
        #expect(model.currentConflict == 4)
        model.ignore(.right, at: 4)
        #expect(model.currentConflict == 2)
        model.moveToNextConflict()
        #expect(model.currentConflict == 2)
        model.apply(.left, at: 2)
        #expect(model.currentConflict == 2)
        model.ignore(.right, at: 2)
        #expect(model.currentConflict == nil)
        model.moveToNextConflict()
        #expect(model.currentConflict == nil)
    }

    @Test("Typing inside a change resolves it by hand and moves the changes after it")
    func editInsideChange() {
        var model = Self.sample.model
        let line = model.changes[2].resultRange.lowerBound
        let offset = model.result[..<line].reduce(0) { $0 + $1.utf16.count + 1 }
        let edit = model.editResult(utf16: (offset + 1)..<(offset + 1), with: " mine\nnew")
        #expect(edit == MergeEditorModel.ResultEdit(lines: line..<(line + 1), replacement: ["c mine", "new"]))
        #expect(Array(model.result[line..<(line + 2)]) == ["c mine", "new"])
        #expect(model.changes[2].resultRange == line..<(line + 2))
        #expect(model.changes[2].isEdited && model.changes[2].isResolved)
        #expect(model.changes[3].resultRange == (line + 3)..<(line + 4))
        #expect(model.openConflictCount == 1)
        #expect(model.currentConflict == 4)
        #expect(model.summary == "4 changes left · 1 conflict")
    }

    @Test("Typing outside the changes only moves the ones after it")
    func editOutsideChanges() {
        var model = Self.sample.model
        model.editResult(lines: 20..<21, with: ["w8", "added"])
        #expect(model.changes.allSatisfy { !$0.isEdited })
        #expect(model.changes[1].resultRange == 13..<13)
        #expect(model.changes[2].resultRange == 29..<30)
        #expect(model.changes[4].resultRange == 44..<45)
        #expect(model.summary == "5 changes · 2 conflicts")
        model.editResult(lines: 12..<13, with: ["v1", "typed after v1"])
        #expect(model.changes[1].resultRange == 14..<14)
        #expect(!model.changes[1].isEdited)
    }

    @Test("An edit across two changes gives its lines to the first")
    func editAcrossChanges() {
        var model = Self.sample.model
        let first = model.changes[2].resultRange
        let second = model.changes[3].resultRange
        model.editResult(lines: first.lowerBound..<second.upperBound, with: ["joined"])
        #expect(model.changes[2].resultRange == first.lowerBound..<(first.lowerBound + 1))
        #expect(model.changes[3].resultRange == (first.lowerBound + 1)..<(first.lowerBound + 1))
        #expect(model.changes[2].isEdited && model.changes[3].isEdited)
        #expect(model.changes[4].resultRange.lowerBound == first.lowerBound + 1 + 12)
    }

    @Test("Unchanged runs fold, keeping four lines next to each change")
    func folds() {
        var model = Self.sample.model
        #expect(model.isCollapsed)
        let folds = model.folds
        #expect(folds.map(\.gap) == [0, 2, 4])
        #expect(folds[0] == Fold(gap: 0, left: 0..<8, result: 0..<8, right: 0..<8, sides: [.below]))
        #expect(folds[1] == Fold(gap: 2, left: 18..<25, result: 17..<24, right: 18..<25, sides: [.above, .below]))
        #expect(folds[2].sides == [.above, .below])
        #expect(folds[2].count == 4)
        model.expand(gap: 2)
        #expect(model.folds.map(\.gap) == [0, 4])
        model.isCollapsed = false
        #expect(model.folds.isEmpty)
        model.isCollapsed = true
        #expect(model.folds.map(\.gap) == [0, 2, 4])
        model.apply(.left, at: 0)
        #expect(model.folds[1].result == 18..<25)
        model.editResult(lines: 20..<21, with: ["edited"])
        #expect(model.folds.map(\.gap) == [0, 4])
    }

    /// Runs of 120, 89 and 11 unchanged lines around a conflict and a change of the left side.
    private static var longRuns: Versions {
        var versions = Versions()
        versions.same("a", 120)
        versions.change(base: ["c"], left: ["c left"], right: ["c right"])
        versions.same("b", 89)
        versions.change(base: ["m"], left: ["m left"])
        versions.same("e", 11)
        return versions
    }

    @Test("A strip that hides more than a step has steps on the sides with a change; the strips at the ends have one")
    func foldStepSides() {
        let folds = Self.longRuns.model.folds
        #expect(folds.map(\.count) == [116, 81, 7])
        #expect(folds.map(\.sides) == [[.below], [.above, .below], [.above]])
        #expect(folds.map(\.steps) == [[.below], [.above, .below], []])
        #expect(UnchangedFold.step == 40)
    }

    @Test("A step opens forty lines on its side in every column; what is left stays a strip, however short")
    func foldSteps() {
        var model = Self.longRuns.model
        model.expand(gap: 1, side: .above)
        let opened = 165..<206
        #expect(model.folds[1] == Fold(gap: 1, left: opened, result: opened, right: opened, sides: [.above, .below]))
        model.expand(gap: 1, side: .below)
        let left = 165..<166
        #expect(model.folds[1] == Fold(gap: 1, left: left, result: left, right: left, sides: [.above, .below]))
        #expect(model.folds[1].steps.isEmpty)
        model.expand(gap: 1, side: .above)
        #expect(model.folds.map(\.gap) == [0, 2])
        model.expand(gap: 0, side: .above)
        #expect(model.folds[0].left == 0..<76)
        model.expand(gap: 2, side: .above)
        #expect(model.folds.map(\.gap) == [0])
        model.isCollapsed = false
        model.isCollapsed = true
        #expect(model.folds.map(\.count) == [116, 81, 7])
    }

    @Test("A click on the words opens a long strip whole")
    func foldOpensWhole() {
        var model = Self.longRuns.model
        model.expand(gap: 1, side: .below)
        model.expand(gap: 1)
        #expect(model.folds.map(\.gap) == [0, 2])
    }

    @Test("The same edit on both sides is a change with its base; either side takes it")
    func alikeChange() {
        var versions = Versions()
        versions.same("a", 6)
        versions.change(base: ["old"], left: ["new"], right: ["new"])
        versions.same("b", 6)
        let merge = ThreeWayMerge(base: versions.base, mine: versions.left, theirs: versions.right)
        #expect(merge.differences.isEmpty)
        #expect(merge.changes.count == 1)
        #expect(merge.changes[0].base == ["old"])
        #expect(merge.changes[0].baseStart == 7)
        #expect(merge.changes[0].isSameEdit)
        var model = versions.model
        #expect(model.changes.map(\.kind) == [.alike])
        #expect(model.openNonConflicting(.right) == 1)
        model.apply(.right, at: 0)
        #expect(model.result == versions.left)
        #expect(model.changes[0].resolution == .right)
        #expect(!model.changes[0].canTake(.left))
        #expect(model.summary == "All changes resolved")
    }

    /// The sample's two conflicts as the harness has them: the first changes one word on both sides, the
    /// second different words.
    fileprivate static var simpleSample: Versions {
        var versions = Versions()
        versions.same("u", 12)
        versions.change(base: [], left: ["    var isBusy = false"])
        versions.same("v", 1)
        versions.change(base: [], right: ["    var pr: PullRequest?"])
        versions.same("w", 15)
        versions.change(
            base: ["        let way = Way.merge"],
            left: ["        let way = lastWay"],
            right: ["        let way = prefs.way"]
        )
        versions.same("x", 1)
        versions.change(base: ["        dialog = nil"], left: ["        dialog = .merged"])
        versions.same("y", 12)
        versions.change(
            base: ["        files = await diff()"],
            left: ["        files = await diff(ws)"],
            right: ["        files = try await diff()"]
        )
        versions.same("z", 3)
        return versions
    }

    @Test("Resolve simple joins the conflict of different words; the one of the same word stays")
    func resolveSimple() {
        var model = Self.simpleSample.model
        #expect(model.changes.map { $0.merged != nil } == [false, false, false, false, true])
        #expect(model.simpleConflictCount == 1)
        model.moveToNextConflict()
        #expect(model.currentConflict == 4)
        let range = model.changes[4].resultRange
        let edits = model.resolveSimple()
        #expect(
            edits == [MergeEditorModel.ResultEdit(lines: range, replacement: ["        files = try await diff(ws)"])]
        )
        #expect(Array(model.result[model.changes[4].resultRange]) == ["        files = try await diff(ws)"])
        #expect(model.changes[4].isMerged && model.changes[4].isResolved)
        #expect(model.changes[4].resolution == .both)
        #expect(model.changes[4].firstTaken == nil)
        #expect(!model.changes[4].canTake(.left) && !model.changes[4].canIgnore(.right))
        #expect(model.changes[4].changedWords(of: .left, line: 0).isEmpty)
        #expect(model.changes[4].changedBaseWords(line: 0).isEmpty)
        #expect(!model.changes[2].isResolved)
        #expect(model.currentConflict == 2)
        #expect(model.summary == "4 changes left · 1 conflict")
        #expect(model.applyQuestion == "Apply with 1 unresolved conflict?")
        #expect(model.simpleConflictCount == 0)
        #expect(model.resolveSimple().isEmpty)
    }

    @Test("Resolve simple leaves a conflict already taken, ignored or edited")
    func resolveSimpleTouched() {
        var taken = Self.simpleSample.model
        taken.apply(.left, at: 4)
        #expect(taken.simpleConflictCount == 0)
        #expect(taken.resolveSimple().isEmpty)

        var ignored = Self.simpleSample.model
        ignored.ignore(.right, at: 4)
        #expect(ignored.simpleConflictCount == 0)

        var edited = Self.simpleSample.model
        edited.editResult(lines: edited.changes[4].resultRange, with: ["        files = mine()"])
        #expect(edited.simpleConflictCount == 0)
        #expect(!edited.changes[4].isMerged)
    }

    @Test("× on a joined conflict puts the base back and both sides wait again")
    func undoMerge() {
        let versions = Self.simpleSample
        var model = versions.model
        model.resolveSimple()
        #expect(model.undoMerge(at: 2) == nil)
        let range = model.changes[4].resultRange
        let edit = model.undoMerge(at: 4)
        #expect(edit == MergeEditorModel.ResultEdit(lines: range, replacement: ["        files = await diff()"]))
        #expect(model.result == versions.base)
        let change = model.changes[4]
        #expect(!change.isMerged && !change.isEdited && !change.isResolved)
        #expect(change.leftState == .open && change.rightState == .open)
        #expect(change.resolution == .untouched)
        #expect(change.canTake(.left) && change.canIgnore(.right))
        #expect(model.summary == "5 changes · 2 conflicts")
        #expect(model.simpleConflictCount == 1)
        #expect(model.undoMerge(at: 4) == nil)
    }

    @Test("Editing a joined conflict by hand makes it one edited by hand")
    func editMerged() {
        var model = Self.simpleSample.model
        model.resolveSimple()
        model.editResult(lines: model.changes[4].resultRange, with: ["        files = try await diff(ws, all)"])
        let change = model.changes[4]
        #expect(!change.isMerged && change.isEdited && change.isResolved)
        #expect(change.leftState == .open && change.rightState == .open)
        #expect(change.canTake(.left) && !change.canIgnore(.left))
        #expect(model.undoMerge(at: 4) == nil)
        #expect(model.simpleConflictCount == 0)
        #expect(model.summary == "4 changes left · 1 conflict")
    }

    @Test("»« All leaves the joinable conflicts; Accept Left drops the join")
    func bulkAndMerged() {
        var model = Self.simpleSample.model
        model.applyNonConflicting(.both)
        #expect(model.changes[4].resolution == .untouched)
        #expect(model.simpleConflictCount == 1)
        #expect(model.summary == "2 conflicts left")
        model.resolveSimple()
        #expect(model.summary == "1 conflict left")
        model.acceptWhole(.left)
        #expect(model.result == Self.simpleSample.left)
        #expect(!model.changes[4].isMerged)
        #expect(model.changes[4].resolution == .left)
    }

    @Test("Words: each side against the base, the base against both sides, without spaces at the ends")
    func changedWords() {
        var versions = Versions()
        versions.same("u", 2)
        versions.change(
            base: ["        let way = Way.merge"],
            left: ["        let way = lastWay"],
            right: ["        let way = prefs.way"]
        )
        versions.same("v", 2)
        versions.change(base: ["        dialog = nil"], left: ["        dialog = .merged"])
        versions.same("w", 2)
        versions.change(
            base: ["        files = await diff()"],
            left: ["        files = await diff(ws)"],
            right: ["        files = try await diff()"]
        )
        versions.same("x", 2)
        versions.change(base: [], left: ["    var isBusy = false"])
        versions.same("y", 2)
        let changes = versions.model.changes
        // let way = lastWay | Way.merge | prefs.way
        #expect(changes[0].changedWords(of: .left, line: 0) == [18..<25])
        #expect(changes[0].changedBaseWords(line: 0) == [18..<27])
        #expect(changes[0].changedWords(of: .right, line: 0) == [18..<23, 24..<27])
        // dialog = .merged | nil; the right side kept the base
        #expect(changes[1].changedWords(of: .left, line: 0) == [17..<24])
        #expect(changes[1].changedBaseWords(line: 0) == [17..<20])
        #expect(changes[1].changedWords(of: .right, line: 0).isEmpty)
        // Both sides only inserted: nothing in the base, `try` without its space
        #expect(changes[2].changedWords(of: .left, line: 0) == [27..<29])
        #expect(changes[2].changedWords(of: .right, line: 0) == [16..<19])
        #expect(changes[2].changedBaseWords(line: 0).isEmpty)
        // A whole new line has no base line to compare with
        #expect(changes[3].changedWords(of: .left, line: 0).isEmpty)
    }

    @Test("A side's words go once it is taken or ignored; the base's, once a side is taken")
    func changedWordsSettle() {
        var versions = Versions()
        versions.same("u", 2)
        versions.change(base: ["let a = one + two"], left: ["let a = uno + two"], right: ["let a = one + dos"])
        versions.same("v", 2)
        var model = versions.model
        #expect(model.changes[0].changedBaseWords(line: 0) == [8..<11, 14..<17])
        model.ignore(.left, at: 0)
        #expect(model.changes[0].changedWords(of: .left, line: 0).isEmpty)
        #expect(model.changes[0].changedBaseWords(line: 0) == [14..<17])
        #expect(model.changes[0].changedWords(of: .right, line: 0) == [14..<17])
        _ = model.apply(.right, at: 0)
        #expect(model.changes[0].changedWords(of: .right, line: 0).isEmpty)
        #expect(model.changes[0].changedBaseWords(line: 0).isEmpty)

        var taken = versions.model
        _ = taken.apply(.left, at: 0)
        #expect(taken.changes[0].changedWords(of: .left, line: 0).isEmpty)
        #expect(taken.changes[0].changedWords(of: .right, line: 0) == [14..<17])
        #expect(taken.changes[0].changedBaseWords(line: 0).isEmpty)
        taken.ignore(.right, at: 0)
        #expect(taken.changes[0].changedWords(of: .right, line: 0).isEmpty)
        #expect(taken.changes[0].changedBaseWords(line: 0).isEmpty)
    }

    @Test("A change is typed by what it does to the base; one made alike by its one edit")
    func changeTypes() {
        var versions = Versions()
        versions.same("a", 2)
        versions.change(base: [], left: ["added"])
        versions.same("b", 2)
        versions.change(base: ["dropped"], right: [])
        versions.same("c", 2)
        versions.change(base: ["old"], left: ["new"])
        versions.same("d", 2)
        versions.change(base: ["both"], left: ["left"], right: [])
        versions.same("e", 2)
        versions.change(base: ["gone"], left: [], right: [])
        versions.same("f", 2)
        versions.change(base: [], left: ["same"], right: ["same"])
        versions.same("g", 2)
        let model = versions.model
        #expect(
            model.changes.map(\.kind) == [
                .oneSide(.left), .oneSide(.right), .oneSide(.left), .conflict, .alike, .alike,
            ]
        )
        #expect(model.changes.map(\.type) == [.added, .deleted, .modified, .conflict, .deleted, .added])
    }

    @Test("Taking one side of a conflict leaves the other waiting until it goes after it or is ignored")
    func waitingSide() {
        var model = Self.sample.model
        #expect(model.changes.allSatisfy { $0.waitingSide == nil })
        model.apply(.left, at: 0)
        #expect(model.changes[0].waitingSide == nil)
        model.apply(.left, at: 2)
        #expect(model.changes[2].waitingSide == .right && !model.changes[2].isResolved)
        model.apply(.right, at: 2)
        #expect(model.changes[2].waitingSide == nil && model.changes[2].isResolved)
        model.apply(.right, at: 4)
        #expect(model.changes[4].waitingSide == .left)
        model.ignore(.left, at: 4)
        #expect(model.changes[4].waitingSide == nil)

        var edited = Self.sample.model
        edited.apply(.right, at: 2)
        #expect(edited.changes[2].waitingSide == .left)
        edited.editResult(lines: edited.changes[2].resultRange, with: ["c mine"])
        #expect(edited.changes[2].waitingSide == nil)

        var ignored = Self.sample.model
        ignored.ignore(.left, at: 2)
        #expect(ignored.changes[2].waitingSide == nil)
    }

    @Test("A change marks its result lines once a side is taken, it is joined or edited; ignored marks none")
    func resultMarkers() {
        var versions = Versions()
        versions.same("a", 6)
        versions.change(base: ["one"], left: ["one left", "two left"])
        versions.same("b", 6)
        versions.change(
            base: ["files = await diff()"],
            left: ["files = await diff(ws)"],
            right: ["files = try await diff()"]
        )
        versions.same("c", 6)
        versions.change(base: ["x"], left: ["x left"], right: ["x right"])
        versions.same("d", 6)
        var model = versions.model
        #expect(model.resultMarkers == Array(repeating: nil, count: model.result.count))

        model.apply(.left, at: 0)
        model.resolveSimple()
        model.apply(.right, at: 2)
        var markers = model.resultMarkers
        #expect(markers.count == model.result.count)
        #expect(Array(markers[model.changes[0].resultRange]) == [.changed, .added])
        #expect(Array(markers[model.changes[1].resultRange]) == [.merged])
        #expect(model.changes[2].waitingSide == .left)
        #expect(Array(markers[model.changes[2].resultRange]) == [.changed])
        #expect(markers.count { $0 != nil } == 4)

        model.apply(.left, at: 2)
        #expect(Array(model.resultMarkers[model.changes[2].resultRange]) == [.changed, .added])
        model.editResult(lines: model.changes[1].resultRange, with: ["files = try await diff(ws, all)"])
        #expect(Array(model.resultMarkers[model.changes[1].resultRange]) == [.changed])

        var ignored = versions.model
        ignored.ignore(.left, at: 0)
        ignored.ignore(.left, at: 2)
        ignored.ignore(.right, at: 2)
        #expect(ignored.changes[0].isResolved && ignored.changes[2].isResolved)
        markers = ignored.resultMarkers
        #expect(markers.allSatisfy { $0 == nil })

        var edited = versions.model
        edited.editResult(lines: edited.changes[2].resultRange, with: ["x mine", "y mine"])
        #expect(Array(edited.resultMarkers[edited.changes[2].resultRange]) == [.changed, .added])
    }

    @Test("A hand edit between the changes marks the lines it made, matched against the base")
    func gapMarkers() {
        var model = Self.sample.model
        model.editResult(lines: 20..<21, with: ["w8", "typed"])
        model.editResult(lines: 0..<1, with: ["u1 edited"])
        model.editResult(lines: 5..<6, with: [])
        #expect(model.changes.allSatisfy { !$0.isEdited })
        let markers = model.resultMarkers
        #expect(markers.count == model.result.count)
        #expect(markers[0] == .changed)
        #expect(model.result[19] == "w8" && markers[19] == nil)
        #expect(model.result[20] == "typed" && markers[20] == .changed)
        #expect(markers.count { $0 != nil } == 2)
    }
}
