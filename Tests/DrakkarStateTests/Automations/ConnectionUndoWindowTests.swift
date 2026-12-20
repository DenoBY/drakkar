import DrakkarModel
import Testing

@testable import DrakkarState

/// The engine keeps a deleted connection's Undo for as long as the notice that offers it shows its actions.
struct ConnectionUndoWindowTests {
    @Test("The engine's Undo of a deleted connection lasts the notices' action window")
    func undoLastsTheNotice() {
        #expect(RemovedConnection.undoWindow == Notice.actionWindow)
        #expect(ConnectionsStore.undoWindow == RemovedConnection.undoWindow)
    }
}
