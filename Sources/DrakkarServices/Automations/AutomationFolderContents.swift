import CryptoKit
import DrakkarModel
import Foundation

/// An automation's folder as one pass over the disk saw it.
///
/// The settings and the skills' text are kept from the very bytes that were hashed, so what a status says
/// about a folder is always what Allow would cover. Nothing below `data/` is opened or even listed.
struct AutomationFolderContents: Sendable, Hashable {
    /// The most bytes kept of one file; bigger ones are only hashed.
    private static let keptByteLimit = 8 << 20
    private static let chunkSize = 1 << 20

    /// Every file and link of the folder but what is below `data/`.
    private(set) var listing: [AutomationFolderEntry] = []
    /// The bytes of `automation.json`, `nil` when it is missing or too big to keep.
    private(set) var settings: Data?
    /// The text of each Markdown file of the skills, by path.
    private(set) var skillTexts: [String: String] = [:]
    /// Markdown files of the skills too big to keep or not UTF-8, whose commands nobody can list.
    private(set) var unreadSkillFiles: Set<String> = []

    /// What Allow covers.
    ///
    /// - Throws: `AutomationFolderRefusal` for a link or a special file.
    func hashParts() throws(AutomationFolderRefusal) -> AutomationHashParts {
        try AutomationHashParts(listing: listing)
    }

    /// Reads the whole folder.
    ///
    /// - Parameter folder: The automation's folder.
    /// - Returns: What the folder holds.
    /// - Throws: `AutomationFolderRefusal` for what cannot be read: a part left unread would go unchecked.
    static func read(_ folder: URL) throws(AutomationFolderRefusal) -> AutomationFolderContents {
        var contents = AutomationFolderContents()
        try contents.visit(folder: folder, relative: "")
        return contents
    }

    private mutating func visit(folder: URL, relative: String) throws(AutomationFolderRefusal) {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        } catch {
            throw Self.unreadable(relative.isEmpty ? "The folder" : relative, error)
        }
        for name in names {
            let path = relative.isEmpty ? name : "\(relative)/\(name)"
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0 else {
                throw Self.unreadable(path, Self.lastError)
            }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                // `data/` by its exact name: `Data/` stays checked, which at worst asks for Allow.
                if path != AutomationHashParts.dataFolder {
                    try visit(folder: url, relative: path)
                }
            case S_IFLNK:
                listing.append(AutomationFolderEntry(path: path, kind: .symlink))
            case S_IFREG:
                try readFile(url, path: path)
            default:
                listing.append(AutomationFolderEntry(path: path, kind: .special))
            }
        }
    }

    private mutating func readFile(_ url: URL, path: String) throws(AutomationFolderRefusal) {
        // No following and no waiting: what was a file a moment ago may be a link or a pipe by now.
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            guard errno == ELOOP else { throw Self.unreadable(path, Self.lastError) }
            listing.append(AutomationFolderEntry(path: path, kind: .symlink))
            return
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            listing.append(AutomationFolderEntry(path: path, kind: .special))
            return
        }
        let keeps = path == Automation.fileName || Self.isSkillText(path)
        let read: (digest: String, kept: Data?)
        do {
            read = try Self.digest(of: descriptor, keeping: keeps)
        } catch {
            throw Self.unreadable(path, error)
        }
        let executable = info.st_mode & 0o111 != 0
        listing.append(AutomationFolderEntry(path: path, kind: .file(executable: executable, digest: read.digest)))
        if keeps { keep(read.kept, path: path) }
    }

    private static func digest(of descriptor: Int32, keeping keeps: Bool) throws -> (digest: String, kept: Data?) {
        var hasher = SHA256()
        var kept = keeps ? Data() : nil
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw lastError
            }
            let chunk = buffer[..<count]
            chunk.withUnsafeBytes { hasher.update(bufferPointer: $0) }
            if let size = kept?.count {
                if size + count <= keptByteLimit { kept?.append(contentsOf: chunk) } else { kept = nil }
            }
        }
        return (hasher.finalize().hexText, kept)
    }

    private mutating func keep(_ data: Data?, path: String) {
        if path == Automation.fileName {
            settings = data
            return
        }
        let text = data.flatMap { String(bytes: $0, encoding: .utf8) }
        skillTexts[path] = text
        if text == nil { unreadSkillFiles.insert(path) } else { unreadSkillFiles.remove(path) }
    }

    /// Whether the agent may run commands as it loads this file: Markdown anywhere under `skills/`.
    private static func isSkillText(_ path: String) -> Bool {
        let lowered = path.lowercased()
        return lowered.hasPrefix("skills/") && lowered.hasSuffix(".md")
    }

    private static var lastError: POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func unreadable(_ path: String, _ error: any Error) -> AutomationFolderRefusal {
        AutomationFolderRefusal(path: path, description: "\(path) can't be read: \(error.localizedDescription)")
    }

    /// Whether the folder holds something at `path`.
    func holds(_ path: String) -> Bool {
        listing.contains { $0.path == path }
    }

    /// The execute bit of the file `path`, `nil` when there is no such file.
    func isExecutable(_ path: String) -> Bool? {
        guard case .file(let executable, _)? = listing.first(where: { $0.path == path })?.kind else { return nil }
        return executable
    }

    /// Takes in a file written over or added, as the next pass would see it.
    mutating func put(_ data: Data, path: String, executable: Bool) {
        listing.removeAll { $0.path == path }
        listing.append(AutomationFolderEntry(path: path, kind: .file(executable: executable, digest: data.sha256Hex)))
        if path == Automation.fileName || Self.isSkillText(path) {
            keep(data.count <= Self.keptByteLimit ? data : nil, path: path)
        }
    }

    /// Takes out a file or a folder with all it holds, as the next pass would see it.
    mutating func remove(_ path: String) {
        let isGone = { (other: String) in other == path || other.hasPrefix("\(path)/") }
        listing.removeAll { isGone($0.path) }
        skillTexts = skillTexts.filter { !isGone($0.key) }
        unreadSkillFiles = unreadSkillFiles.filter { !isGone($0) }
        if isGone(Automation.fileName) { settings = nil }
    }
}
