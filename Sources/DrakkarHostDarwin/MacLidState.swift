import CoreGraphics
import DrakkarHost
import DrakkarProtocol
import Foundation
import IOKit
import IOKit.ps
import Synchronization

/// What closing this Mac's lid does, from the power manager's root domain, read again whenever a display or a power
/// source comes or goes: with both connected a MacBook stays awake with its lid closed.
///
/// Its callbacks come on the main run loop and hold it unretained: it lets go of them as it goes.
package final class MacLidState: LidState {
    /// The root domain's property that only a Mac with a lid has: whether the lid is closed now.
    private static let clamshellKey = "AppleClamshellState"
    /// The root domain's property: whether closing the lid sleeps the Mac now.
    private static let causesSleepKey = "AppleClamshellCausesSleep"

    private struct State {
        var lid: MachineLid?
        var watchers: [UUID: AsyncStream<Void>.Continuation] = [:]
    }

    private let state: Mutex<State>
    /// The run loop source of power changes, `nil` when the system gave none; set once in `init`, read in `deinit`.
    private nonisolated(unsafe) var power: CFRunLoopSource?

    /// Reads the lid now and starts following displays and power.
    package init() {
        state = Mutex(State(lid: Self.read()))
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                Unmanaged<MacLidState>.fromOpaque(context).takeUnretainedValue().changed()
            },
            context
        )?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            power = source
        }
        CGDisplayRegisterReconfigurationCallback(Self.displaysChanged, context)
    }

    deinit {
        CGDisplayRemoveReconfigurationCallback(Self.displaysChanged, Unmanaged.passUnretained(self).toOpaque())
        if let power { CFRunLoopRemoveSource(CFRunLoopGetMain(), power, .defaultMode) }
        state.withLock { state in state.watchers.values.forEach { $0.finish() } }
    }

    package var current: MachineLid? {
        state.withLock(\.lid)
    }

    package func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        state.withLock { $0.watchers[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.watchers.removeValue(forKey: id) }
        }
        return stream
    }

    /// The lid as the root domain tells it: no clamshell property, no lid; `nil` when it tells too little.
    ///
    /// - Parameters:
    ///   - clamshell: Its `AppleClamshellState`; `nil` when it is not there.
    ///   - causesSleep: Its `AppleClamshellCausesSleep`, false while a display and power are connected; `nil` when it
    ///     is not there.
    /// - Returns: What closing the lid does.
    static func lid(clamshell: Bool?, causesSleep: Bool?) -> MachineLid? {
        switch (clamshell, causesSleep) {
        case (nil, _): .noLid
        case (_, true?): .sleeps
        case (_, false?): .staysAwake
        case (_, nil): nil
        }
    }

    /// What closing the lid does now; `nil` without a root domain.
    static func read() -> MachineLid? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        func flag(_ key: String) -> Bool? {
            let value = IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)
            return (value?.takeRetainedValue() as? NSNumber)?.boolValue
        }
        return lid(clamshell: flag(clamshellKey), causesSleep: flag(causesSleepKey))
    }

    /// A display came or went: told once at the start of the change and once at its end, only the end counts.
    private static let displaysChanged: CGDisplayReconfigurationCallBack = { _, flags, context in
        guard !flags.contains(.beginConfigurationFlag), let context else { return }
        Unmanaged<MacLidState>.fromOpaque(context).takeUnretainedValue().changed()
    }

    private func changed() {
        let lid = Self.read()
        let watchers = state.withLock { state in
            state.lid = lid
            return Array(state.watchers.values)
        }
        for watcher in watchers { watcher.yield() }
    }
}
