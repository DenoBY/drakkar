import Foundation

/// The undo history of one editor, in which a save's cleanup goes back and forth with the step before it.
///
/// `UndoManager` cannot add to a step already closed, and a cleanup comes after a pause in typing. So it is a step
/// of its own that carries a mark, and one press of ⌘Z or ⇧⌘Z runs both.
final class EditorUndoManager: UndoManager {
    /// The step just undone carries the mark.
    private var undidMarkedStep = false
    /// For each press of ⌘Z whose steps can still be redone, newest last: the steps it undid after the first.
    private var joinedSteps: [Int] = []

    /// Records a change as a step joined to the one before it.
    ///
    /// A step still open when the change comes, as nothing ended the event of its typing, simply takes the change in.
    ///
    /// - Parameter change: Makes the change, registering what undoes it.
    func recordJoinedToPrevious(_ change: () -> Void) {
        guard groupingLevel == 0 else {
            change()
            return
        }
        // The step closes here: left to the event loop, the next key typed could fall into it.
        groupsByEvent = false
        beginUndoGrouping()
        change()
        registerMark()
        endUndoGrouping()
        groupsByEvent = true
    }

    /// Stays with its step both ways: undoing or redoing it registers the opposite.
    private func registerMark() {
        registerUndo(withTarget: self) { manager in
            if manager.isUndoing { manager.undidMarkedStep = true }
            manager.registerMark()
        }
    }

    override func undo() {
        // Nothing to redo: a typed edit dropped the steps these counts are about.
        if !canRedo { joinedSteps = [] }
        undidMarkedStep = false
        super.undo()
        var joined = 0
        while undidMarkedStep, canUndo {
            undidMarkedStep = false
            super.undo()
            joined += 1
        }
        undidMarkedStep = false
        joinedSteps.append(joined)
    }

    override func redo() {
        let joined = joinedSteps.popLast() ?? 0
        super.redo()
        for _ in 0..<joined where canRedo { super.redo() }
    }

    override func removeAllActions() {
        joinedSteps = []
        super.removeAllActions()
    }
}
