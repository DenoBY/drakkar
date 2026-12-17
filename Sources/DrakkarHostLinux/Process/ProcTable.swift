import DrakkarHost
import DrakkarModel

#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

extension LinuxPlatform {
    package var processTable: any ProcessTable { ProcTable() }
}

/// ``ProcessTable`` from `/proc`: `stat` for the parent, group and name, `cwd`, `cmdline` and `environ` for the
/// user's own processes, the owner of `/proc/<pid>` for the user.
package struct ProcTable: ProcessTable {
    /// The `/proc` it reads; another folder of the same layout in tests.
    let root: String
    /// The user whose processes are the user's work.
    let user: UInt32

    package init(root: String = "/proc", user: UInt32 = getuid()) {
        self.root = root
        self.user = user
    }

    package func snapshot() -> ProcessSnapshot {
        var snapshot = ProcessSnapshot()
        for (pid, stat) in stats() {
            snapshot.parents[pid] = stat.parent
            // Other users' processes are not the user's work, and their folders are not readable anyway.
            guard owner(of: pid) == user, let directory = POSIX.readLink("\(root)/\(pid)/cwd"), !directory.isEmpty
            else {
                continue
            }
            let program = POSIX.readLink("\(root)/\(pid)/exe").flatMap {
                $0.split(separator: "/").last.map(String.init)
            }
            snapshot.processes.append(
                ProcessSnapshot.Process(pid: pid, name: program ?? stat.name, directory: directory)
            )
        }
        return snapshot
    }

    /// What the `stat` of every process tells, by pid; a process gone meanwhile is left out.
    func stats() -> [Int32: Stat] {
        var stats: [Int32: Stat] = [:]
        for pid in allPIDs() {
            if let stat = Self.statFields(try? POSIX.readAll("\(root)/\(pid)/stat")) { stats[pid] = stat }
        }
        return stats
    }

    package func allPIDs() -> [Int32] {
        POSIX.names(in: root).compactMap { Int32($0) }.filter { $0 > 0 }
    }

    package func arguments(of pid: Int32) -> [String]? {
        guard pid > 0, owner(of: pid) == user, let bytes = try? POSIX.readAll("\(root)/\(pid)/cmdline"),
            !bytes.isEmpty
        else {
            return nil
        }
        return Self.fields(bytes)
    }

    package func environmentValue(_ name: String, of pid: Int32) -> EnvironmentLookup {
        // `environ` is the user's alone; root reads anyone's, which are not the user's work.
        guard pid > 0, owner(of: pid) == user, let bytes = try? POSIX.readAll("\(root)/\(pid)/environ") else {
            return .unreadable
        }
        let prefix = name + "="
        for field in Self.fields(bytes) where field.hasPrefix(prefix) {
            return .value(String(field.dropFirst(prefix.count)))
        }
        return .unset
    }

    package func owner(of pid: Int32) -> UInt32? {
        guard pid > 0 else { return nil }
        var info = stat()
        guard stat("\(root)/\(pid)", &info) == 0 else { return nil }
        return UInt32(info.st_uid)
    }

    package func members(ofGroup group: Int32) -> Set<Int32> {
        guard group > 0 else { return [] }
        return Set(
            allPIDs().filter { pid in Self.statFields(try? POSIX.readAll("\(root)/\(pid)/stat"))?.group == group }
        )
    }

    /// The shell leads the terminal's session, or is the child of the `login` that leads it; a program the shell
    /// started is the shell's child.
    package func isSessionShell(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        let session = getsid(pid)
        guard session > 0 else { return false }
        if session == pid { return true }
        return Self.statFields(try? POSIX.readAll("\(root)/\(pid)/stat"))?.parent == session
    }

    /// What a `/proc/<pid>/stat` tells: the name, the 2nd field, and the parent, group and session, the 4th to 6th.
    struct Stat: Equatable {
        var name: String
        var parent: Int32
        var group: Int32
        var session: Int32
    }

    /// Reads `bytes` of a `/proc/<pid>/stat`.
    ///
    /// The name is in parentheses and may hold spaces and parentheses itself: the fields are counted after its last
    /// `)`, where the 3rd begins.
    ///
    /// - Returns: The fields, `nil` for no bytes or another layout.
    static func statFields(_ bytes: [UInt8]?) -> Stat? {
        guard let bytes, let open = bytes.firstIndex(of: UInt8(ascii: "(")),
            let close = bytes.lastIndex(of: UInt8(ascii: ")")), open < close
        else {
            return nil
        }
        let fields = bytes[(close + 1)...].split(separator: UInt8(ascii: " "))
        let number = { (index: Int) in String(validating: fields[index], as: UTF8.self).flatMap { Int32($0) } }
        guard fields.count > 3, let parent = number(1), let group = number(2), let session = number(3) else {
            return nil
        }
        let name = String(validating: bytes[(open + 1)..<close], as: UTF8.self) ?? ""
        return Stat(name: name, parent: parent, group: group, session: session)
    }

    /// The NUL-ended fields of `cmdline` or `environ`; a field that is not UTF-8 reads as empty.
    static func fields(_ bytes: [UInt8]) -> [String] {
        var fields = bytes.split(separator: 0, omittingEmptySubsequences: false).map {
            String(validating: $0, as: UTF8.self) ?? ""
        }
        // The last field ends with a NUL too, which leaves an empty one after it.
        if fields.last == "" { fields.removeLast() }
        return fields
    }
}
