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
        return true
    }

    /// `DRAKKAR_WINDOW_HEIGHT=<points>`: the harness windows get that height once they are up, so
    /// short lists overflow and show their scrollers.
    private static func shortenWindows() {
        guard let height = ProcessInfo.processInfo.environment["DRAKKAR_WINDOW_HEIGHT"].flatMap(Double.init) else {
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            for window in NSApp.windows where window.isVisible {
                var frame = window.frame
                frame.origin.y = frame.maxY - height
                frame.size.height = height
                window.setFrame(frame, display: true)
            }
        }
    }
}
