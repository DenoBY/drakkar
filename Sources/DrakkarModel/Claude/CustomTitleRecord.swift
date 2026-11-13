#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The record `/rename` appends to a transcript; the last one in the file is the title.
package enum CustomTitleRecord {
    /// The JSON line to append to the session's `.jsonl`, ending with `\n`.
    ///
    /// The writer must add a `\n` first when the file does not end with one; otherwise the record
    /// glues onto the last line and both are lost.
    ///
    /// - Parameters:
    ///   - title: New title; whitespace and newlines collapse into single spaces.
    ///   - sessionID: Id of the session, the transcript's file name.
    /// - Returns: The line, or `nil` when the title is empty.
    package static func line(title: String, sessionID: String) -> Data? {
        let title = TranscriptText.singleLine(title)
        guard !title.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let record = Record(type: "custom-title", customTitle: title, sessionId: sessionID)
        // Encoding a struct of strings cannot fail.
        guard var data = try? encoder.encode(record) else { return nil }
        data.append(UInt8(ascii: "\n"))
        return data
    }

    private struct Record: Encodable {
        var type: String
        var customTitle: String
        var sessionId: String
    }
}
