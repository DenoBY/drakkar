import DrakkarLocalFiles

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
