import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

package struct PastedFiles: Sendable {
    private let folder: URL

    package init(folder: URL) {
        self.folder = folder
    }

    /// The system removes from here what nobody has read for days, and the path has no space: it pastes as one word.
    package static var ofThisMac: PastedFiles {
        PastedFiles(folder: FileManager.default.temporaryDirectory.appending(path: "drakkar-pastes"))
    }

    package func keep(_ bytes: [UInt8], named name: String, inFolderOfChecked session: String) throws -> String {
        let pastes = folder.appending(path: session, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: pastes,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let ownFolder = try Self.nextNumberedFolder(in: pastes)
        let file = ownFolder.appending(path: PastedFileName.clean(name), directoryHint: .notDirectory)
        try AtomicFile.write(Data(bytes), to: file, mode: 0o600)
        return file.path(percentEncoded: false)
    }

    // MARK: - For agents that do not run yet

    private static let mostFirstBytes = 2 << 30
    private static let mostFirstFiles = 2000

    package var first: FirstFiles { FirstFiles(inPastes: folder) }

    package func keepFirst(_ bytes: [UInt8], named name: String) throws -> UUID {
        removeUnreadFirst()
        let kept = firstFolders
        let taken = kept.reduce(0) { $0 + Int(Self.file(in: $1).flatMap(Self.status)?.st_size ?? 0) }
        guard kept.count < Self.mostFirstFiles, taken + bytes.count <= Self.mostFirstBytes else {
            throw HostError.refused(.noRoom)
        }
        let id = UUID()
        let own = first.folder.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: own,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let file = own.appending(path: PastedFileName.clean(name), directoryHint: .notDirectory)
        try AtomicFile.write(Data(bytes), to: file, mode: 0o600)
        return id
    }

    /// The path has no links: Claude allows a file only when a rule names it and what it links to.
    package func pathOfFirst(_ id: UUID) -> String? {
        let own = first.folder.appending(path: id.uuidString, directoryHint: .isDirectory)
        return Self.file(in: own).flatMap { PathKey.realIfPresent($0) }
    }

    package func removeUnreadFirst(for age: TimeInterval = 7 * 24 * 3600) {
        let oldest = Int(Date().timeIntervalSince1970 - age)
        for own in firstFolders {
            guard let status = Self.status(Self.file(in: own) ?? own), status.lastUse < oldest else { continue }
            try? FileManager.default.removeItem(at: own)
        }
    }

    private var firstFolders: [URL] {
        let kept = first.folder.path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: kept)) ?? []
        return names.filter { UUID(uuidString: $0) != nil }
            .map { first.folder.appending(path: $0, directoryHint: .isDirectory) }
    }

    private static func file(in folder: URL) -> URL? {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)))?.first
            .map { folder.appending(path: $0, directoryHint: .notDirectory) }
    }

    private static func status(_ file: URL) -> stat? {
        var status = stat()
        return lstat(file.path(percentEncoded: false), &status) == 0 ? status : nil
    }

    private static func nextNumberedFolder(in folder: URL) throws -> URL {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        var number = names.compactMap { Int($0) }.max() ?? 0
        while true {
            number += 1
            let next = folder.appending(path: "\(number)", directoryHint: .isDirectory)
            if mkdir(next.path(percentEncoded: false), 0o700) == 0 { return next }
            guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
    }
}

extension stat {
    fileprivate var lastUse: Int {
        #if canImport(Darwin)
            Int(max(st_atimespec.tv_sec, st_mtimespec.tv_sec))
        #else
            Int(max(st_atim.tv_sec, st_mtim.tv_sec))
        #endif
    }
}
