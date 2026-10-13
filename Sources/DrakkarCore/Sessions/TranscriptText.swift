import Foundation

/// Text cleanup shared by the transcript parser and the session summary.
enum TranscriptText {
    /// Removes ANSI escape sequences and control characters except tab and newline.
    ///
    /// Tool output in the JSONL keeps the raw bytes a TUI printed; drawn as is they show up as garbage.
    static func sanitize(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isControl) else { return text }
        var out = String.UnicodeScalarView()
        var scalars = text.unicodeScalars.makeIterator()
        var next = scalars.next()
        while let scalar = next {
            next = scalars.next()
            if scalar == "\u{1B}" {
                next = skipEscape(after: next, in: &scalars)
            } else if !isControl(scalar) || scalar == "\t" || scalar == "\n" {
                out.append(scalar)
            }
        }
        return String(out)
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F
    }

    /// Skips the rest of an escape sequence whose first scalar after ESC is `first`.
    ///
    /// - Returns: The first scalar after the sequence.
    private static func skipEscape(
        after first: Unicode.Scalar?,
        in scalars: inout String.UnicodeScalarView.Iterator
    ) -> Unicode.Scalar? {
        guard let first else { return nil }
        switch first {
        case "[":
            // CSI: parameters and intermediates up to a final byte in @...~.
            while let scalar = scalars.next() {
                if (0x40...0x7E).contains(scalar.value) { return scalars.next() }
            }
            return nil
        case "]":
            // OSC: up to BEL or ST (ESC \).
            while let scalar = scalars.next() {
                if scalar == "\u{07}" { return scalars.next() }
                if scalar == "\u{1B}" {
                    let after = scalars.next()
                    return after == "\\" ? scalars.next() : after
                }
            }
            return nil
        default:
            // Other escapes are ESC plus one character, such as ESC 7 or ESC (.
            let twoByte = "@ABCDEFGHIJKLMNOPQRSTUVWXYZ\\]^_0123456789#()*+./=>".unicodeScalars
            return twoByte.contains(first) ? scalars.next() : first
        }
    }

    /// Collapses runs of whitespace and newlines into single spaces.
    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The prompt as the user typed it, without the wrappers Claude Code adds.
    ///
    /// Slash commands become `/name args`. Returns an empty string for records that are pure noise:
    /// command caveats, local command output, system reminders and background task reports.
    static func userDisplay(_ text: String) -> String {
        var text = text
        for tag in ["local-command-caveat", "local-command-stdout", "command-message", "task-notification"] {
            text = removingElements(tag, from: text)
        }
        text = removingElements("system-reminder", from: text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if let name = element("command-name", in: text) {
            let args = element("command-args", in: text) ?? ""
            return "\(name) \(args)".trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // A tag becomes a space, not nothing, so the words around it don't merge.
        for tag in ["command-name", "command-args", "command-contents", "system-reminder"] {
            text = text.replacingOccurrences(of: "<\(tag)>", with: " ")
                .replacingOccurrences(of: "</\(tag)>", with: " ")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Trimmed contents of the first `<tag>…</tag>` in `text`.
    static func element(_ tag: String, in text: String) -> String? {
        guard let open = text.range(of: "<\(tag)>"),
            let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex)
        else { return nil }
        return text[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `text` without any `<tag>…</tag>` elements.
    static func removingElements(_ tag: String, from text: String) -> String {
        var text = text
        var searchStart = text.startIndex
        while let open = text.range(of: "<\(tag)>", range: searchStart..<text.endIndex) {
            guard let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { break }
            text.removeSubrange(open.lowerBound..<close.upperBound)
            searchStart = open.lowerBound
        }
        return text
    }

    /// `"1 line"`, `"3 lines"`.
    static func plural(_ count: Int, _ singular: String, _ plural: String? = nil) -> String {
        "\(count) \(count == 1 ? singular : plural ?? singular + "s")"
    }
}
