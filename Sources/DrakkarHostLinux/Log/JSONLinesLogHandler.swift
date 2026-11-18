import DrakkarHost
import DrakkarModel
import Logging

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// A swift-log handler that writes each entry as one line of JSON (``LogFileLine``): the host's stderr and its log
/// file read the same, and as a Mac's log file does.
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
        guard
            let line = LogFileLine.encode(
                time: .now,
                level: event.level.rawValue,
                label: label,
                message: event.message.description,
                metadata: fields.mapValues(\.description)
            )
        else { return }
        sink.write(line)
    }
}

/// Drakkar's log on a server: swift-log, whose handler writes JSON lines to stderr and the host's log file.
///
/// The file keeps lifecycle steps from info on, and a failure's detail as ``LogRedaction`` keeps it; a detail of any
/// other line stays out, as it may hold the user's words.
struct LinuxLogBackend: LogBackend {
    let logger: Logger
    /// The user's home folder, written as `~` in a detail.
    let home: String? = getenv("HOME").map { String(cString: $0) }

    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool {
        logger.logLevel <= Self.level(of: level)
    }

    func write(_ record: LogRecord) {
        let fields = LogFileLine.fields(of: record, home: home).mapValues { Logger.MetadataValue.string($0) }
        logger.log(level: Self.level(of: record.level), "\(record.message)", metadata: fields)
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
