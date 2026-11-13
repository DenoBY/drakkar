#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The end of what a setup or teardown prints to one stream, at most ``lines`` lines and ``bytes``
/// bytes: a setup that never ends, such as `npm run dev`, must not grow memory for hours.
package struct CommandOutputTail: Sendable {
    package static let lines = 1000
    package static let bytes = 256 * 1024
    /// How far past the limits the buffer grows before it is cut: each cut copies what stays.
    private static let slack = 2
    /// How far after a byte cut a line may begin for the tail to start on it.
    private static let lineSearch = 4 * 1024
    private static let newline = UInt8(ascii: "\n")

    private var data = Data()
    private var newlines = 0

    package init() {}

    /// What was kept: the last ``lines`` lines and at most ``bytes`` bytes, starting on a whole line
    /// when one begins soon after the cut.
    package var kept: Data {
        var tail = self
        tail.cut()
        return tail.data
    }

    package mutating func append(_ chunk: Data) {
        data.append(chunk)
        newlines += Self.newlineCount(in: chunk)
        if newlines > Self.lines * Self.slack || data.count > Self.bytes * Self.slack { cut() }
    }

    private mutating func cut() {
        var start = data.startIndex
        var extra = newlines - Self.lines
        while extra > 0, start < data.endIndex {
            if data[start] == Self.newline { extra -= 1 }
            start += 1
        }
        if data.endIndex - start > Self.bytes {
            start = data.endIndex - Self.bytes
            let search = start..<min(data.endIndex, start + Self.lineSearch)
            if let line = data[search].firstIndex(of: Self.newline) { start = line + 1 }
        }
        guard start > data.startIndex else { return }
        newlines -= Self.newlineCount(in: data[data.startIndex..<start])
        data = Data(data[start...])
    }

    private static func newlineCount(in bytes: Data) -> Int {
        bytes.reduce(0) { $1 == newline ? $0 + 1 : $0 }
    }
}
