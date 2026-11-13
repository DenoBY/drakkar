import DrakkarHost

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// libc read, which `Reader.read()` hides.
private func readBytes(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    read(descriptor, buffer, count)
}

/// `drakkar-host log --follow`: the host's log as it grows, as `tail -F` follows it, each line as Logs shows it
/// (``HostLogLine``).
package enum LogFollower {
    /// The lines of the file shown first.
    package static let lastLines = 200
    /// How often the file is looked at for more.
    static let pollInterval: Duration = .milliseconds(250)
    /// The folders whose time zone rules libc reads, musl's and glibc's.
    static let zoneFolders = ["/usr/share/zoneinfo/", "/share/zoneinfo/", "/etc/zoneinfo/"]

    /// Shows the last ``lastLines`` lines of the file at `path` on stdout, then each line added to it, until stdout
    /// goes away.
    ///
    /// A file not there yet is waited for; the file the log's rotation starts anew, or one cut short, is followed from
    /// its start.
    ///
    /// - Parameters:
    ///   - path: The log file.
    ///   - utcOffset: The viewer's offset from UTC at a moment, in seconds.
    /// - Returns: The exit status, 0 once stdout is gone.
    package static func run(path: String, utcOffset: (Int64) -> Int) async -> Int32 {
        var reader = Reader(path: path)
        while true {
            guard let lines = reader.read(), show(lines, utcOffset: utcOffset) else { return 0 }
            try? await Task.sleep(for: pollInterval)
        }
    }

    /// Writes `lines` to stdout as Logs shows them.
    ///
    /// - Returns: Whether stdout took them.
    private static func show(_ lines: [[UInt8]], utcOffset: (Int64) -> Int) -> Bool {
        guard !lines.isEmpty else { return true }
        var text = ""
        for line in lines {
            text += HostLogLine.shown(line, utcOffset: utcOffset)
            text += "\n"
        }
        return POSIX.writeAll(STDOUT_FILENO, Array(text.utf8))
    }

    /// The viewer's offset from UTC: by the rules of `zone` when this machine has them, else `fallback`, else this
    /// machine's own zone.
    ///
    /// - Parameters:
    ///   - zone: The viewer's zone, such as `Europe/Berlin`.
    ///   - fallback: The viewer's offset now, in seconds, for a machine without the zone's rules.
    /// - Returns: The offset at a moment given in seconds since 1970.
    package static func utcOffset(zone: String?, fallback: Int?) -> (Int64) -> Int {
        if let zone, hasRules(of: zone) {
            setenv("TZ", zone, 1)
            tzset()
            return localOffset
        }
        if let fallback { return { _ in fallback } }
        return localOffset
    }

    /// Whether libc finds the rules of `zone`: a name it would not take as a file of rules reads as UTC instead.
    static func hasRules(of zone: String) -> Bool {
        let allowed = zone.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "/"), UInt8(ascii: "_"), UInt8(ascii: "-"),
                UInt8(ascii: "+"):
                true
            default: false
            }
        }
        guard !zone.isEmpty, allowed, !zone.hasPrefix("/"), !zone.contains("..") else { return false }
        return zoneFolders.contains { access($0 + zone, R_OK) == 0 }
    }

    /// The offset of this process's zone at `moment`.
    private static func localOffset(_ moment: Int64) -> Int {
        var time = time_t(moment)
        var local = tm()
        guard localtime_r(&time, &local) != nil else { return 0 }
        return Int(timegm(&local) - time)
    }

    /// The log file as it is read: the one open, how far, and a line not ended yet.
    private struct Reader {
        let path: String
        private var descriptor: Int32?
        private var pending: [UInt8] = []
        private var isFirstOpen = true

        init(path: String) {
            self.path = path
        }

        /// The lines ended since the last read: of a file opened the first time, only the last ``lastLines``.
        ///
        /// - Returns: The lines, without their line breaks; `nil` once the file cannot be read.
        mutating func read() -> [[UInt8]]? {
            if descriptor == nil { open() }
            guard let current = descriptor else { return [] }
            var lines = drain(current)
            var own = stat()
            var named = stat()
            guard fstat(current, &own) == 0 else { return nil }
            if stat(path, &named) == 0, named.st_ino != own.st_ino || named.st_dev != own.st_dev {
                // Rotated: what the old file got before it moved aside, then the new one from its start.
                lines += drain(current)
                if !pending.isEmpty { lines.append(pending) }
                pending = []
                close(current)
                descriptor = nil
                open()
                if let next = descriptor { lines += drain(next) }
            } else if Int64(own.st_size) < Int64(lseek(current, 0, SEEK_CUR)) {
                // Cut short: read again from its start.
                lseek(current, 0, SEEK_SET)
                pending = []
            }
            return lines
        }

        /// Opens the file when it is there.
        private mutating func open() {
            let opened = POSIX.openDescriptor(path, O_RDONLY | O_CLOEXEC, 0)
            guard opened >= 0 else { return }
            descriptor = opened
            guard isFirstOpen else { return }
            isFirstOpen = false
            // Only the last lines of a file already there: skip to their start.
            let size = lseek(opened, 0, SEEK_END)
            let start = Self.startOfLast(lastLines, in: opened, size: Int64(size))
            lseek(opened, off_t(start), SEEK_SET)
        }

        /// Where the last `count` lines of the file start, reading it back from its end.
        private static func startOfLast(_ lineCount: Int, in descriptor: Int32, size: Int64) -> Int64 {
            let chunkSize: Int64 = 64 * 1024
            var chunk = [UInt8](repeating: 0, count: Int(chunkSize))
            var end = size
            var breaks = 0
            while end > 0 {
                let start = max(0, end - chunkSize)
                let length = Int(end - start)
                let read = chunk.withUnsafeMutableBytes { pread(descriptor, $0.baseAddress, length, off_t(start)) }
                guard read == length else { return 0 }
                for index in stride(from: length - 1, through: 0, by: -1) where chunk[index] == UInt8(ascii: "\n") {
                    // The file's own last line break ends the last line rather than starting one.
                    if start + Int64(index) == size - 1 { continue }
                    breaks += 1
                    if breaks == lineCount { return start + Int64(index) + 1 }
                }
                end = start
            }
            return 0
        }

        /// Reads what the file has past where it was read to.
        ///
        /// - Returns: The lines it ended.
        private mutating func drain(_ descriptor: Int32) -> [[UInt8]] {
            var lines: [[UInt8]] = []
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = chunk.withUnsafeMutableBytes { readBytes(descriptor, $0.baseAddress, $0.count) }
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return lines }
                for byte in chunk[..<count] {
                    if byte == UInt8(ascii: "\n") {
                        lines.append(pending)
                        pending = []
                    } else {
                        pending.append(byte)
                    }
                }
            }
        }
    }
}

/// `log --follow [--time-zone <zone>] [--utc-offset <seconds>]`: the viewer's zone, and its offset now for a machine
/// without the zone's rules.
package struct LogCommand: Sendable, Equatable {
    package var zone: String?
    package var utcOffset: Int?

    /// Reads the words after `log`; `nil` for anything but `--follow` and these options, each once.
    package init?(arguments: [String]) {
        guard arguments.first == "--follow" else { return nil }
        var rest = arguments.dropFirst()
        while let option = rest.popFirst() {
            guard let value = rest.popFirst() else { return nil }
            switch option {
            case "--time-zone" where zone == nil: zone = value
            case "--utc-offset" where utcOffset == nil:
                guard let seconds = Int(value) else { return nil }
                utcOffset = seconds
            default: return nil
            }
        }
    }
}
