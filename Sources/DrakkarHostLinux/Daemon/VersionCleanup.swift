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

/// Removes the versions of the host in `bin/<build>/` that nothing runs any more: otherwise one is left behind
/// with each update.
///
/// A home may be shared by several machines, and a machine sees only its own processes: each daemon marks the
/// versions its machine runs, in `marks/<version>@<machine key>`, at its start and every ``markInterval``. A
/// version another machine marked within ``markLifetime`` stays.
enum VersionCleanup {
    /// How long a version stays after its folder changed, whatever runs: the Mac installs a version a moment
    /// before it starts it.
    static let installGrace: Duration = .seconds(10 * 60)
    /// How often a daemon marks the versions its machine runs.
    static let markInterval: Duration = .seconds(60 * 60)
    /// How long another machine's mark keeps a version.
    static let markLifetime = HostFolder.markLifetime

    /// Marks the versions this machine runs, so the other machines that share the home keep them.
    static func mark(in folder: HostFolder, log: DrakkarLog) {
        let marks = folder.path + "/" + HostMarks.folder
        do {
            try HostFolder.makeDirectory(marks)
        } catch {
            log.error("The marks of the versions in use cannot be kept", error: error)
            return
        }
        let key = folder.machineKey
        for version in versionsInUse(in: folder) {
            let mark = marks + "/" + version + "@" + key
            let descriptor = POSIX.openDescriptor(mark, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard descriptor >= 0 else {
                log.error("A mark of a version in use cannot be kept", error: SystemError("open", path: mark))
                continue
            }
            // Now, as the mark's time.
            futimens(descriptor, nil)
            POSIX.closeDescriptor(descriptor)
        }
    }

    /// Removes each version no process of this machine runs and no other machine marked lately, other than this
    /// process's and one installed lately.
    ///
    /// A process runs from a version when its program, `/proc/<pid>/exe`, is in the version's folder: a session
    /// started by an older daemon keeps that daemon's version.
    ///
    /// - Returns: The folders removed.
    @discardableResult
    static func run(in folder: HostFolder, log: DrakkarLog) -> [String] {
        let bin = folder.binFolder
        let inUse = versionsInUse(in: folder)
        let marked = markedElsewhere(in: folder)
        let now = Date.now.timeIntervalSince1970
        let grace = Double(installGrace.components.seconds)
        var removed: [String] = []
        for name in POSIX.names(in: bin) where !inUse.contains(name) && !marked.contains(name) {
            let version = bin + "/" + name
            var status = stat()
            guard lstat(version, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { continue }
            guard now - Double(status.st_mtim.tv_sec) >= grace else { continue }
            if POSIX.removeTree(version) {
                removed.append(version)
                for mark in POSIX.names(in: folder.path + "/" + HostMarks.folder) where mark.hasPrefix(name + "@") {
                    unlink(folder.path + "/" + HostMarks.folder + "/" + mark)
                }
            } else {
                log.error("The host version \(name) cannot be removed.")
            }
        }
        if !removed.isEmpty { log.info("Removed host versions nothing runs: \(removed.joined(separator: ", "))") }
        return removed
    }

    /// The versions in `bin/` this process and the other processes of this machine run from.
    private static func versionsInUse(in folder: HostFolder) -> Set<String> {
        let inside = folder.binFolder + "/"
        let programs = runningPrograms() + (Spawn.ownProgram.map { [$0] } ?? [])
        return Set(
            programs.compactMap { program -> String? in
                guard program.hasPrefix(inside) else { return nil }
                let version = program.dropFirst(inside.count).prefix { $0 != "/" }
                return version.isEmpty ? nil : String(version)
            }
        )
    }

    /// The versions another machine marked within ``markLifetime``; this machine's own marks do not count, its
    /// processes tell.
    private static func markedElsewhere(in folder: HostFolder) -> Set<String> {
        let marks = folder.path + "/" + HostMarks.folder
        let own = "@" + folder.machineKey
        let now = Date.now.timeIntervalSince1970
        let lifetime = Double(markLifetime.components.seconds)
        var marked: Set<String> = []
        for name in POSIX.names(in: marks) where !name.hasSuffix(own) {
            guard let at = name.lastIndex(of: "@") else { continue }
            var status = stat()
            guard lstat(marks + "/" + name, &status) == 0, now - Double(status.st_mtim.tv_sec) < lifetime else {
                continue
            }
            marked.insert(String(name[..<at]))
        }
        return marked
    }

    /// The programs of the processes this user may look at: other users' `exe` links do not read.
    static func runningPrograms() -> [String] {
        POSIX.names(in: "/proc").compactMap { name -> String? in
            guard Int32(name) != nil, let program = POSIX.readLink("/proc/\(name)/exe") else { return nil }
            // A program replaced or removed since it started reads with this mark; it is still in its folder.
            let deleted = " (deleted)"
            return program.hasSuffix(deleted) ? String(program.dropLast(deleted.count)) : program
        }
    }
}
