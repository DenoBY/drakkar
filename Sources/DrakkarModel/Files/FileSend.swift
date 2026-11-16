#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A file of Send to <machine> in the Files tree, as the machine that holds it reads it.
package struct SentFile: Codable, Hashable, Sendable {
    /// Its path from the project's root, folders joined by `/`.
    package var path: String
    package var size: Int
    /// The SHA-256 of its bytes, in lowercase hex.
    package var sha256: String
    package var isExecutable: Bool
    /// When its bytes last changed, in milliseconds since 1970; `nil` from a host that does not tell.
    package var modified: Int64?

    package init(path: String, size: Int, sha256: String, isExecutable: Bool, modified: Int64? = nil) {
        self.path = path
        self.size = size
        self.sha256 = sha256
        self.isExecutable = isExecutable
        self.modified = modified
    }

    /// What a write over this file expects on disk: these bytes still there.
    package var expectation: DiskExpectation {
        .bytes(count: size, sha256: sha256)
    }
}

/// What Send to <machine> does on the other machine: files it lacks are added, files that differ are replaced once
/// the user agrees, files that are the same stay.
package struct FileSendPlan: Hashable, Sendable {
    /// The files the other machine lacks, by path.
    package var added: [SentFile]
    /// The files that differ there in bytes or in the executable bit, as this machine has them, by path; each with
    /// what the other machine holds.
    package var replaced: [Replacement]
    /// The files the other machine holds the same, by path.
    package var same: [SentFile]

    /// A file the send writes over.
    package struct Replacement: Hashable, Sendable {
        /// The file as the sending machine has it.
        package var file: SentFile
        /// The file as the other machine holds it.
        package var current: SentFile

        package init(file: SentFile, current: SentFile) {
            self.file = file
            self.current = current
        }
    }

    package init(added: [SentFile] = [], replaced: [Replacement] = [], same: [SentFile] = []) {
        self.added = added
        self.replaced = replaced
        self.same = same
    }

    /// Compares the files of the sending machine with what the other holds at the same paths.
    ///
    /// - Parameters:
    ///   - sent: The files sent, as the sending machine reads them.
    ///   - there: The files the other machine holds at those paths; a path it lacks is not among them.
    package init(sending sent: [SentFile], over there: [SentFile]) {
        let current = Dictionary(there.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        self.init()
        for file in sent.sorted(by: { $0.path < $1.path }) {
            guard let held = current[file.path] else {
                added.append(file)
                continue
            }
            if held.sha256 == file.sha256, held.size == file.size, held.isExecutable == file.isExecutable {
                same.append(file)
            } else {
                replaced.append(Replacement(file: file, current: held))
            }
        }
    }

    /// True when the other machine holds every file the same: nothing goes.
    package var isAlreadyThere: Bool {
        added.isEmpty && replaced.isEmpty
    }

    /// Every file the send writes, each with what it expects on the other machine's disk: nothing for a file added,
    /// the bytes the plan saw for one replaced.
    package var writes: [(file: SentFile, expected: DiskExpectation)] {
        added.map { ($0, .missing) } + replaced.map { ($0.file, $0.current.expectation) }
    }
}

/// The rules of the paths Send to <machine> takes: a path inside the project, the same on both machines.
package enum FileSendPath {
    /// Files a send takes at most: past that it is a job for git.
    package static let fileLimit = 5_000
    /// Bytes a send takes at most, all files together.
    package static let byteLimit = 256 << 20

    /// The parts of `path`, a path from the project's root, when it stays inside the root: not empty, not
    /// absolute, without `.` or `..`; `nil` otherwise.
    package static func parts(of path: String) -> [Substring]? {
        guard !path.isEmpty, !path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return parts
    }

    /// True for a folder or file Send to leaves out: git's own folder, which a project's copies never share.
    package static func isLeftOut(_ name: some StringProtocol) -> Bool {
        name == ".git"
    }

    /// True when `path` lies inside `root` or is `root` itself, both as `realpath(3)` gives them.
    package static func contains(_ root: String, _ path: String) -> Bool {
        let base = root.hasSuffix("/") ? String(root.dropLast()) : root
        return path == base || path.hasPrefix(base + "/") || base.isEmpty
    }
}
