import Dispatch
import DrakkarHost
import DrakkarModel
import Foundation
import Synchronization
import os

/// Drakkar's log on a Mac: the system log under `dev.drakkar`, a category each, and from notice on the log file.
///
/// In the system log `message` is public and `detail` private. The file gets notices, errors and faults
/// (``LogFileQueue``).
package final class DarwinLogBackend: LogBackend {
    /// The subsystem of every line in the system log, the app's bundle id.
    package static let subsystem = "dev.drakkar"

    private let loggers: [LogCategory: Logger]
    private let osLogs: [LogCategory: OSLog]
    private let file: LogFileQueue?

    /// Creates the backend.
    ///
    /// - Parameter file: Where notices, errors and faults also go; `nil` for the system log alone.
    package init(file: LogFileQueue?) {
        var loggers: [LogCategory: Logger] = [:]
        var osLogs: [LogCategory: OSLog] = [:]
        for category in LogCategory.allCases {
            let osLog = OSLog(subsystem: Self.subsystem, category: category.rawValue)
            osLogs[category] = osLog
            loggers[category] = Logger(osLog)
        }
        self.loggers = loggers
        self.osLogs = osLogs
        self.file = file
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
        if record.level >= .notice { file?.append(record) }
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

/// The log file of Drakkar on a Mac, `~/Library/Logs/Drakkar/drakkar.log`, written off the caller's thread.
///
/// A line is queued at once and written in turn on a queue of its own, so the main thread never waits for the disk;
/// past ``maxPending`` lines not written yet, more are dropped rather than held.
package final class LogFileQueue: Sendable {
    /// The file's name in its folder.
    package static let fileName = "drakkar.log"
    /// The lines queued at most.
    static let maxPending = 1000

    private let file: RotatingLogFile
    private let queue = DispatchQueue(label: "dev.drakkar.log-file", qos: .utility)
    private let pending = Atomic<Int>(0)
    private let home: String
    private let process: String
    private let pid = "\(getpid())"

    /// Opens the log file in `folder`, which it creates 0700.
    ///
    /// - Parameters:
    ///   - folder: The folder of the log file.
    ///   - process: What this process is, such as `app` or `mcp`: every process of the app writes to the file.
    ///   - home: The user's home folder, written as `~` in each line's detail.
    ///   - limit: The size past which the file moves aside.
    package init(
        folder: URL,
        process: String,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false),
        limit: Int = RotatingLogFile.rotationBytes
    ) {
        try? FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        file = RotatingLogFile(path: folder.appending(path: Self.fileName).path(percentEncoded: false), limit: limit)
        self.home = home
        self.process = process
    }

    /// Why the file cannot be written; `nil` while it can.
    package var failure: LogFileError? {
        file.failure
    }

    /// Queues `record` to be written.
    package func append(_ record: LogRecord) {
        let time = Date.now
        guard pending.add(1, ordering: .relaxed).newValue <= Self.maxPending else {
            pending.subtract(1, ordering: .relaxed)
            return
        }
        queue.async { [self] in
            defer { pending.subtract(1, ordering: .relaxed) }
            var fields = LogFileLine.fields(of: record, home: home)
            fields["process"] = process
            fields["pid"] = pid
            guard
                let line = LogFileLine.encode(
                    time: time,
                    level: record.level.fileName,
                    label: "drakkar",
                    message: record.message,
                    metadata: fields
                )
            else { return }
            file.write(line)
        }
    }

    /// Calls `done` on the file's queue once every line queued before is written: for tests.
    package func whenWritten(_ done: @escaping @Sendable () -> Void) {
        queue.async(execute: done)
    }
}
