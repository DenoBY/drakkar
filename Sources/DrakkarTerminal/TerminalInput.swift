import AppKit
import DrakkarModel
import GhosttyKit

/// Conversions between AppKit input and libghostty's C input types, after Ghostty's
/// own macOS app (`Ghostty.Input.swift`, `NSEvent+Extension.swift`).
enum TerminalInput {
    static func mods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

        // Sided modifiers only exist in the device-dependent bits of the raw value.
        let raw = flags.rawValue
        if raw & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(mods)
    }

    static func flags(_ mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    /// A key event without text; the caller sets `text` for as long as its C string lives.
    static func keyEvent(
        _ event: NSEvent,
        action: ghostty_input_action_e,
        translationFlags: NSEvent.ModifierFlags? = nil
    ) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(event.keyCode)
        key.text = nil
        key.composing = false
        key.mods = mods(event.modifierFlags)
        // macOS does not say which modifiers produced the text. Control and Command
        // never do; assume every other held modifier did (Ghostty's heuristic).
        key.consumed_mods = mods((translationFlags ?? event.modifierFlags).subtracting([.control, .command]))
        key.unshifted_codepoint = 0
        if event.type == .keyDown || event.type == .keyUp,
            let scalar = event.characters(byApplyingModifiers: [])?.unicodeScalars.first
        {
            key.unshifted_codepoint = scalar.value
        }
        return key
    }

    /// The text to attach to a key event, or `nil` when libghostty must encode the key itself.
    static func characters(of event: NSEvent) -> String? {
        guard let characters = event.characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            // libghostty encodes control characters from the key and its modifiers.
            if scalar.value < 0x20 {
                return event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.control))
            }
            // Function keys arrive as private-use characters; they are not text.
            if (0xF700...0xF8FF).contains(scalar.value) { return nil }
        }
        return characters
    }

    /// The string as key event text: `nil` when empty or starting with a control character.
    static func keyEventText(_ text: String?) -> String? {
        guard let text, let scalar = text.unicodeScalars.first else { return nil }
        return scalar.value < 0x20 || scalar.value == 0x7F ? nil : text
    }

    static func entersText(_ text: String?, flags: NSEvent.ModifierFlags) -> Bool {
        keyEventText(text) != nil && flags.isDisjoint(with: [.command, .control])
    }

    static func answerKey(_ event: NSEvent, text: String?) -> TerminalKey? {
        let escapeKey: UInt16 = 0x35
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if isPlainReturn(keyCode: event.keyCode, flags: flags) { return .enter }
        if event.keyCode == escapeKey, flags.isEmpty { return .escape }
        if flags == .control, event.charactersIgnoringModifiers == "c" { return .controlC }
        guard entersText(text, flags: flags), let text, text.count == 1, let digit = Int(text) else { return nil }
        return .digit(digit)
    }

    /// Whether a lone C0 control character arrived while an input method is composing:
    /// it belongs to the input method, not to the terminal.
    static func isComposingControlInput(_ text: String?, composing: Bool) -> Bool {
        guard composing, let text else { return false }
        let scalars = text.unicodeScalars
        guard let scalar = scalars.first, scalars.count == 1 else { return false }
        return scalar.value < 0x20
    }

    /// Whether the key is Return or keypad Enter with no ⌘, ⌥, ⌃ or ⇧ held.
    static func isPlainReturn(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let returnKey: UInt16 = 0x24
        let keypadEnter: UInt16 = 0x4C
        return [returnKey, keypadEnter].contains(keyCode)
            && flags.isDisjoint(with: [.command, .option, .control, .shift])
    }

    /// Whether the key is one the terminal's scroll bindings use: Home, End, Page Up, Page Down, ↑ and ↓
    /// (with ⌘ they scroll or jump between prompts; ⌘C, ⌘V and the font keys leave the screen).
    static func isScrollKey(keyCode: UInt16) -> Bool {
        let home: UInt16 = 0x73
        let end: UInt16 = 0x77
        let pageUp: UInt16 = 0x74
        let pageDown: UInt16 = 0x79
        let up: UInt16 = 0x7E
        let down: UInt16 = 0x7D
        return [home, end, pageUp, pageDown, up, down].contains(keyCode)
    }

    /// AppKit numbers buttons from 0 (left, right, middle, 4…11); libghostty's enum
    /// lists them in the same order after `UNKNOWN`.
    static func mouseButton(_ buttonNumber: Int) -> ghostty_input_mouse_button_e {
        let last = Int(GHOSTTY_MOUSE_ELEVEN.rawValue - GHOSTTY_MOUSE_LEFT.rawValue)
        guard (0...last).contains(buttonNumber) else { return GHOSTTY_MOUSE_UNKNOWN }
        return ghostty_input_mouse_button_e(GHOSTTY_MOUSE_LEFT.rawValue + UInt32(buttonNumber))
    }

    /// Packs precision and momentum the way libghostty's `ScrollMods` expects:
    /// bit 0 precision, bits 1–3 momentum phase.
    static func scrollMods(_ event: NSEvent) -> ghostty_input_scroll_mods_t {
        let momentum: ghostty_input_mouse_momentum_e =
            switch event.momentumPhase {
            case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN
            case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY
            case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED
            case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED
            case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED
            case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
            default: GHOSTTY_MOUSE_MOMENTUM_NONE
            }
        let precision: Int32 = event.hasPreciseScrollingDeltas ? 1 : 0
        return precision | Int32(momentum.rawValue) << 1
    }

    static func cursor(_ shape: UInt32) -> NSCursor {
        cursors[shape] ?? .arrow
    }

    private static let cursors: [UInt32: NSCursor] = {
        let groups: [(NSCursor, [ghostty_action_mouse_shape_e])] = [
            (.iBeam, [GHOSTTY_MOUSE_SHAPE_TEXT]),
            (.iBeamCursorForVerticalLayout, [GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT]),
            (.pointingHand, [GHOSTTY_MOUSE_SHAPE_POINTER]),
            (.crosshair, [GHOSTTY_MOUSE_SHAPE_CROSSHAIR, GHOSTTY_MOUSE_SHAPE_CELL]),
            (.openHand, [GHOSTTY_MOUSE_SHAPE_GRAB]),
            (.closedHand, [GHOSTTY_MOUSE_SHAPE_GRABBING, GHOSTTY_MOUSE_SHAPE_MOVE, GHOSTTY_MOUSE_SHAPE_ALL_SCROLL]),
            (.contextualMenu, [GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU]),
            (.dragCopy, [GHOSTTY_MOUSE_SHAPE_COPY]),
            (.dragLink, [GHOSTTY_MOUSE_SHAPE_ALIAS]),
            (.operationNotAllowed, [GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED, GHOSTTY_MOUSE_SHAPE_NO_DROP]),
            (
                .resizeLeftRight,
                [
                    GHOSTTY_MOUSE_SHAPE_COL_RESIZE, GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_E_RESIZE,
                    GHOSTTY_MOUSE_SHAPE_W_RESIZE,
                ]
            ),
            (
                .resizeUpDown,
                [
                    GHOSTTY_MOUSE_SHAPE_ROW_RESIZE, GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_N_RESIZE,
                    GHOSTTY_MOUSE_SHAPE_S_RESIZE,
                ]
            ),
        ]
        var cursors: [UInt32: NSCursor] = [:]
        for (cursor, shapes) in groups {
            for shape in shapes { cursors[shape.rawValue] = cursor }
        }
        return cursors
    }()
}

extension String {
    /// Escapes characters a shell would interpret, for inserting paths into a prompt.
    var shellEscaped: String {
        var result = ""
        for character in self {
            if "\\ ()[]{}<>\"'`!#$&;|*?\t".contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }
}
