import AppKit
import DrakkarTerminal
import os

/// Composition root: creates services and stores, opens windows.
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let log = Logger(subsystem: "dev.drakkar", category: "app")
    private let spike = TerminalSpike()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let resources = Self.ghosttyResources() else {
            log.fault("Ghostty resources not found")
            return
        }
        let configFile = FileManager.default.temporaryDirectory.appendingPathComponent("drakkar-ghostty.conf")
        do {
            try TerminalConfig.contents(fontFamily: "JetBrains Mono", fontSize: 13)
                .write(to: configFile, atomically: true, encoding: .utf8)
        } catch {
            log.error("Cannot write terminal config: \(error.localizedDescription)")
        }
        guard TerminalApp.start(configFile: configFile, resourcesDirectory: resources) != nil else { return }
        spike.show()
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
