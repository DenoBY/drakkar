import Darwin
import DrakkarHost
import os

/// The engine's platform on macOS.
package struct DarwinPlatform: HostPlatform {
    package let system: HostSystem
    package let log: any HostLog

    package init() {
        system = HostSystem(os: "macos", arch: Self.machine())
        log = DarwinLog(logger: Logger(subsystem: "dev.drakkar", category: "host"))
    }

    /// The CPU `uname` reports, named as Linux names it: `aarch64` for Apple silicon.
    static func machine() -> String {
        var name = utsname()
        guard uname(&name) == 0 else { return "unknown" }
        let machine = withUnsafeBytes(of: &name.machine) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        return machine == "arm64" ? "aarch64" : machine ?? "unknown"
    }
}

private struct DarwinLog: HostLog {
    let logger: Logger

    func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }
}
