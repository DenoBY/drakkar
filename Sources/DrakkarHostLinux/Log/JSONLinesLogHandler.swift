import DrakkarModel
import Logging

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A swift-log handler that writes each entry as one line of JSON: the host's stderr and its log file read the
/// same.
struct JSONLinesLogHandler: LogHandler {
    var logLevel: Logger.Level = .info
    var metadata: Logger.Metadata = [:]
    private let label: String
    private let sink: LogSink

    init(label: String, sink: LogSink) {
        self.label = label
        self.sink = sink
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        let fields = metadata.merging(event.metadata ?? [:]) { _, new in new }
        let entry = LogEntry(
            time: Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)),
            level: event.level.rawValue,
            label: label,
            message: event.message.description,
            metadata: fields.isEmpty ? nil : fields.mapValues(\.description)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? encoder.encode(entry) else { return }
        line.append(UInt8(ascii: "\n"))
        sink.write(Array(line))
    }
}

/// One line of the log.
private struct LogEntry: Encodable {
    var time: String
    var level: String
    var label: String
    var message: String
    var metadata: [String: String]?
}

/// Drakkar's log on a server: swift-log, whose handler writes JSON lines to stderr and the host's log file.
struct LinuxLogBackend: LogBackend {
    let logger: Logger

    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool {
        logger.logLevel <= Self.level(of: level)
    }

    func write(_ record: LogRecord) {
        logger.log(level: Self.level(of: record.level), "\(record.message)", metadata: ["category": "\(record.category)"])
    }

    /// swift-log's level of `level`: a fault is critical.
    static func level(of level: LogLevel) -> Logger.Level {
        switch level {
        case .debug: .debug
        case .info: .info
        case .notice: .notice
        case .error: .error
        case .fault: .critical
        }
    }
}
