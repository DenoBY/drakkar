// swiftlint:disable:next remote_appkit - wake notifications come only from NSWorkspace
import AppKit
import Network

/// Something on the Mac after which a dropped machine is worth trying at once.
package enum SystemEvent: Sendable, Hashable {
    /// The Mac woke from sleep.
    case didWake
    /// The network path changed: another Wi-Fi, a cable, a VPN.
    case networkChanged
}

/// Where `RemoteHostClient` hears of wake and network changes; tests send their own.
package protocol SystemEventSource: Sendable {
    /// The events from now on, for one listener.
    func events() -> AsyncStream<SystemEvent>
}

/// Wake from `NSWorkspace` and network changes from `NWPathMonitor`.
package struct MacSystemEvents: SystemEventSource {
    package init() {}

    package func events() -> AsyncStream<SystemEvent> {
        let (events, continuation) = AsyncStream.makeStream(of: SystemEvent.self, bufferingPolicy: .bufferingNewest(4))
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            continuation.yield(.didWake)
        }
        let monitor = NWPathMonitor()
        let first = Shared(true)
        monitor.pathUpdateHandler = { path in
            // The first update describes the path as it is, not a change.
            let isFirst = first.withLock { first in
                defer { first = false }
                return first
            }
            if !isFirst, path.status == .satisfied { continuation.yield(.networkChanged) }
        }
        monitor.start(queue: DispatchQueue(label: "dev.drakkar.network-path"))
        let token = ObserverToken(observer)
        continuation.onTermination = { _ in
            center.removeObserver(token.observer)
            monitor.cancel()
        }
        return events
    }
}

/// The observer `NotificationCenter` returned, kept for its removal.
private final class ObserverToken: @unchecked Sendable {
    // Invariant: set once in init and only passed back to `removeObserver`, which is thread-safe.
    let observer: any NSObjectProtocol

    init(_ observer: any NSObjectProtocol) {
        self.observer = observer
    }
}
