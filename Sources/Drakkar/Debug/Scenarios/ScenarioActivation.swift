#if DEBUG
import AppKit
import ObjectiveC

/// Tells the app's own requests to become active from macOS making a scenario's launch active by itself, and puts the
/// user's app back in front.
///
/// macOS makes a launch active with no request from it: while a screenshot tool is in front, or when another app's
/// launch left its activation unclaimed. Only a request of the app's own is its fault.
@MainActor
enum ScenarioActivation {
    /// The app's requests to become active since ``watchRequests()``, as the calls were written.
    private(set) static var requests: [String] = []

    private typealias Activate = @convention(c) (AnyObject, Selector) -> Void
    private typealias ActivateIgnoring = @convention(c) (AnyObject, Selector, Bool) -> Void

    /// Counts every `NSApp.activate()` and `activate(ignoringOtherApps:)` from now on; each still goes to macOS.
    static func watchRequests() {
        let activate = NSSelectorFromString("activate")
        if let method = class_getInstanceMethod(NSApplication.self, activate) {
            let original = unsafeBitCast(method_getImplementation(method), to: Activate.self)
            let counting: @convention(block) (AnyObject) -> Void = { app in
                MainActor.assumeIsolated { requests.append("NSApp.activate()") }
                original(app, activate)
            }
            method_setImplementation(method, imp_implementationWithBlock(counting))
        }
        let ignoring = NSSelectorFromString("activateIgnoringOtherApps:")
        if let method = class_getInstanceMethod(NSApplication.self, ignoring) {
            let original = unsafeBitCast(method_getImplementation(method), to: ActivateIgnoring.self)
            let counting: @convention(block) (AnyObject, Bool) -> Void = { app, flag in
                MainActor.assumeIsolated { requests.append("NSApp.activate(ignoringOtherApps: \(flag))") }
                original(app, ignoring, flag)
            }
            method_setImplementation(method, imp_implementationWithBlock(counting))
        }
    }

    /// Hands the front to the app whose window is the frontmost one under the user's eyes, else Finder.
    ///
    /// `NSApp.deactivate()` would not do: macOS then picks no app, and this one stays active.
    ///
    /// - Returns: The name of the app now asked to come forward; `nil` when there is none or it refused.
    static func handFrontBack() -> String? {
        guard let app = appInFrontOfTheUser() else { return nil }
        NSApp.yieldActivation(to: app)
        guard app.activate(from: .current) else { return nil }
        return app.localizedName ?? app.bundleIdentifier ?? "pid \(app.processIdentifier)"
    }

    private static func appInFrontOfTheUser() -> NSRunningApplication? {
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        let windows = listed as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        for window in windows where window[kCGWindowLayer as String] as? Int == 0 {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != own else { continue }
            guard let app = NSRunningApplication(processIdentifier: pid) else { continue }
            if app.activationPolicy == .regular { return app }
        }
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }
}
#endif
