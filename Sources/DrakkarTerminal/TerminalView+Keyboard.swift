import AppKit
import GhosttyKit

// Keyboard and input method handling, ported from Ghostty's SurfaceView_AppKit.swift
// (MIT, pinned commit). The order of calls matters for dead keys and input methods
// (Japanese, Korean, Chinese); keep it in step with Ghostty when updating the pin.
extension TerminalView: NSTextInputClient {
    // MARK: - Key events

    override package func keyDown(with event: NSEvent) {
        if coverTakes(keyDown: event) || !hasMarkedText() && takesKey?(event) == true { return }
        guard let surface else {
            // ↵ under the "Terminal didn't start" strip tries again, as the strip says.
            if surfaceFailed, TerminalInput.isPlainReturn(keyCode: event.keyCode, flags: event.modifierFlags) {
                retryStart()
            } else {
                interpretKeyEvents([event])
            }
            return
        }
        let translationEvent = self.translationEvent(for: event, surface: surface)
        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        // Non-nil while interpretKeyEvents runs: insertText collects text here instead
        // of sending it, so this method sends it with the key that produced it.
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        let hadMarkedText = markedText.length > 0
        // A key that switches the keyboard layout must not reach the terminal.
        let layoutBefore = hadMarkedText ? nil : inputContext?.selectedKeyboardInputSource

        // interpretKeyEvents may route this key to doCommand; it is no longer a
        // key equivalent waiting to be re-sent (see performKeyEquivalent).
        lastPerformKeyEvent = nil
        interpretKeyEvents([translationEvent])

        if !hadMarkedText && layoutBefore != inputContext?.selectedKeyboardInputSource { return }

        syncPreedit(clearIfNeeded: hadMarkedText)
        // A key that ended a composition (e.g. Backspace cancelling Japanese input)
        // belongs to the input method and must not be encoded.
        let composing = markedText.length > 0 || hadMarkedText
        let committed = keyTextAccumulator ?? []

        if hadMarkedText && !committed.isEmpty {
            // The input method committed its text while handling a key that should
            // not itself be encoded; replay only keys that still mean something.
            for text in committed where !TerminalInput.isComposingControlInput(text, composing: composing) {
                sendCommittedText(text, action: action)
            }
            if shouldReplayAfterCommit(translationEvent) {
                sendKey(action, event: event, translationEvent: translationEvent)
            }
            return
        }

        if !committed.isEmpty {
            for text in committed where !TerminalInput.isComposingControlInput(text, composing: composing) {
                sendKey(action, event: event, translationEvent: translationEvent, text: text)
            }
            return
        }

        if TerminalInput.isComposingControlInput(event.characters, composing: composing) { return }
        sendKey(
            action,
            event: event,
            translationEvent: translationEvent,
            text: TerminalInput.characters(of: translationEvent),
            composing: composing
        )
    }

    override package func keyUp(with event: NSEvent) {
        if coverTakes(keyUp: event) { return }
        sendKey(GHOSTTY_ACTION_RELEASE, event: event)
    }

    override package func flagsChanged(with event: NSEvent) {
        guard let modifier = Self.modifierKeys[event.keyCode], !hasMarkedText() else { return }
        var action = GHOSTTY_ACTION_RELEASE
        if TerminalInput.mods(event.modifierFlags).rawValue & modifier.mod.rawValue != 0 {
            // Releasing one side while the other side is held still reports the
            // modifier; only the side whose device bit is set was pressed.
            let sidePressed = modifier.rightMask.map { event.modifierFlags.rawValue & UInt($0) != 0 } ?? true
            if sidePressed { action = GHOSTTY_ACTION_PRESS }
        }
        if coverTakes(modifier: event.keyCode, isPressed: action == GHOSTTY_ACTION_PRESS) { return }
        sendKey(action, event: event)
    }

    /// Modifier key codes, with the device bit of the right-hand keys.
    private static let modifierKeys: [UInt16: (mod: ghostty_input_mods_e, rightMask: Int32?)] = [
        0x39: (GHOSTTY_MODS_CAPS, nil),
        0x38: (GHOSTTY_MODS_SHIFT, nil),
        0x3C: (GHOSTTY_MODS_SHIFT, NX_DEVICERSHIFTKEYMASK),
        0x3B: (GHOSTTY_MODS_CTRL, nil),
        0x3E: (GHOSTTY_MODS_CTRL, NX_DEVICERCTLKEYMASK),
        0x3A: (GHOSTTY_MODS_ALT, nil),
        0x3D: (GHOSTTY_MODS_ALT, NX_DEVICERALTKEYMASK),
        0x37: (GHOSTTY_MODS_SUPER, nil),
        0x36: (GHOSTTY_MODS_SUPER, NX_DEVICERCMDKEYMASK),
    ]

    /// Handles Command and Control keys before the menu sees them.
    ///
    /// Terminal bindings (⌘C, ⌘V, ⌘+…) run here; ⌘V of an image or files the terminal
    /// cannot paste goes past libghostty (`pasteBeyondText`). Other ⌘/⌃ keys go to the menu
    /// first; when nothing takes them, AppKit calls doCommand and the key is sent
    /// back through `NSApp.sendEvent` so keyDown can encode it. The event timestamp
    /// identifies that second pass.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused, let surface, !isCovered else { return coverTakes(equivalent: event) }

        if isBinding(event, surface: surface) {
            noteScrollKey(event)
            if isPasteKey(event), pasteBeyondText() { return true }
            keyDown(with: event)
            return true
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            // ⌃Return goes to the program instead of opening the context menu.
            guard event.modifierFlags.contains(.control) else { return false }
            equivalent = "\r"
        case "/":
            // ⌃/ beeps in AppKit; send it as ⌃_ like other terminals.
            guard event.modifierFlags.contains(.control),
                event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
            else { return false }
            equivalent = "_"
        default:
            guard let resent = resentEquivalent(event) else { return false }
            equivalent = resent
        }

        guard
            let finalEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: event.locationInWindow,
                modifierFlags: event.modifierFlags,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: equivalent,
                charactersIgnoringModifiers: equivalent,
                isARepeat: event.isARepeat,
                keyCode: event.keyCode
            )
        else { return false }
        keyDown(with: finalEvent)
        return true
    }

    /// The characters of a ⌘/⌃ key on its second pass, or `nil` on the first pass,
    /// which only records the event and lets the menu try it.
    private func resentEquivalent(_ event: NSEvent) -> String? {
        // AppKit sends synthetic events with a zero timestamp (⌘. as cancel).
        if event.timestamp == 0 { return nil }
        guard !event.modifierFlags.isDisjoint(with: [.command, .control]) else {
            lastPerformKeyEvent = nil
            return nil
        }
        if let last = lastPerformKeyEvent {
            lastPerformKeyEvent = nil
            if last == event.timestamp { return event.characters ?? "" }
        }
        lastPerformKeyEvent = event.timestamp
        return nil
    }

    /// Swallows unhandled commands (no beep) and re-sends a ⌘/⌃ key nobody took.
    override package func doCommand(by selector: Selector) {
        if let lastPerformKeyEvent, let current = NSApp.currentEvent, lastPerformKeyEvent == current.timestamp {
            NSApp.sendEvent(current)
        }
    }

    // MARK: - NSTextInputClient

    package func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    package func markedRange() -> NSRange {
        markedText.length > 0 ? NSRange(location: 0, length: markedText.length) : NSRange()
    }

    package func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    package func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if isCovered, !hasMarkedText() { return }
        switch string {
        case let attributed as NSAttributedString: markedText = NSMutableAttributedString(attributedString: attributed)
        case let plain as String: markedText = NSMutableAttributedString(string: plain)
        default: return
        }
        // Outside keyDown (e.g. switching layouts mid-composition) nobody else will sync.
        if keyTextAccumulator == nil { syncPreedit() }
    }

    package func unmarkText() {
        guard markedText.length > 0 else { return }
        markedText.mutableString.setString("")
        syncPreedit()
    }

    package func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    package func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
        -> NSAttributedString?
    {
        guard let surface, range.length > 0 else { return nil }
        // macOS asks for ranges that rarely match the selection; Ghostty answers with
        // the selection in every case, which is what dictionary lookup expects.
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text else { return nil }
        return NSAttributedString(string: String(cString: bytes))
    }

    package func characterIndex(for point: NSPoint) -> Int {
        0
    }

    /// Where the input method puts its candidate window: at the terminal cursor.
    package func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return NSRect(origin: frame.origin, size: .zero) }
        var x = 0.0
        var y = 0.0
        var width = Double(cellSize.width)
        var height = Double(cellSize.height)
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        if range.length == 0, width > 0 {
            // Dictation places its indicator at a zero-width caret.
            width = 0
            x += Double(cellSize.width) * Double(range.location + range.length)
        }
        // libghostty measures from the top-left corner; AppKit from the bottom-left.
        let viewRect = NSRect(
            x: surfaceFrame.minX + x,
            y: surfaceFrame.maxY - y,
            width: width,
            height: max(height, Double(cellSize.height))
        )
        let windowRect = convert(viewRect, to: nil)
        return window?.convertToScreen(windowRect) ?? windowRect
    }

    package func insertText(_ string: Any, replacementRange: NSRange) {
        // Text without a current event is not typed input.
        guard NSApp.currentEvent != nil else { return }
        let characters: String
        switch string {
        case let attributed as NSAttributedString:
            characters = attributed.string
        case let plain as NSString:
            characters = joinSurrogates(plain)
        default:
            return
        }

        let endsComposition = hasMarkedText()
        unmarkText()
        if coverTakes(typed: characters, endsComposition: endsComposition) { return }
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(characters)
            return
        }
        // Committed text (input methods, dictation) is typed input, never a paste.
        if !characters.isEmpty { sendCommittedText(characters, action: GHOSTTY_ACTION_PRESS) }
    }

    // MARK: - Helpers

    /// The event with modifiers libghostty uses for translation, e.g. without Option
    /// when Option acts as Meta.
    private func translationEvent(for event: NSEvent, surface: ghostty_surface_t) -> NSEvent {
        let translationMods = TerminalInput.flags(
            ghostty_surface_key_translation_mods(surface, TerminalInput.mods(event.modifierFlags))
        )
        // Hidden device bits in the original flags matter for dead keys, so only the
        // four translatable modifiers are changed.
        var flags = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translationMods.contains(flag) { flags.insert(flag) } else { flags.remove(flag) }
        }
        // The original event must be reused when nothing changed: Korean input breaks
        // with a copy.
        guard flags != event.modifierFlags else { return event }
        return NSEvent.keyEvent(
            with: event.type,
            location: event.locationInWindow,
            modifierFlags: flags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: event.characters(byApplyingModifiers: flags) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) ?? event
    }

    private func isBinding(_ event: NSEvent, surface: ghostty_surface_t) -> Bool {
        var key = TerminalInput.keyEvent(event, action: GHOSTTY_ACTION_PRESS)
        var flags = ghostty_binding_flags_e(0)
        return (event.characters ?? "").withCString { pointer in
            key.text = pointer
            return ghostty_surface_key_is_binding(surface, key, &flags)
        }
    }

    /// Whether a bound key is ⌘V, by character or by position: Settings can bind it either way.
    private func isPasteKey(_ event: NSEvent) -> Bool {
        let vKeyCode: UInt16 = 0x09  // kVK_ANSI_V
        return event.charactersIgnoringModifiers == "v" || event.keyCode == vKeyCode
    }

    @discardableResult
    private func sendKey(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }
        let isPress = action != GHOSTTY_ACTION_RELEASE
        if isPress, !composing { tellTyped(text, event) }
        var key = TerminalInput.keyEvent(event, action: action, translationFlags: translationEvent?.modifierFlags)
        key.composing = composing
        guard let text = TerminalInput.keyEventText(text) else { return ghostty_surface_key(surface, key) }
        return text.withCString { pointer in
            key.text = pointer
            return ghostty_surface_key(surface, key)
        }
    }

    private func tellTyped(_ text: String?, _ event: NSEvent) {
        if let key = TerminalInput.answerKey(event, text: text) {
            onEvent?(.answerKeyPressed(key))
        } else if TerminalInput.entersText(text, flags: event.modifierFlags) {
            onEvent?(.textEntered)
        }
    }

    /// Sends text an input method committed, as a key event without a physical key.
    func sendCommittedText(_ text: String, action: ghostty_input_action_e) {
        guard let surface else { return }
        onEvent?(.textEntered)
        var key = ghostty_input_key_s()
        key.action = action
        key.mods = GHOSTTY_MODS_NONE
        key.consumed_mods = GHOSTTY_MODS_NONE
        text.withCString { pointer in
            key.text = pointer
            _ = ghostty_surface_key(surface, key)
        }
    }

    /// Arrow keys still move the cursor after they commit a composition; plain ←
    /// does not, because Korean input methods already leave the caret in place.
    private func shouldReplayAfterCommit(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 0x7D, 0x7C, 0x7E: return true  // down, right, up
        case 0x7B: return !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])  // left
        default: return false
        }
    }

    /// Sends the marked text to libghostty as preedit, or clears it.
    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let text = markedText.string
            text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    /// Joins an emoji split by the character palette into two surrogate halves.
    private func joinSurrogates(_ string: NSString) -> String {
        guard string.length == 1 else {
            leadSurrogate = nil
            return string as String
        }
        let unit = string.character(at: 0)
        if UTF16.isLeadSurrogate(unit) {
            leadSurrogate = unit
            return ""
        }
        if UTF16.isTrailSurrogate(unit) {
            defer { leadSurrogate = nil }
            guard let lead = leadSurrogate else { return "" }
            return String(decoding: [lead, unit], as: UTF16.self)
        }
        leadSurrogate = nil
        return string as String
    }
}
