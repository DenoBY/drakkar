import AppKit
import DrakkarUI
import IOKit
import IOKit.ps

/// What closing this Mac's lid does, read from the power manager and read again whenever a display or a power source
/// comes or goes: with both connected, a MacBook stays awake with its lid closed.
@MainActor
final class MacLid {
    /// The power manager's property that only a Mac with a lid has: whether the lid is closed now.
    private static let clamshellKey = "AppleClamshellState"
    /// The power manager's property: whether closing the lid sleeps the Mac now.
    private static let causesSleepKey = "AppleClamshellCausesSleep"

    private let changed: (AwakeNow.Lid) -> Void
    private var displays: (any NSObjectProtocol)?
    private var power: CFRunLoopSource?

    /// Reads the lid now, then calls `changed` with it whenever a display or a power source changes.
    init(changed: @escaping (AwakeNow.Lid) -> Void) {
        self.changed = changed
        displays = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tell() }
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource(
            { context in
                guard let context else { return }
                MainActor.assumeIsolated { Unmanaged<MacLid>.fromOpaque(context).takeUnretainedValue().tell() }
            },
            context
        )?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            power = source
        }
    }

    isolated deinit {
        if let displays { NotificationCenter.default.removeObserver(displays) }
        if let power { CFRunLoopRemoveSource(CFRunLoopGetMain(), power, .defaultMode) }
    }

    /// What closing the lid does now.
    static func read() -> AwakeNow.Lid {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return .unknown }
        defer { IOObjectRelease(root) }
        func flag(_ key: String) -> Bool? {
            let value = IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)
            return (value?.takeRetainedValue() as? NSNumber)?.boolValue
        }
        return AwakeNow.Lid(clamshell: flag(clamshellKey), causesSleep: flag(causesSleepKey))
    }

    private func tell() {
        changed(Self.read())
    }
}
