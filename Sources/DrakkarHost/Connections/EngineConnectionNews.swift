import DrakkarModel
import DrakkarProtocol

/// What the engine keeps of the machine's connections between their changes: the deletes whose Undo works, the values
/// forms wrote before their save and what the clients were last told.
struct EngineConnectionNews {
    /// The deleted connections whose Undo works (`HostEngine+ConnectionDeletes`).
    var deletes: EngineConnectionDeletes
    /// The values forms of Settings › Connections wrote before their save (`HostEngine+ConnectionBook`).
    var stagings = EngineConnectionStagings()
    /// The last call of each connection as the clients were last told it.
    var toldCalls: [String: ConnectionCallRecord] = [:]
    /// The server's sign-ins as the clients were last told them, by connection.
    var toldSignIns: [String: ConnectionSignInState] = [:]

    /// - Parameter undoWindow: How long the Undo of a delete works.
    init(undoWindow: Duration) {
        deletes = EngineConnectionDeletes(window: undoWindow)
    }
}
