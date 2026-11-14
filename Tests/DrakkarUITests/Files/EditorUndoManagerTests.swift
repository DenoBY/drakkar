import Foundation
import Testing

@testable import DrakkarUI

@MainActor
struct EditorUndoManagerTests {
    /// A text kept as the steps made on it, with an undo history of its own.
    @MainActor
    private final class Log {
        let undo = EditorUndoManager()
        var steps: [String] = []

        init() {
            undo.groupsByEvent = false
        }

        private func set(_ new: [String]) {
            let old = steps
            undo.registerUndo(withTarget: self) { $0.set(old) }
            steps = new
        }

        func type(_ word: String) {
            undo.beginUndoGrouping()
            set(steps + [word])
            undo.endUndoGrouping()
        }

        func cleanUp() {
            undo.recordJoinedToPrevious { set(steps + ["cleanup"]) }
            undo.groupsByEvent = false
        }
    }

    @Test("One ⌘Z takes back a cleanup and the step before it, one ⇧⌘Z brings both")
    func joined() {
        let log = Log()
        log.type("a")
        log.type("b")
        log.cleanUp()
        log.undo.undo()
        #expect(log.steps == ["a"])
        log.undo.redo()
        #expect(log.steps == ["a", "b", "cleanup"])
        log.undo.undo()
        #expect(log.steps == ["a"])
    }

    @Test("Steps without a cleanup go one at a time, also after a cleanup")
    func plainSteps() {
        let log = Log()
        log.type("a")
        log.cleanUp()
        log.type("b")
        log.undo.undo()
        #expect(log.steps == ["a", "cleanup"])
        log.undo.undo()
        #expect(log.steps.isEmpty)
        #expect(!log.undo.canUndo)
        log.undo.redo()
        #expect(log.steps == ["a", "cleanup"])
        log.undo.redo()
        #expect(log.steps == ["a", "cleanup", "b"])
        #expect(!log.undo.canRedo)
    }

    @Test("A cleanup with no step before it goes alone")
    func firstStep() {
        let log = Log()
        log.cleanUp()
        log.undo.undo()
        #expect(log.steps.isEmpty)
        log.undo.redo()
        #expect(log.steps == ["cleanup"])
    }

    @Test("Typing after ⌘Z drops Redo, and the count of what was joined with it")
    func typingDropsRedo() {
        let log = Log()
        log.type("a")
        log.cleanUp()
        log.undo.undo()
        log.type("b")
        #expect(!log.undo.canRedo)
        log.type("c")
        log.undo.undo()
        log.undo.redo()
        #expect(log.steps == ["b", "c"])
    }

    @Test("Several presses come back in their order")
    func severalPresses() {
        let log = Log()
        log.type("a")
        log.cleanUp()
        log.type("b")
        log.cleanUp()
        log.undo.undo()
        #expect(log.steps == ["a", "cleanup"])
        log.undo.undo()
        #expect(log.steps.isEmpty)
        log.undo.redo()
        #expect(log.steps == ["a", "cleanup"])
        log.undo.redo()
        #expect(log.steps == ["a", "cleanup", "b", "cleanup"])
    }

    @Test("A step still open takes the cleanup in, with no second step to join")
    func openStep() {
        let log = Log()
        log.type("a")
        log.undo.beginUndoGrouping()
        log.type("b")
        log.cleanUp()
        log.undo.endUndoGrouping()
        log.undo.undo()
        #expect(log.steps == ["a"])
    }
}
