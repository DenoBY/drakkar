import Foundation

/// Starts the tests' programs one at a time.
///
/// On Linux Foundation's `Process` closes in its child the descriptors it found open before `posix_spawn`, so a
/// pipe or socket another thread made meanwhile for a program of its own goes to this child too, and to what that
/// child starts. Foundation tells a program ended, and its pipes reach their end, only once every holder let go: a
/// short program whose pipe went to a git hook that waits, or to a proxy that runs for the whole test, never ends.
/// Each start makes its descriptors in its turn, and the ends this process keeps are close-on-exec before the next.
/// A file a test later runs is written in a turn too: a child that got its write descriptor makes running it fail
/// with ETXTBSY for as long as that child lives.
///
/// Every descriptor a test leaves open counts: past ~1350 open in the test process, Foundation's scan of
/// `/proc/self/fd` before each start on Linux reads past its buffer and crashes the run (swift-corelibs-foundation
/// #5472, not in Swift 6.4.2). Linux's Foundation keeps for good a `Process` whose `run()` threw after it made the
/// socket that tells it of the exit, and both ends of its pipes with it: a start that fails closes them here.
package enum ProcessStarts {
    private static let turn = NSLock()

    /// Runs `process` in the start's turn.
    ///
    /// - Parameters:
    ///   - process: The program, all but its stdio set up.
    ///   - prepare: Makes the program's stdio and sets it on `process`; returns what the caller keeps, and the ends of
    ///     it this process keeps, which no later program may get.
    /// - Returns: What `prepare` returned.
    /// - Throws: What `prepare` or `run()` throws; a working folder that is not there, before `run()`.
    package static func run<Kept>(
        _ process: Process,
        prepare: () throws -> (Kept, [FileHandle])
    ) throws -> Kept {
        turn.lock()
        defer { turn.unlock() }
        let (kept, ends) = try prepare()
        do {
            try requireFolder(of: process)
            try process.run()
        } catch {
            closePipes(of: process)
            throw error
        }
        for end in ends {
            let descriptor = end.fileDescriptor
            _ = fcntl(descriptor, F_SETFD, fcntl(descriptor, F_GETFD) | FD_CLOEXEC)
        }
        return kept
    }

    /// Makes a pipe in the start's turn, both ends close-on-exec: a program another test starts holds no end of it, and
    /// its writer fails once this process closed the reader.
    package static func pipe() -> Pipe {
        turn.lock()
        defer { turn.unlock() }
        let pipe = Pipe()
        for end in [pipe.fileHandleForReading, pipe.fileHandleForWriting] {
            let descriptor = end.fileDescriptor
            _ = fcntl(descriptor, F_SETFD, fcntl(descriptor, F_GETFD) | FD_CLOEXEC)
        }
        return pipe
    }

    /// Writes `text` to `file` as a new file mode 755 in the start's turn, making the folders it needs.
    ///
    /// The file is new even where one was: a descriptor of the old one that a child got keeps no hold on it.
    package static func writeProgram(_ text: String, to file: URL) throws {
        turn.lock()
        defer { turn.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: file.path(percentEncoded: false)
        )
    }

    /// Fails as the start would, without starting: a working folder that is not there is the failure the tests' starts
    /// meet, and Foundation finds it only after it made the socket it then keeps.
    private static func requireFolder(of process: Process) throws {
        guard let folder = process.currentDirectoryURL else { return }
        var isFolder: ObjCBool = false
        let path = folder.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path])
        }
    }

    /// Closes both ends of each pipe of the program's stdio, which a start that failed keeps open.
    private static func closePipes(of process: Process) {
        for stdio in [process.standardInput, process.standardOutput, process.standardError] {
            guard let pipe = stdio as? Pipe else { continue }
            try? pipe.fileHandleForReading.close()
            try? pipe.fileHandleForWriting.close()
        }
    }
}
