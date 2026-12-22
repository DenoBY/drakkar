import AppKit
import DrakkarModel
import GhosttyKit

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
@MainActor
package final class TerminalApp {
    let handle: ghostty_app_t
    /// Secure Keyboard Entry for the terminals' password prompts.
    let secureInput = SecureInput(appIsActive: NSApp.isActive)
    private let token = AppToken()
    /// Whether terminals draw while other windows cover their window, for scenarios and harnesses, which run
    /// behind the user's apps; the app itself stops drawing them. libghostty reports where the screen is in the
    /// scrollback, and searches new output, only as it draws.
    package var drawsCoveredWindows = false
    /// The configuration libghostty loaded last, in Ghostty's file syntax: what the terminals run with.
    package private(set) var loadedConfig: String
    private static let log = DrakkarLog(.terminal)

    /// libghostty's version as its build named it, such as `1.4.1-dev+<commit>`: static data, readable before
    /// libghostty starts.
    package static var engineVersion: String {
        let info = ghostty_info()
        guard info.version_len > 0 else { return "unknown" }
        let bytes = UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len))
        return String(bytes: bytes, encoding: .utf8) ?? "unknown"
    }

    /// Starts libghostty with a configuration built by Drakkar.
    ///
    /// - Parameters:
    ///   - configuration: Fonts and behaviour from Settings; colours come from the theme.
    ///   - resourcesDirectory: Ghostty's `share/ghostty` folder; `terminfo` must sit next to it.
    /// - Throws: ``TerminalError`` when libghostty cannot start.
    package init(configuration: TerminalConfiguration, resourcesDirectory: URL) throws(TerminalError) {
        // Shell integration and terminfo are found through this variable, so it must be
        // set before libghostty reads its environment.
        // swiftlint:disable:next process_environment - right before libghostty starts
        setenv("GHOSTTY_RESOURCES_DIR", resourcesDirectory.path, 1)
        guard Self.libraryReady else { throw .libraryInitFailed }

        let config = try Self.makeConfig(configuration)
        // The app clones the config it is given, so ours is freed in every case.
        defer { ghostty_config_free(config) }

        var runtime = Self.runtime(userdata: Unmanaged.passUnretained(token).toOpaque())

        guard let handle = ghostty_app_new(&runtime, config) else { throw .appCreationFailed }
        self.handle = handle
        loadedConfig = configuration.ghosttyConfig
        token.app = self
        ghostty_app_set_focus(handle, NSApp.isActive)
        ghostty_app_set_color_scheme(handle, GHOSTTY_COLOR_SCHEME_DARK)
        observeSystem()
    }

    // `@MainActor` on the class is spelled out, not left to the module default: Swift 6.3 with
    // `-enable-testing` in release loses that default when a test target reads the class and then
    // rejects this deinit. Drop it once such a build passes without.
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
        loadedConfig = configuration.ghosttyConfig
    }

    func tick() {
        ghostty_app_tick(handle)
    }

    // MARK: - Configuration

    /// The callbacks libghostty calls from any thread.
    ///
    /// Built outside the main actor: closures written in an isolated context would inherit its isolation and trap
    /// when called off main.
    nonisolated static func runtime(userdata: UnsafeMutableRawPointer) -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: userdata,
            supports_selection_clipboard: false,
            wakeup_cb: { userdata in GhosttyCallbacks.wakeup(userdata) },
            action_cb: { app, target, action in GhosttyCallbacks.action(app, target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, count, list in
                let mimes = GhosttyCallbacks.strings(mimes, count: count)
                return GhosttyCallbacks.readClipboard(userdata, location, state, mimes: mimes, listAvailable: list)
            },
            confirm_read_clipboard_cb: { userdata, _, state, _ in
                GhosttyCallbacks.confirmReadClipboard(userdata, state)
            },
            write_clipboard_cb: { userdata, location, contents, count, confirm in
                GhosttyCallbacks.writeClipboard(userdata, location, contents, count, confirm)
            },
            close_surface_cb: { userdata, processAlive in
                GhosttyCallbacks.closeSurface(userdata, processAlive: processAlive)
            }
        )
    }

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
            throw .configWriteFailed(ErrorText.of(error))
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
            log.error("Terminal config has a problem", detail: String(cString: diagnostic.message))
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
        secureInput.appActiveChanged(true)
    }

    @objc private func appDeactivated() {
        ghostty_app_set_focus(handle, false)
        secureInput.appActiveChanged(false)
    }
}

/// The app's userdata for libghostty: a stable object that outlives the app.
///
/// The app owns it, and it is released only after `ghostty_app_free` returns, so a
/// wakeup in flight can always dereference it; `app` is `nil` once the app is gone.
final class AppToken {
    weak var app: TerminalApp?

    nonisolated static func from(_ userdata: UnsafeMutableRawPointer?) -> AppToken? {
        userdata.map { Unmanaged<AppToken>.fromOpaque($0).takeUnretainedValue() }
    }
}
