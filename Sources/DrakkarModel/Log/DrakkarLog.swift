import Synchronization

/// Drakkar's log, the one way every module writes one: the system log and `~/Library/Logs/Drakkar` on a Mac, stderr and
/// the host's log file on a server.
///
/// `message` is in Drakkar's own words and logged in the clear: it never holds user data (paths, names, contents,
/// prompts, terminal text, environment, tokens). What a line concerns that may be user data goes in `detail`, which the
/// system log keeps private and a log file keeps only for failures, cut short and with the home folder as `~`.
package struct DrakkarLog: Sendable {
    package let category: LogCategory
    /// Where the lines go; `nil` for the backend the process installed (``LogBackends``).
    private let backend: (any LogBackend)?

    /// A log of `category` that writes to the backend the process installed.
    package init(_ category: LogCategory) {
        self.category = category
        backend = nil
    }

    /// A log of `category` that writes to `backend`, such as a test's.
    package init(_ category: LogCategory, backend: any LogBackend) {
        self.category = category
        self.backend = backend
    }

    /// A log that drops every line: for code run outside a host, as in tests.
    package static let silent = DrakkarLog(.host, backend: SilentLogBackend())

    /// The same log under another category.
    package func `in`(_ category: LogCategory) -> DrakkarLog {
        if let backend { return DrakkarLog(category, backend: backend) }
        return DrakkarLog(category)
    }

    /// Writes what a hot path did; neither text is made unless debug lines are on.
    package func debug(_ message: @autoclosure () -> String, detail: @autoclosure () -> String? = nil) {
        let backend = current
        guard backend.accepts(.debug, in: category) else { return }
        backend.write(LogRecord(level: .debug, category: category, message: message(), detail: detail()))
    }

    /// Writes what a hot path did that `error` cut short; the message is made only when debug lines are on.
    package func debug(_ message: @autoclosure () -> String, error: any Error, context: String? = nil) {
        guard current.accepts(.debug, in: category) else { return }
        write(.debug, message(), error: error, context: context)
    }

    /// Writes a step of a lifecycle.
    package func info(_ message: String, detail: String? = nil) {
        write(.info, message, detail: detail)
    }

    /// Writes a step of a lifecycle that ended in `error`, such as a probe that found nothing.
    package func info(_ message: String, error: any Error, context: String? = nil) {
        write(.info, message, error: error, context: context)
    }

    /// Writes a change of state worth finding later.
    package func notice(_ message: String, detail: String? = nil) {
        write(.notice, message, detail: detail)
    }

    /// Writes a change of state that `error` caused.
    package func notice(_ message: String, error: any Error, context: String? = nil) {
        write(.notice, message, error: error, context: context)
    }

    /// Writes an operation that failed.
    package func error(_ message: String, detail: String? = nil) {
        write(.error, message, detail: detail)
    }

    /// Writes an operation that failed with `error`: the error's type and case in the clear after `message`, its
    /// whole description in `detail` after `context`.
    ///
    /// - Parameters:
    ///   - message: What failed, in Drakkar's words.
    ///   - error: Why.
    ///   - context: What it concerns that may be user data, such as a path; it goes in `detail`.
    package func error(_ message: String, error: any Error, context: String? = nil) {
        write(.error, message, error: error, context: context)
    }

    /// Writes an operation that failed with an error told elsewhere, as ``error(_:error:context:)`` writes the error.
    package func error(_ message: String, logged: LoggedError, context: String? = nil) {
        write(.error, message, logged: logged, context: context)
    }

    /// Writes an invariant that broke.
    package func fault(_ message: String, detail: String? = nil) {
        write(.fault, message, detail: detail)
    }

    /// Writes an invariant that `error` broke.
    package func fault(_ message: String, error: any Error, context: String? = nil) {
        write(.fault, message, error: error, context: context)
    }

    private var current: any LogBackend {
        backend ?? LogBackends.installed
    }

    private func write(_ level: LogLevel, _ message: String, detail: String?) {
        let backend = current
        guard backend.accepts(level, in: category) else { return }
        backend.write(LogRecord(level: level, category: category, message: message, detail: detail))
    }

    private func write(_ level: LogLevel, _ message: String, error: any Error, context: String?) {
        write(level, message, logged: LoggedError(error), context: context)
    }

    private func write(_ level: LogLevel, _ message: String, logged: LoggedError, context: String?) {
        let detail = context.map { "\($0): \(logged.described)" } ?? logged.described
        write(level, "\(message): \(logged.kind)", detail: detail)
    }
}

/// One line for a backend to write.
package struct LogRecord: Sendable, Hashable {
    package var level: LogLevel
    package var category: LogCategory
    /// Drakkar's words, in the clear.
    package var message: String
    /// What the line concerns, which may be user data.
    package var detail: String?

    package init(level: LogLevel, category: LogCategory, message: String, detail: String? = nil) {
        self.level = level
        self.category = category
        self.message = message
        self.detail = detail
    }
}

/// Where a process's log lines go: the system log and a file on a Mac, swift-log on a server.
package protocol LogBackend: Sendable {
    /// Whether lines of `level` in `category` are written at all: a debug line not wanted is never made.
    func accepts(_ level: LogLevel, in category: LogCategory) -> Bool

    /// Writes one line; it must not block for long, as the main thread logs too.
    func write(_ record: LogRecord)
}

/// The backend that drops every line.
package struct SilentLogBackend: LogBackend {
    package init() {}

    package func accepts(_ level: LogLevel, in category: LogCategory) -> Bool {
        false
    }

    package func write(_ record: LogRecord) {}
}

/// The backend of this process, which the composition root installs before anything logs.
package enum LogBackends {
    private static let current = Mutex<any LogBackend>(SilentLogBackend())

    /// Makes `backend` the one every ``DrakkarLog`` without its own writes to; until then lines are dropped.
    package static func install(_ backend: any LogBackend) {
        current.withLock { $0 = backend }
    }

    /// The backend installed last.
    package static var installed: any LogBackend {
        current.withLock { $0 }
    }
}
