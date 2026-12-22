import DrakkarHost
import DrakkarModel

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

/// `drakkar-host log --follow`: the host's log as it grows, as `tail -F` follows it, each line as Logs shows it
/// (``HostLogLine``).
package enum LogFollower {
    /// The lines of the file shown first.
    package static let lastLines = 200
    /// How long changes of the log's folder gather before the file is looked for.
    static let latency: Duration = .milliseconds(50)
    /// The folders whose time zone rules libc reads, musl's and glibc's.
    static let zoneFolders = ["/usr/share/zoneinfo/", "/share/zoneinfo/", "/etc/zoneinfo/"]

    /// Shows the last ``lastLines`` lines of the file at `path`, then each line added to it, until `output` goes
    /// away or the caller is cancelled.
    ///
    /// A file not there yet is waited for; the file the log's rotation starts anew, or one cut short, is followed from
    /// its start.
    ///
    /// - Parameters:
    ///   - path: The log file.
    ///   - watcher: What tells of changes of the file's folder.
    ///   - utcOffset: The viewer's offset from UTC at a moment, in seconds.
    ///   - output: Where the lines go.
    /// - Returns: The exit status: 0 once `output` is gone or the caller cancelled, 1 when the folder cannot be
    ///   watched.
    package static func run(
        path: String,
        watcher: any FolderWatcher,
        utcOffset: (Int64) -> Int,
        output: Int32 = STDOUT_FILENO
    ) async -> Int32 {
        let file = URL(filePath: path, directoryHint: .notDirectory)
        let follower = WatchedFileFollower(watcher: watcher)
        var lines = LineSplitter()
        var isFirstFile = true
        while !Task.isCancelled {
            guard await appears(file, watcher: watcher) else { return Task.isCancelled ? 0 : 1 }
            guard let followed = FileIdentity(of: path) else { continue }
            let start = isFirstFile ? startOfLast(lastLines, in: path) : 0
            isFirstFile = false
            do {
                for try await append in follower.appends(to: file, from: start) {
                    switch append {
                    case .appended(let bytes, _):
                        guard show(lines.add(bytes), utcOffset: utcOffset, to: output) else { return 0 }
                    case .truncated:
                        lines = LineSplitter()
                    }
                }
            } catch {
                // Gone between the look and the open: waited for again.
            }
            // Moved aside or gone: what the file ended with is its last line.
            guard show(lines.rest(), utcOffset: utcOffset, to: output) else { return 0 }
            guard Task.isCancelled || FileIdentity(of: path) != followed else { return 1 }
        }
        return 0
    }

    /// Waits until the file is there, watching its folder.
    ///
    /// - Returns: Whether it is; `false` once the folder cannot be watched or the caller is cancelled.
    private static func appears(_ file: URL, watcher: any FolderWatcher) async -> Bool {
        let path = file.path(percentEncoded: false)
        // Watched before the look: a file made after it comes as a change.
        let changes = watcher.changes(under: file.deletingLastPathComponent(), latency: latency)
        if access(path, F_OK) == 0 { return true }
        for await _ in changes where access(path, F_OK) == 0 {
            return true
        }
        return false
    }

    /// Writes `lines` to `output` as Logs shows them.
    ///
    /// - Returns: Whether `output` took them.
    private static func show(_ lines: [[UInt8]], utcOffset: (Int64) -> Int, to output: Int32) -> Bool {
        guard !lines.isEmpty else { return true }
        var text = ""
        for line in lines {
            text += HostLogLine.shown(line, utcOffset: utcOffset)
            text += "\n"
        }
        return POSIX.writeAll(output, Array(text.utf8))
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
            // swiftlint:disable:next process_environment - `log --follow` runs in its own process, without libghostty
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

    /// Where the last `count` lines of the file at `path` start, reading it back from its end; 0 for a file that does
    /// not open.
    private static func startOfLast(_ lineCount: Int, in path: String) -> UInt64 {
        let descriptor = POSIX.openDescriptor(path, O_RDONLY | O_CLOEXEC, 0)
        guard descriptor >= 0 else { return 0 }
        defer { POSIX.closeDescriptor(descriptor) }
        let size = Int64(lseek(descriptor, 0, SEEK_END))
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
                if breaks == lineCount { return UInt64(start + Int64(index) + 1) }
            }
            end = start
        }
        return 0
    }

    /// Bytes read from the file, cut into lines: a line not ended yet waits for the rest.
    private struct LineSplitter {
        private var pending: [UInt8] = []

        /// Adds `bytes`.
        ///
        /// - Returns: The lines they ended, without their line breaks.
        mutating func add(_ bytes: Data) -> [[UInt8]] {
            var lines: [[UInt8]] = []
            for byte in bytes {
                if byte == UInt8(ascii: "\n") {
                    lines.append(pending)
                    pending = []
                } else {
                    pending.append(byte)
                }
            }
            return lines
        }

        /// The line not ended, as the last of a file that will not grow; none when there is none.
        mutating func rest() -> [[UInt8]] {
            defer { pending = [] }
            return pending.isEmpty ? [] : [pending]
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
