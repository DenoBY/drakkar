#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The arguments a process was started with, and the command line a dialog names it by.
package enum ProcessArguments {
    /// Longest command line a dialog shows; a longer one ends in `…`.
    package static let displayLimit = 60

    /// Reads `argv` from the kernel's `KERN_PROCARGS2` record of a process.
    ///
    /// The record is `argc` (a 32-bit integer in host order), the executable path, NUL padding,
    /// `argc` NUL-terminated arguments and then the environment, which is left out.
    ///
    /// - Returns: The arguments, `nil` when the record is cut short or holds none.
    package static func parse(_ record: [UInt8]) -> [String]? {
        read(record)?.arguments
    }

    /// Reads one variable of the environment from the kernel's `KERN_PROCARGS2` record of a process.
    ///
    /// The environment follows the arguments as `NAME=value` strings up to an empty one; the strings the
    /// system adds after it are not the environment. macOS leaves the environment of Apple's own programs
    /// out of the record: one without a single variable reads as hidden, not as one without `name`.
    ///
    /// - Parameters:
    ///   - name: The variable, such as `DRAKKAR_TOKEN`.
    ///   - record: The record.
    /// - Returns: Its value, that it is not set, or that the environment cannot be read.
    package static func environmentValue(_ name: String, in record: [UInt8]) -> EnvironmentLookup {
        guard var index = read(record)?.end else { return .unreadable }
        let prefix = Array((name + "=").utf8)
        var variables = 0
        while index < record.count, record[index] != 0 {
            let start = index
            while index < record.count, record[index] != 0 { index += 1 }
            guard index < record.count else { return .unreadable }
            let entry = record[start..<index]
            if entry.starts(with: prefix) {
                return String(bytes: entry.dropFirst(prefix.count), encoding: .utf8).map(EnvironmentLookup.value)
                    ?? .unreadable
            }
            variables += 1
            index += 1
        }
        return variables == 0 ? .unreadable : .unset
    }

    /// The arguments of a record and the index right after them, where the environment starts.
    private static func read(_ record: [UInt8]) -> (arguments: [String], end: Int)? {
        let countSize = MemoryLayout<Int32>.size
        guard record.count > countSize else { return nil }
        let count = record.prefix(countSize).withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0 else { return nil }
        var index = countSize
        // The executable path, then the padding after it.
        while index < record.count, record[index] != 0 { index += 1 }
        while index < record.count, record[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < Int(count), index < record.count {
            let start = index
            while index < record.count, record[index] != 0 { index += 1 }
            // An argument that runs to the end of the record was cut short.
            guard index < record.count else { return nil }
            guard let argument = String(bytes: record[start..<index], encoding: .utf8) else { return nil }
            arguments.append(argument)
            index += 1
        }
        return arguments.count == Int(count) ? (arguments, index) : nil
    }

    /// The program a process runs, by the command it was started as: `argv[0]` with its first word
    /// shown without its folder or the `-` a login shell puts before it, on one line within `limit`.
    ///
    /// The executable's own file name can differ: Claude Code runs as its version file `2.1.310`, and
    /// as `ugrep` when its `grep` is called. A program may also write a title over `argv[0]`, such as
    /// `npm run dev -- --dir ./src/app`.
    ///
    /// - Parameters:
    ///   - arguments: `argv` of the process.
    ///   - limit: Characters kept before the rest becomes `…`.
    /// - Returns: The name, such as `claude` for `-/Users/me/.local/bin/claude`; `nil` without one.
    package static func programName(_ arguments: [String], limit: Int = displayLimit) -> String? {
        guard let first = arguments.first else { return nil }
        let line = first.split(whereSeparator: \.isNewline).joined(separator: " ")
        let words = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let path = words.first.map(String.init) ?? ""
        let file = path.split(separator: "/").last.map(String.init) ?? ""
        let program = file.hasPrefix("-") ? String(file.dropFirst()) : file
        let name = ([program] + words.dropFirst().map(String.init))
            .joined(separator: " ")
            .trimming(.whitespaces)
        guard !name.isEmpty else { return nil }
        guard name.count > limit else { return name }
        return name.prefix(max(1, limit - 1)).trimming(.whitespaces) + "…"
    }

    /// The command line a dialog names a program by: `argv[0]` without its folder, then the other
    /// arguments, such as `nvim src/main.py`.
    ///
    /// - Parameters:
    ///   - arguments: `argv` of the process.
    ///   - limit: Characters kept before the rest becomes `…`.
    /// - Returns: The command line, `nil` when there is no program name.
    package static func commandLine(_ arguments: [String], limit: Int = displayLimit) -> String? {
        guard let first = arguments.first else { return nil }
        let program = first.split(separator: "/").last.map(String.init) ?? ""
        guard !program.isEmpty else { return nil }
        let line = ([program] + arguments.dropFirst())
            .joined(separator: " ")
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
        guard line.count > limit else { return line }
        return line.prefix(max(1, limit - 1)).trimming(.whitespaces) + "…"
    }
}

/// What a variable of a process's environment reads as.
package enum EnvironmentLookup: Sendable, Hashable {
    case value(String)
    /// The environment reads, without the variable.
    case unset
    /// No environment reads: the process is gone or not the user's, or macOS hides it, as of Apple's
    /// own programs.
    case unreadable
}
