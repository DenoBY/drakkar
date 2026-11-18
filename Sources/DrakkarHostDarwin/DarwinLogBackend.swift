import DrakkarModel
import os

/// Drakkar's log on a Mac: the system log under `dev.drakkar`, a category each.
///
/// In the system log `message` is public and `detail` private.
package final class DarwinLogBackend: LogBackend {
    /// The subsystem of every line in the system log, the app's bundle id.
    package static let subsystem = "dev.drakkar"

    private let loggers: [LogCategory: Logger]
    private let osLogs: [LogCategory: OSLog]

    package init() {
        var loggers: [LogCategory: Logger] = [:]
        var osLogs: [LogCategory: OSLog] = [:]
        for category in LogCategory.allCases {
            let osLog = OSLog(subsystem: Self.subsystem, category: category.rawValue)
            osLogs[category] = osLog
            loggers[category] = Logger(osLog)
        }
        self.loggers = loggers
        self.osLogs = osLogs
    }

    /// Every level but debug, which only `log config --subsystem dev.drakkar --mode level:debug` turns on.
    package func accepts(_ level: LogLevel, in category: LogCategory) -> Bool {
        guard level == .debug else { return true }
        return osLogs[category]?.isEnabled(type: .debug) ?? false
    }

    package func write(_ record: LogRecord) {
        let logger = loggers[record.category] ?? Logger(subsystem: Self.subsystem, category: record.category.rawValue)
        let type = Self.osType(of: record.level)
        if let detail = record.detail {
            logger.log(level: type, "\(record.message, privacy: .public): \(detail, privacy: .private)")
        } else {
            logger.log(level: type, "\(record.message, privacy: .public)")
        }
    }

    /// The system log's type of `level`: a notice is the default type.
    package static func osType(of level: LogLevel) -> OSLogType {
        switch level {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .error: .error
        case .fault: .fault
        }
    }
}
