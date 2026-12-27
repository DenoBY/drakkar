import AppKit
import Carbon.HIToolbox
import DrakkarState

extension NSApplication {
    var isRepeatingKey: Bool {
        currentEvent.map { $0.type == .keyDown && $0.isARepeat } == true
    }
}

extension NSEvent {
    /// The key's characters without modifiers as an ASCII-capable layout types them, for matching
    /// shortcuts: ⌘W in the Russian layout gives `w`, not `ц`, as it does for menu items.
    ///
    /// Shift stays applied, so ⇧⌘] gives `}` in any layout.
    package var shortcutCharacters: String? {
        guard let characters = charactersIgnoringModifiers else { return nil }
        // Arrows and F-keys come as the same private-use characters in every layout.
        guard !characters.unicodeScalars.allSatisfy({ $0.isASCII || (0xF700...0xF8FF).contains($0.value) }) else {
            return characters
        }
        return Self.asciiCharacters(keyCode: keyCode, shift: modifierFlags.contains(.shift)) ?? characters
    }

    private static func asciiCharacters(keyCode: UInt16, shift: Bool) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
            let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        var deadKeys: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        let modifiers = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
        let status = bytes.withMemoryRebound(to: UCKeyboardLayout.self, capacity: 1) { layout in
            UCKeyTranslate(
                layout,
                keyCode,
                UInt16(kUCKeyActionDisplay),
                modifiers,
                UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit),
                &deadKeys,
                characters.count,
                &length,
                &characters
            )
        }
        guard status == noErr, length > 0 else { return nil }
        return String(utf16CodeUnits: characters, count: length)
    }

    /// The tree move of an arrow, Home or End press; ⌥↑ and ⌥↓ jump to the ends.
    package var treeKey: TreeKey? {
        let modifiers = modifierFlags.intersection([.command, .control, .option, .shift])
        switch (specialKey, modifiers) {
        case (.upArrow, []): return .up
        case (.downArrow, []): return .down
        case (.leftArrow, []): return .left
        case (.rightArrow, []): return .right
        case (.home, []), (.upArrow, .option): return .first
        case (.end, []), (.downArrow, .option): return .last
        default: return nil
        }
    }
}
