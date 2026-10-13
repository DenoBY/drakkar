import AppKit
import GhosttyKit
import os

/// The process-wide libghostty app; every terminal surface belongs to it.
package final class TerminalApp {
    /// The running app, set by ``start(configFile:resourcesDirectory:)``.
    package private(set) static var shared: TerminalApp?

    let handle: ghostty_app_t
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    private init(handle: ghostty_app_t) {
        self.handle = handle
    }

    /// Initialises libghostty once per process and creates the app.
    ///
    /// - Parameters:
    ///   - configFile: Ghostty config written from ``TerminalConfig``.
    ///   - resourcesDirectory: Ghostty's `share/ghostty` folder; `terminfo` must sit next to it.
    /// - Returns: The app, or `nil` when libghostty failed to start.
    @discardableResult
    package static func start(configFile: URL, resourcesDirectory: URL) -> TerminalApp? {
        if let shared { return shared }
        setenv("GHOSTTY_RESOURCES_DIR", resourcesDirectory.path, 1)
        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            log.error("ghostty_init failed")
            return nil
        }
        guard let config = ghostty_config_new() else { return nil }
        configFile.path.withCString { ghostty_config_load_file(config, $0) }
        ghostty_config_finalize(config)

        var runtime = ghostty_runtime_config_s()
        runtime.supports_selection_clipboard = false
        runtime.wakeup_cb = { _ in
            // Called from libghostty's threads: only hop to main here.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { TerminalApp.shared?.tick() }
            }
        }
        runtime.action_cb = { _, _, _ in false }
        runtime.read_clipboard_cb = { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        runtime.confirm_read_clipboard_cb = { _, _, _, _ in }
        runtime.write_clipboard_cb = { _, _, _, _, _ in }
        runtime.close_surface_cb = { _, _ in }

        guard let handle = ghostty_app_new(&runtime, config) else {
            log.error("ghostty_app_new failed")
            return nil
        }
        let app = TerminalApp(handle: handle)
        shared = app
        return app
    }

    func tick() {
        ghostty_app_tick(handle)
    }
}
