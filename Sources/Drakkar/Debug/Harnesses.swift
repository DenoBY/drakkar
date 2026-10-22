import AppKit
import DrakkarTerminal
import os

/// Debug windows that show one component alone: `DRAKKAR_HARNESS=<name> Drakkar.app/Contents/MacOS/Drakkar`.
///
/// Each UI task adds its harness in its own file and one entry in ``builders``.
enum Harnesses {
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    /// Keeps harness windows and their controllers alive.
    private static var open: [AnyObject] = []

    /// Harness builders by name; each returns the object to keep alive, `nil` when it failed to open.
    private static let builders: [String: (TerminalApp) -> AnyObject?] = [
        "terminal": { app in
            if ProcessInfo.processInfo.environment["DRAKKAR_HARNESS_STATE"] == "claude-like" {
                return ClaudeLikeHarness(app: app).shown()
            }
            let spike = TerminalSpike(app: app)
            spike.show()
            return spike
        },
        "window": { app in
            let window = WindowHarness(terminalApp: app)
            window.show()
            return window
        },
        "transcript": { _ in TranscriptHarness.open() },
        "diff": { _ in DiffHarness.open() },
        "files": { app in FilesHarness.open(terminalApp: app) },
        "git": { app in GitHarness(terminalApp: app).shown() },
        "review": { app in ReviewHarness.open(terminalApp: app) },
        "linked": { app in LinkedHarness.open(terminalApp: app) },
        "agents": { app in AgentWorkspacesHarness.open(terminalApp: app) },
        "sessions": { app in SessionsHarness(terminalApp: app).shown() },
        "app": { app in AppScreensHarness(terminalApp: app).shown() },
    ]

    /// Shows the harness named `name`; returns false when there is no such harness or it failed to open.
    static func show(_ name: String, terminalApp: TerminalApp) -> Bool {
        guard let harness = builders[name]?(terminalApp) else {
            log.error("No harness named \(name, privacy: .public)")
            return false
        }
        open.append(harness)
        shortenWindows()
        snapshotWindow()
        return true
    }

    /// Draws the largest window into the file `DRAKKAR_HARNESS_SNAPSHOT=<file.png>` names.
    ///
    /// It waits `DRAKKAR_HARNESS_SNAPSHOT_AFTER` seconds first, 8 by default. For when screencapture has
    /// no Screen Recording permission; the window's own drawing only: terminals and other Metal layers
    /// come out empty or stale.
    private static func snapshotWindow() {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["DRAKKAR_HARNESS_SNAPSHOT"] else { return }
        let delay = environment["DRAKKAR_HARNESS_SNAPSHOT_AFTER"].flatMap(Double.init) ?? 8
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            let area = { (window: NSWindow) in window.frame.width * window.frame.height }
            let largest = NSApp.windows.filter(\.isVisible).max { area($0) < area($1) }
            guard let view = largest?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else {
                log.error("No window to snapshot")
                return
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            do {
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
            } catch {
                log.error("Snapshot not written: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// `DRAKKAR_WINDOW_HEIGHT=<points>` and `DRAKKAR_WINDOW_WIDTH=<points>`: the harness windows get that
    /// size once they are up, so short lists overflow and show their scrollers.
    private static func shortenWindows() {
        let environment = ProcessInfo.processInfo.environment
        let height = environment["DRAKKAR_WINDOW_HEIGHT"].flatMap(Double.init)
        let width = environment["DRAKKAR_WINDOW_WIDTH"].flatMap(Double.init)
        guard height != nil || width != nil else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            for window in NSApp.windows where window.isVisible {
                var frame = window.frame
                if let height {
                    frame.origin.y = frame.maxY - height
                    frame.size.height = height
                }
                if let width { frame.size.width = width }
                window.setFrame(frame, display: true)
            }
        }
    }
}
