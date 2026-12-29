import AppKit
import GhosttyKit

extension TerminalView {
    package var onCoveredPress: (() -> Void)? {
        get { elsewhere.onCoveredPress }
        set {
            elsewhere.onCoveredPress = newValue
            if newValue == nil { sendTextComposedUnderCover() }
        }
    }

    var isCovered: Bool { onCoveredPress != nil }

    func coverTakes(keyDown event: NSEvent) -> Bool {
        if event.isARepeat { return isCovered || elsewhere.coveredKeys.contains(event.keyCode) }
        elsewhere.coveredKeys.remove(event.keyCode)
        guard let onCoveredPress else { return false }
        elsewhere.coveredKeys.insert(event.keyCode)
        if !event.modifierFlags.contains(.command) { onCoveredPress() }
        return true
    }

    func coverTakes(keyUp event: NSEvent) -> Bool {
        elsewhere.coveredKeys.remove(event.keyCode) != nil || isCovered
    }

    func coverTakes(modifier keyCode: UInt16, isPressed: Bool) -> Bool {
        let wasTaken = elsewhere.coveredKeys.remove(keyCode) != nil
        guard isPressed else { return wasTaken || isCovered }
        if isCovered { elsewhere.coveredKeys.insert(keyCode) }
        return isCovered
    }

    /// Leaves the app's menu its shortcuts. ⌃↵ and ⌃/ come no other way, and in AppKit they open a menu and beep.
    func coverTakes(equivalent event: NSEvent) -> Bool {
        guard isCovered, focused, event.type == .keyDown, ["\r", "/"].contains(event.charactersIgnoringModifiers),
            event.modifierFlags.intersection([.control, .command]) == .control
        else { return false }
        return coverTakes(keyDown: event)
    }

    func coverTakes(typed text: String, endsComposition: Bool) -> Bool {
        guard let onCoveredPress else { return false }
        if endsComposition { elsewhere.textComposedUnderCover += text } else { onCoveredPress() }
        return true
    }

    func sendTextComposedUnderCover() {
        guard !elsewhere.textComposedUnderCover.isEmpty else { return }
        let text = elsewhere.textComposedUnderCover
        elsewhere.textComposedUnderCover = ""
        sendCommittedText(text, action: GHOSTTY_ACTION_PRESS)
    }
}
