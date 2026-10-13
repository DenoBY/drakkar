import AppKit
import DrakkarTerminal
import os

/// Debug windows that show one component alone: `DRAKKAR_HARNESS=<name> Drakkar.app/Contents/MacOS/Drakkar`.
///
/// Each UI task adds its harness in its own file and one `case` here.
enum Harnesses {
    private static let log = Logger(subsystem: "dev.drakkar", category: "app")
    /// Keeps harness windows and their controllers alive.
    private static var open: [AnyObject] = []

    /// Shows the harness named `name`; returns false when there is no such harness.
    static func show(_ name: String, terminalApp: TerminalApp) -> Bool {
        let harness: AnyObject?
        switch name {
        case "transcript":
            harness = TranscriptHarness.open()
        case "terminal":
            let spike = TerminalSpike(app: terminalApp)
            spike.show()
            harness = spike
        case "window":
            let window = WindowHarness(terminalApp: terminalApp)
            window.show()
            harness = window
        case "diff": harness = DiffHarness.open()
        case "git": harness = GitHarness(terminalApp: terminalApp).shown()
        case "review": harness = ReviewHarness.open(terminalApp: terminalApp)
        case "sessions": harness = SessionsHarness(terminalApp: terminalApp).shown()
        case "app": harness = AppScreensHarness(terminalApp: terminalApp).shown()
        default:
            harness = nil
        }
        guard let harness else {
            log.error("No harness named \(name, privacy: .public)")
            return false
        }
        open.append(harness)
        return true
    }
}
