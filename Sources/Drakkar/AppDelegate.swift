import AppKit
import DrakkarCore
import DrakkarTerminal
import os

/// Composition root: creates services and stores, opens windows.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "dev.drakkar", category: "app")
    private var spike: TerminalSpike?

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let resources = Self.ghosttyResources() else {
            log.fault("Ghostty resources not found")
            return
        }
        let terminalApp: TerminalApp
        do {
            terminalApp = try TerminalApp(
                configuration: TerminalConfiguration(settings: Settings()),
                resourcesDirectory: resources
            )
        } catch {
            log.fault("Terminal failed to start: \(String(describing: error), privacy: .public)")
            return
        }
        let spike = TerminalSpike(app: terminalApp)
        spike.show()
        self.spike = spike
        NSApp.activate()
    }

    /// `Contents/Resources/ghostty` in the bundle, `Vendor/ghostty-resources/ghostty` in `swift run`.
    private static func ghosttyResources() -> URL? {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("ghostty")
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Vendor/ghostty-resources/ghostty")
        return [bundled, source].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
}
