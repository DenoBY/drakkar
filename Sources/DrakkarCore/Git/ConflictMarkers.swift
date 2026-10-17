import Foundation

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

    /// Looks for a conflict region in a file read piece by piece, so a file of any size is read in
    /// bounded memory.
    ///
    /// Works on bytes: the markers are ASCII, so a file in any ASCII-compatible encoding shows them.
    package struct Scanner: Sendable {
        private static let open = Array("<<<<<<<".utf8)
        private static let close = Array(">>>>>>>".utf8)
        private static let markerLength = 7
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
