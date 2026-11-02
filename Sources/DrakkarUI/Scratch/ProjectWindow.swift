import AppKit

/// The window of a project, which lets something over its project answer for the keyboard and hear the clicks.
final class ProjectWindow: NSWindow {
    /// Answers whether a responder may take the keyboard, so nothing in the project has to know who asks: every
    /// path to the keyboard comes through here.
    var keyboardGate: ((NSResponder?) -> Bool)?
    /// Hears the press of any mouse button before the view under it does.
    var onMouseDown: ((NSEvent) -> Void)?

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let keyboardGate, !keyboardGate(responder) { return false }
        return super.makeFirstResponder(responder)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: onMouseDown?(event)
        default: break
        }
        super.sendEvent(event)
    }
}
