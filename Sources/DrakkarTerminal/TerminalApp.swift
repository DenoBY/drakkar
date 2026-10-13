import AppKit
import GhosttyKit
import os

/// Why the terminal engine could not start.
package enum TerminalError: Error, Equatable {
    /// `ghostty_init` failed; libghostty cannot run in this process.
    case libraryInitFailed
    /// The configuration file could not be written.
    case configWriteFailed(String)
    /// libghostty rejected the configuration or the runtime.
    case appCreationFailed
}

/// The process-wide libghostty app; every ``TerminalView`` belongs to one.
///
/// Create it once in the composition root and pass it to the views that need it.
/// It must outlive its views: each view keeps a strong reference.
package final class TerminalApp {
    let handle: ghostty_app_t
    private let router: CallbackRouter
    private static let log = Logger(subsystem: "dev.drakkar", category: "terminal")

    /// Starts libghostty with a configuration built by Drakkar.
    ///
    /// - Parameters:
    ///   - configuration: Fonts and behaviour from Settings; colours come from the theme.
    ///   - resourcesDirectory: Ghostty's `share/ghostty` folder; `terminfo` must sit next to it.
    /// - Throws: ``TerminalError`` when libghostty cannot start.
    package init(configuration: TerminalConfiguration, resourcesDirectory: URL) throws(TerminalError) {
        // Shell integration and terminfo are found through this variable, so it must be
        // set before libghostty reads its environment.
        setenv("GHOSTTY_RESOURCES_DIR", resourcesDirectory.path, 1)
        guard Self.libraryReady else { throw .libraryInitFailed }

        let config = try Self.makeConfig(configuration)
        // The app clones the config it is given, so ours is freed in every case.
        defer { ghostty_config_free(config) }
        router = CallbackRouter()

        var runtime = ghostty_runtime_config_s()
        runtime.userdata = Unmanaged.passUnretained(router).toOpaque()
        runtime.supports_selection_clipboard = false
        runtime.wakeup_cb = { userdata in GhosttyCallbacks.wakeup(userdata) }
        runtime.action_cb = { app, target, action in GhosttyCallbacks.action(app, target: target, action: action) }
        runtime.read_clipboard_cb = { userdata, location, state, mimes, count, list in
            let mimes = GhosttyCallbacks.strings(mimes, count: count)
            return GhosttyCallbacks.readClipboard(userdata, location, state, mimes: mimes, listAvailable: list)
        }
        runtime.confirm_read_clipboard_cb = { userdata, _, state, _ in
            GhosttyCallbacks.confirmReadClipboard(userdata, state)
        }
        runtime.write_clipboard_cb = { userdata, location, contents, count, confirm in
            GhosttyCallbacks.writeClipboard(userdata, location, contents, count, confirm)
        }
        runtime.close_surface_cb = { userdata, processAlive in
            GhosttyCallbacks.closeSurface(userdata, processAlive: processAlive)
        }

        guard let handle = ghostty_app_new(&runtime, config) else { throw .appCreationFailed }
        self.handle = handle
        router.app = self
        ghostty_app_set_focus(handle, NSApp.isActive)
        ghostty_app_set_color_scheme(handle, GHOSTTY_COLOR_SCHEME_DARK)
        observeSystem()
    }

    isolated deinit {
        ghostty_app_free(handle)
    }

    /// Applies new settings to the app and every open terminal.
    ///
    /// - Throws: ``TerminalError`` when the new configuration cannot be built.
    package func update(configuration: TerminalConfiguration) throws(TerminalError) {
        let config = try Self.makeConfig(configuration)
        // The app and its surfaces copy what they need during the update.
        defer { ghostty_config_free(config) }
        ghostty_app_update_config(handle, config)
    }

    func tick() {
        ghostty_app_tick(handle)
    }

    func register(_ view: TerminalView, surface: ghostty_surface_t) {
        router.register(view, surface: surface)
    }

    func unregister(surface: ghostty_surface_t) {
        router.unregister(surface: surface)
    }

    // MARK: - Configuration

    /// Runs `ghostty_init` once per process, whatever the number of apps.
    private static let libraryReady: Bool =
        ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS

    /// libghostty only loads configuration from files, so the text goes through a
    /// private temporary file that is removed right after loading.
    private static func makeConfig(_ configuration: TerminalConfiguration) throws(TerminalError) -> ghostty_config_t {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("drakkar-ghostty-\(UUID().uuidString).conf")
        do {
            try configuration.ghosttyConfig.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            throw .configWriteFailed(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: file) }

        guard let config = ghostty_config_new() else { throw .appCreationFailed }
        file.path.withCString { ghostty_config_load_file(config, $0) }
        ghostty_config_finalize(config)
        logDiagnostics(config)
        return config
    }

    private static func logDiagnostics(_ config: ghostty_config_t) {
        for index in 0..<ghostty_config_diagnostics_count(config) {
            let diagnostic = ghostty_config_get_diagnostic(config, index)
            guard let message = diagnostic.message else { continue }
            log.error("Terminal config: \(String(cString: message), privacy: .public)")
        }
    }

    // MARK: - System notifications

    private func observeSystem() {
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(keyboardLayoutChanged),
            name: NSTextInputContext.keyboardSelectionDidChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(appActivated),
            name: NSApplication.didBecomeActiveNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(appDeactivated),
            name: NSApplication.didResignActiveNotification,
            object: nil
        )
    }

    // libghostty caches the keyboard layout to translate keys; switching to
    // Russian and back must reload it.
    @objc private func keyboardLayoutChanged() {
        ghostty_app_keyboard_changed(handle)
    }

    @objc private func appActivated() {
        ghostty_app_set_focus(handle, true)
    }

    @objc private func appDeactivated() {
        ghostty_app_set_focus(handle, false)
    }
}

/// Finds the main-actor objects that libghostty callbacks are about.
///
/// libghostty gets an unretained pointer to it as app userdata. It outlives the
/// `ghostty_app_t` (released after `ghostty_app_free`), so a callback can always
/// dereference it; the app and views it points to are weak and may be gone by the
/// time the hop to main runs.
final class CallbackRouter {
    weak var app: TerminalApp?
    private var views: [UInt: WeakView] = [:]

    private struct WeakView {
        weak var view: TerminalView?
    }

    func register(_ view: TerminalView, surface: ghostty_surface_t) {
        views[UInt(bitPattern: surface)] = WeakView(view: view)
    }

    func unregister(surface: ghostty_surface_t) {
        views[UInt(bitPattern: surface)] = nil
    }

    func view(for surface: UInt) -> TerminalView? {
        views[surface]?.view
    }
}
