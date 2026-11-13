#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The lines git writes into a file it could not merge.
package enum ConflictMarkers {
    /// Returns true when `data` still holds a conflict region: a `<<<<<<<` line and a `>>>>>>>` line after it.
    ///
    /// Both ends are required, so a file that only mentions one marker, such as notes on git, is not taken
    /// for a conflict.
    package static func present(in data: Data) -> Bool {
        var scanner = Scanner()
        scanner.feed(data)
        return scanner.found
    }

    /// Returns true when `text` holds a whole conflict as `git merge-file` writes it: a `<<<<<<<` line, a
    /// `=======` line after it and a `>>>>>>>` line after that.
    ///
    /// Stricter than ``present(in:)``: an agent file quoting `<<<<<<< HEAD`, or both ends, is no conflict.
    package static func wholeConflict(in text: String) -> Bool {
        // `=======` stands alone; the other two may carry a label after a space.
        wholeConflict(in: text) { line in
            line == "<<<<<<<" || line.hasPrefix("<<<<<<< ")
        } closing: { line in
            line == ">>>>>>>" || line.hasPrefix(">>>>>>> ")
        }
    }

    /// Returns true when `text` holds a whole conflict `git merge-file -L ours -L … -L theirs` wrote: a
    /// `<<<<<<< ours` line, a `=======` line after it and a `>>>>>>> theirs` line after that.
    ///
    /// A document quoting a conflict between other names, such as `HEAD` and a branch, is no match.
    package static func wholeConflict(in text: String, ours: String, theirs: String) -> Bool {
        wholeConflict(in: text) {
            $0 == "<<<<<<< " + ours
        } closing: {
            $0 == ">>>>>>> " + theirs
        }
    }

    /// Returns true when the file `data` holds a whole conflict with the labels `ours` and `theirs`, as
    /// ``wholeConflict(in:ours:theirs:)`` says, whatever its size or encoding.
    ///
    /// A file that is not UTF-8 is read as Latin-1: every byte stands, so the markers show.
    package static func wholeConflict(in data: Data, ours: String, theirs: String) -> Bool {
        if let text = String(bytes: data, encoding: .utf8) {
            return wholeConflict(in: text, ours: ours, theirs: theirs)
        }
        guard let text = String(bytes: data, encoding: .isoLatin1) else { return false }
        return wholeConflict(in: text, ours: ours, theirs: theirs)
    }

    private static func wholeConflict(
        in text: String,
        opening: (Substring) -> Bool,
        closing: (Substring) -> Bool
    ) -> Bool {
        var seen = 0
        // `\r\n` is one Character in Swift: split on any newline, not on `\n`.
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let found =
                switch seen {
                case 0: opening(line)
                case 1: line == "======="
                default: closing(line)
                }
            guard found else { continue }
            seen += 1
            if seen == 3 { return true }
        }
        return false
    }

    /// Returns the zero-based lines of `text` that open a conflict region: a `<<<<<<<` line with a
    /// `>>>>>>>` line after it, before the next `<<<<<<<`.
    ///
    /// The editor's buffer is scanned this way after each edit, so its bytes are read in place.
    package static func regionStarts(in text: String) -> [Int] {
        var starts: [Int] = []
        var open: Int?
        var line = 0
        var lineStart: [UInt8] = []
        lineStart.reserveCapacity(Scanner.markerLength)
        for byte in text.utf8 {
            if byte == UInt8(ascii: "\n") {
                line += 1
                lineStart.removeAll(keepingCapacity: true)
                continue
            }
            guard lineStart.count < Scanner.markerLength else { continue }
            lineStart.append(byte)
            guard lineStart.count == Scanner.markerLength else { continue }
            if lineStart == Scanner.open {
                open = line
            } else if let start = open, lineStart == Scanner.close {
                starts.append(start)
                open = nil
            }
        }
        return starts
    }

    /// Looks for a conflict region in a file read piece by piece, so a file of any size is read in
    /// bounded memory.
    ///
    /// Works on bytes: the markers are ASCII, so a file in any ASCII-compatible encoding shows them.
    package struct Scanner: Sendable {
        static let open = Array("<<<<<<<".utf8)
        static let close = Array(">>>>>>>".utf8)
        static let markerLength = 7
        /// The start of the current line, up to a marker's length; a line spans pieces.
        private var lineStart: [UInt8] = []
        private var opened = false
        /// True once a `<<<<<<<` line and a `>>>>>>>` line after it were seen.
        package private(set) var found = false

        package init() {}

        /// Reads the next piece of the file.
        package mutating func feed(_ data: Data) {
            for byte in data where !found {
                if byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\r") {
                    lineStart.removeAll(keepingCapacity: true)
                    continue
                }
                guard lineStart.count < Self.markerLength else { continue }
                lineStart.append(byte)
                guard lineStart.count == Self.markerLength else { continue }
                if lineStart == Self.open {
                    opened = true
                } else if opened, lineStart == Self.close {
                    found = true
                }
            }
        }
    }
}
