import Logging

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
enum VersionCleanup {
    /// How long a version stays after its folder changed, whatever runs: the Mac installs a version a moment
    /// before it starts it.
    static let installGrace: Duration = .seconds(10 * 60)

    /// Removes each version no process runs from, other than this process's and one installed lately.
    ///
    /// A process runs from a version when its program, `/proc/<pid>/exe`, is in the version's folder: a session
    /// started by an older daemon keeps that daemon's version.
    ///
    /// - Returns: The folders removed.
    @discardableResult
    static func run(in folder: HostFolder, logger: Logger) -> [String] {
        let bin = folder.binFolder
        let own = Spawn.ownProgram
        let programs = runningPrograms()
        let now = Date.now.timeIntervalSince1970
        let grace = Double(installGrace.components.seconds)
        var removed: [String] = []
        for name in POSIX.names(in: bin) {
            let version = bin + "/" + name
            var status = stat()
            guard lstat(version, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { continue }
            guard now - Double(status.st_mtim.tv_sec) >= grace else { continue }
            let inside = version + "/"
            if let own, own.hasPrefix(inside) { continue }
            if programs.contains(where: { $0.hasPrefix(inside) }) { continue }
            if removeTree(version) {
                removed.append(version)
            } else {
                logger.error("The host version \(name) cannot be removed.")
            }
        }
        if !removed.isEmpty { logger.info("Removed host versions nothing runs: \(removed.joined(separator: ", "))") }
        return removed
    }

    /// The programs of the processes this user may look at: other users' `exe` links do not read.
    private static func runningPrograms() -> [String] {
        POSIX.names(in: "/proc").compactMap { name -> String? in
            guard Int32(name) != nil, let program = POSIX.readLink("/proc/\(name)/exe") else { return nil }
            // A program replaced or removed since it started reads with this mark; it is still in its folder.
            let deleted = " (deleted)"
            return program.hasSuffix(deleted) ? String(program.dropLast(deleted.count)) : program
        }
    }

    /// Removes a folder and what it holds, following no link.
    private static func removeTree(_ path: String) -> Bool {
        for name in POSIX.names(in: path) {
            let entry = path + "/" + name
            var status = stat()
            guard lstat(entry, &status) == 0 else { return false }
            if status.st_mode & S_IFMT == S_IFDIR {
                guard removeTree(entry) else { return false }
            } else if unlink(entry) != 0 {
                return false
            }
        }
        return rmdir(path) == 0
    }
}
