import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A line of a log file, the same on a Mac and on a server: one JSON object, keys sorted, `time` in UTC.
///
/// `{"label":"drakkar","level":"error","message":"…","metadata":{"category":"git","detail":"…","pid":"812"},"time":"…"}`
/// — ``HostLogLine`` shows such lines in Logs.
package enum LogFileLine {
    /// The bytes of one line, its line break included; `nil` when it does not encode.
    ///
    /// - Parameters:
    ///   - time: When it was logged.
    ///   - level: The level's name, swift-log's (``LogLevel/fileName``).
    ///   - label: Who wrote it: `drakkar` on a Mac, `drakkar-host` on a server.
    ///   - message: The line's message.
    ///   - metadata: The line's fields: its category, the process, the redacted detail.
    /// - Returns: The line's bytes.
    package static func encode(
        time: Date,
        level: String,
        label: String,
        message: String,
        metadata: [String: String]
    ) -> [UInt8]? {
        let entry = Entry(
            time: time.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            level: level,
            label: label,
            message: message,
            metadata: metadata.isEmpty ? nil : metadata
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return nil }
        line.append(UInt8(ascii: "\n"))
        return Array(line)
    }

    /// The fields a log file keeps of `record`: its category, and for a failure its detail as ``LogRedaction`` keeps
    /// it.
    ///
    /// - Parameters:
    ///   - record: The line.
    ///   - home: The user's home folder, written as `~` in the detail.
    /// - Returns: The fields, by name.
    package static func fields(of record: LogRecord, home: String?) -> [String: String] {
        var fields = ["category": record.category.rawValue]
        // Only a failure's detail: the detail of the rest may hold the user's words, such as an agent's background
        // work, and tells nothing a failure needs.
        if record.level >= .error, let detail = record.detail, !detail.isEmpty {
            fields["detail"] = LogRedaction.redacted(detail, home: home)
        }
        return fields
    }

    private struct Entry: Encodable {
        var time: String
        var level: String
        var label: String
        var message: String
        var metadata: [String: String]?
    }
}
