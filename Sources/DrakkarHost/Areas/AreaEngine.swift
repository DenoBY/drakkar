import DrakkarModel

/// An area takes the engine as `isolated some` protocol of its own, not as an actor of the area's: calls between areas
/// would then be suspension points.
protocol AreaEngine: Actor {
    nonisolated var background: TaskBag { get }
    nonisolated var log: DrakkarLog { get }
}

extension AreaEngine {
    func isolated<Value: Sendable>(_ work: @Sendable (isolated Self) async -> Value) async -> Value {
        await work(self)
    }
}

extension HostEngine: AreaEngine {
    nonisolated var log: DrakkarLog { platform.log }
}
