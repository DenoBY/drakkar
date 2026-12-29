#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The diff of a new file git does not track yet, every line added, and its lines; no lines for one Review cannot read.
package struct NewFileDiff: Sendable, Hashable {
    /// Untracked files larger than this are listed without their lines.
    package static let largestFile = 2_000_000

    package var diff: FileDiff
    package var lines: [String]?

    package init(path: String, unreadable: UnreadableText? = nil) {
        diff = FileDiff(change: FileChange(path: path, kind: .untracked), hunks: [], unreadable: unreadable)
    }

    package init(path: String, data: Data) {
        switch Result(catching: { () throws(UnreadableText) in try Self.text(of: data) }) {
        case .success(let text): self.init(path: path, lines: DiffDocument.lines(of: text))
        case .failure(let reason): self.init(path: path, unreadable: reason)
        }
    }

    package init(path: String, lines: [String]) {
        self.init(path: path)
        self.lines = lines
        guard !lines.isEmpty else { return }
        diff.hunks = [
            Hunk(
                oldStart: 0,
                oldCount: 0,
                newStart: 1,
                newCount: lines.count,
                header: "",
                lines: lines.enumerated().map { DiffLine(kind: .added, text: $1, oldNumber: nil, newNumber: $0 + 1) }
            )
        ]
    }

    /// Decodes a new file for its diff, or says why it has no lines: larger than Review reads (it may
    /// have grown since it was measured), a NUL byte, or not UTF-8.
    package static func text(of data: Data) throws(UnreadableText) -> String {
        if data.count > largestFile { throw .tooLarge(bytes: data.count) }
        if data.contains(0) { throw .binary }
        guard let text = String(data: data, encoding: .utf8) else { throw .notUTF8 }
        return text
    }
}
