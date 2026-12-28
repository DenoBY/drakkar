import AppKit
import CoreGraphics

nonisolated enum MacInput {
    private static let kCGAnyInputEventType: UInt32 = ~0

    static let sinceLast: @Sendable () -> Duration = {
        guard let anyInput = CGEventType(rawValue: kCGAnyInputEventType) else { return .zero }
        return .seconds(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput))
    }

    /// Returns once the user touches a key or the mouse, or the task is cancelled.
    ///
    /// Keys are heard in Drakkar's own windows alone: elsewhere macOS asks the user's leave for them.
    @Sendable
    static func next() async {
        for await _ in await inputs() { return }
    }

    @MainActor
    private static func inputs() -> AsyncStream<Void> {
        let (stream, heard) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let mouse: NSEvent.EventTypeMask = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseDragged, .scrollWheel,
        ]
        let monitors = [
            NSEvent.addLocalMonitorForEvents(matching: mouse.union([.keyDown, .flagsChanged])) { event in
                heard.yield()
                return event
            },
            NSEvent.addGlobalMonitorForEvents(matching: mouse) { _ in heard.yield() },
        ]
        let kept = KeptMonitors(monitors.compactMap(\.self))
        heard.onTermination = { _ in Task { @MainActor in kept.remove() } }
        return stream
    }
}

@MainActor
private final class KeptMonitors {
    private var monitors: [Any]

    init(_ monitors: [Any]) {
        self.monitors = monitors
    }

    func remove() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }
}
