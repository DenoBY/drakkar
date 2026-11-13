import DrakkarHost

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

/// When a process started, from `/proc`: the boot time in `/proc/stat` and the process's `starttime`, in clock
/// ticks after boot, in `/proc/<pid>/stat`. `ps -o lstart` reads the same two.
enum ProcessStartTime {
    /// When the process `pid` started.
    static func of(_ pid: Int32) -> ProcessStart {
        guard pid > 0, let stat = try? POSIX.readAll("/proc/\(pid)/stat") else { return .gone }
        guard let ticks = startTicks(inStat: stat), let boot = bootTime(), clockTicks > 0 else { return .unknown }
        return .at(Date(timeIntervalSince1970: Double(boot) + Double(ticks) / Double(clockTicks)))
    }

    /// The `starttime` field of a `/proc/<pid>/stat`, the 22nd.
    ///
    /// The name, the 2nd, is in parentheses and may hold spaces and parentheses itself: the fields are counted
    /// after its last `)`, where the 3rd begins.
    static func startTicks(inStat bytes: [UInt8]) -> UInt64? {
        guard let close = bytes.lastIndex(of: UInt8(ascii: ")")) else { return nil }
        let fields = bytes[(close + 1)...].split(separator: UInt8(ascii: " "))
        let index = 22 - 3
        guard fields.count > index else { return nil }
        return String(bytes: fields[index], encoding: .ascii).flatMap { UInt64($0) }
    }

    /// The `btime` line of a `/proc/stat`: when the system booted, in seconds since 1970.
    static func bootTime(inStat bytes: [UInt8]) -> UInt64? {
        for line in bytes.split(separator: UInt8(ascii: "\n")) {
            let fields = line.split(separator: UInt8(ascii: " "))
            guard fields.count == 2, fields[0].elementsEqual("btime".utf8) else { continue }
            return String(bytes: fields[1], encoding: .ascii).flatMap { UInt64($0) }
        }
        return nil
    }

    private static func bootTime() -> UInt64? {
        (try? POSIX.readAll("/proc/stat")).flatMap(bootTime(inStat:))
    }

    /// Clock ticks a second, the unit of `starttime`.
    private static let clockTicks = Int(sysconf(Int32(_SC_CLK_TCK)))
}
