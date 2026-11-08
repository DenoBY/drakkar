import DrakkarHost
import Logging

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// The engine's platform on Linux.
package struct LinuxPlatform: HostPlatform {
    package let system: HostSystem
    package let log: any HostLog
    /// The same log, for what the host's processes tell besides the engine's failures: starts, handovers, stops.
    package let logger: Logger

    /// Creates the platform of this machine.
    ///
    /// A log file that cannot be written leaves the log to stderr and says so there.
    ///
    /// - Parameters:
    ///   - logFile: The file the log also goes to, besides stderr; `nil` for stderr alone.
    ///   - process: The command of this process, `proxy`, `daemon` or `session`: every process of the host
    ///     writes to the same file, and each line names its own.
    package init(logFile: String?, process: String) {
        system = Self.currentSystem
        let sink = LogSink(file: logFile)
        var logger = Logger(label: "drakkar-host") { label in JSONLinesLogHandler(label: label, sink: sink) }
        logger[metadataKey: "process"] = "\(process)"
        logger[metadataKey: "pid"] = "\(getpid())"
        self.logger = logger
        log = LinuxLog(logger: logger)
        if let failure = sink.failure { log.error("The log file cannot be written: \(failure)") }
    }

    /// The operating system and CPU of this machine.
    package static var currentSystem: HostSystem {
        HostSystem(os: "linux", arch: Uname.current.machine)
    }
}

private struct LinuxLog: HostLog {
    let logger: Logger

    func error(_ message: String) {
        logger.error("\(message)")
    }
}

/// What `uname` tells about the system.
struct Uname {
    /// The CPU as Linux names it: `aarch64` or `x86_64`.
    var machine: String
    /// The kernel release.
    var release: String

    static var current: Uname {
        var name = utsname()
        guard uname(&name) == 0 else { return Uname(machine: "unknown", release: "unknown") }
        return Uname(machine: field(name.machine), release: field(name.release))
    }

    private static func field<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self) ?? "unknown"
        }
    }
}
