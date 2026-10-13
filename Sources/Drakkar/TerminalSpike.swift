import AppKit
import DrakkarTerminal

/// A plain window with one terminal, used to check libghostty end to end.
final class TerminalSpike {
    private var window: NSWindow?

    func show() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Drakkar"
        let terminal = TerminalView(workingDirectory: FileManager.default.homeDirectoryForCurrentUser)
        window.contentView = terminal
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(terminal)
        self.window = window
    }
}
