import DrakkarHost
import DrakkarProtocol
import Foundation
import IOKit.ps
import Synchronization

/// What powers this Mac, from its power sources, read again whenever one of them changes.
///
/// The changes come on a run loop of its own thread: the background program runs none on its main thread.
package final class MacPowerSource: PowerSource {
    private let follower = Follower()

    /// Reads the power now and starts following it.
    package init() {
        let thread = Thread { [follower] in follower.run() }
        thread.name = "run.drakkar.power"
        thread.start()
    }

    deinit {
        follower.stop()
    }

    package var current: MachinePower? { follower.current }

    package func changes() -> AsyncStream<Void> { follower.changes() }

    /// What powers the Mac now; `nil` when the system does not tell.
    static func read() -> MachinePower? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        let types = sources.map { source in
            let facts = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return facts?[kIOPSTypeKey] as? String
        }
        return power(sources: types, providing: IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?)
    }

    /// The power as the system tells it; a UPS is no battery: a Mac behind one runs as from the mains.
    ///
    /// - Parameters:
    ///   - sources: The type of each power source beside the mains.
    ///   - providing: The type of the source the Mac draws from now.
    /// - Returns: What powers the Mac.
    static func power(sources: [String?], providing: String?) -> MachinePower {
        guard sources.contains(kIOPSInternalBatteryType) else { return .noBattery }
        return providing == kIOPMBatteryPowerKey ? .battery : .mains
    }
}

/// Follows the power sources on the thread that runs it, which holds it until it is stopped.
private final class Follower: Sendable {
    private struct State {
        var power: MachinePower?
        var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
        var isStopped = false
    }

    private let state = Mutex(State(power: MacPowerSource.read()))
    /// The run loop of the thread; set and read under the lock of `state`.
    private nonisolated(unsafe) var loop: CFRunLoop?

    var current: MachinePower? { state.withLock(\.power) }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { $0.watchers[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.watchers.removeValue(forKey: id) }
        }
        return stream
    }

    func run() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                Unmanaged<Follower>.fromOpaque(context).takeUnretainedValue().changed()
            },
            context
        )?.takeRetainedValue()
        guard let source else { return }
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        let isStopped = state.withLock { state in
            loop = CFRunLoopGetCurrent()
            return state.isStopped
        }
        // Unplugged between the first reading and now.
        changed()
        if !isStopped { CFRunLoopRun() }
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode)
    }

    func stop() {
        let watchers = state.withLock { state in
            state.isStopped = true
            let watchers = Array(state.watchers.values)
            guard let loop else { return watchers }
            // As work of the loop: a stop that comes before it runs would be lost.
            CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(CFRunLoopGetCurrent()) }
            CFRunLoopWakeUp(loop)
            return watchers
        }
        // Outside the lock: the end of each stream takes it.
        for watcher in watchers { watcher.finish() }
    }

    /// The system tells each percent of the charge too: only another source counts.
    private func changed() {
        let power = MacPowerSource.read()
        let watchers = state.withLock { state in
            guard state.power != power else { return [AsyncStream<Void>.Continuation]() }
            state.power = power
            return Array(state.watchers.values)
        }
        for watcher in watchers { watcher.yield() }
    }
}
