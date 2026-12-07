#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Text cleanup of Claude Code transcripts, shared by the transcript parser and the session summary.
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

    /// The most of a prompt the name of its session keeps: a tab cuts it far sooner.
    static let promptLineLength = 200

    /// A prompt as the name of a session without a title: what the user typed as one line, without the files,
    /// pastes and images it starts with; `nil` when nothing else is left.
    static func promptLine(_ prompt: String) -> String? {
        var line = singleLine(typedDisplay(sanitize(prompt)))[...]
        while let first = line.first {
            if first == "@" {
                line = line.drop { !$0.isWhitespace }
            } else if line.hasPrefix("[Pasted text #") || line.hasPrefix("[Image #"),
                let close = line.firstIndex(of: "]")
            {
                line = line[line.index(after: close)...]
            } else {
                break
            }
            line = line.drop(while: \.isWhitespace)
        }
        guard !line.isEmpty else { return nil }
        return String(line.prefix(promptLineLength))
    }

    /// The prompt as the user typed it, without the wrappers Claude Code adds.
    ///
    /// Slash commands become `/name args`. Returns an empty string for records that are pure noise:
    /// command caveats, local command output, system reminders and background task reports.
    static func userDisplay(_ text: String) -> String {
        let shown = typedDisplay(text)
        guard shown.isEmpty else { return shown }
        return splitPastes(text).pastes.isEmpty ? "" : TranscriptPhrase.pastedText
    }

    /// ``userDisplay(_:)`` without the pastes: empty when the user typed nothing but pasted.
    static func typedDisplay(_ text: String) -> String {
        var text = splitPastes(text).typed
        let noise = [
            "local-command-caveat", "local-command-stdout", "local-command-stderr", "command-message",
            "task-notification",
        ]
        for tag in noise {
            text = removingElements(tag, from: text)
        }
        text = removingElements("system-reminder", from: text).trimming(.whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if let name = element("command-name", in: text) {
            let args = element("command-args", in: text) ?? ""
            return "\(name) \(args)".trimming(.whitespacesAndNewlines)
        }
        // A tag becomes a space, not nothing, so the words around it don't merge.
        for tag in ["command-name", "command-args", "command-contents", "system-reminder"] {
            text = text.replacing("<\(tag)>", with: " ")
                .replacing("</\(tag)>", with: " ")
        }
        return text.trimming(.whitespacesAndNewlines)
    }

    /// Splits `<pasted_content id="…">…</pasted_content id="…">` blocks out of a prompt.
    ///
    /// Claude Code wraps every paste this way; the closing tag repeats the id attribute. A paste
    /// without a closing tag runs to the end of the text. Bodies are cleaned by ``tidyPaste(_:)``;
    /// a paste that is empty after that is dropped.
    /// - Returns: The typed text with the pastes cut out (a space where each was) and the pastes in order.
    static func splitPastes(_ text: String) -> (typed: String, pastes: [String]) {
        let tag = "pasted_content"
        guard text.contains("<\(tag)") else { return (text, []) }
        var typed = ""
        var pastes: [String] = []
        var rest = text[...]
        while let open = tagRange(opening: "<\(tag)", in: rest) {
            typed += rest[..<open.lowerBound] + " "
            let afterOpen = rest[open.upperBound...]
            if let close = tagRange(opening: "</\(tag)", in: afterOpen) {
                pastes.append(tidyPaste(String(afterOpen[..<close.lowerBound])))
                rest = afterOpen[close.upperBound...]
            } else {
                pastes.append(tidyPaste(String(afterOpen)))
                rest = ""
            }
        }
        typed += rest
        return (typed, pastes.filter { !$0.isEmpty })
    }

    /// A paste without blank lines at both ends and with runs of blank lines folded to one.
    static func tidyPaste(_ text: String) -> String {
        var lines: [Substring] = []
        var blanks = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = line.hasSuffix("\r") ? line.dropLast() : line
            if line.allSatisfy(\.isWhitespace) {
                blanks += 1
                continue
            }
            if blanks > 0, !lines.isEmpty {
                lines.append(contentsOf: repeatElement("", count: blanks >= 3 ? 1 : blanks))
            }
            blanks = 0
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    /// `<tag>` or `<tag attr="…">`, but not `<tag_other>`, from `opening`, which is `<tag` or `</tag`.
    private static func tagRange(opening: String, in text: Substring) -> Range<String.Index>? {
        var from = text.startIndex
        while let start = text[from...].firstRange(of: opening) {
            let next = start.upperBound
            if next < text.endIndex, text[next] == ">" || text[next].isWhitespace,
                let end = text[next...].firstIndex(of: ">")
            {
                return start.lowerBound..<text.index(after: end)
            }
            from = next
        }
        return nil
    }

    /// Trimmed contents of the first `<tag>…</tag>` in `text`.
    static func element(_ tag: String, in text: String) -> String? {
        guard let open = text.firstRange(of: "<\(tag)>"),
            let close = text[open.upperBound...].firstRange(of: "</\(tag)>")
        else { return nil }
        return text[open.upperBound..<close.lowerBound].trimming(.whitespacesAndNewlines)
    }

    /// `text` without any `<tag>…</tag>` elements.
    static func removingElements(_ tag: String, from text: String) -> String {
        var text = text
        var searchStart = text.startIndex
        while let open = text[searchStart...].firstRange(of: "<\(tag)>") {
            guard let close = text[open.upperBound...].firstRange(of: "</\(tag)>") else { break }
            text.removeSubrange(open.lowerBound..<close.upperBound)
            searchStart = open.lowerBound
        }
        return text
    }
}
